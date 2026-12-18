import Foundation

extension SignalDesktop {
    private struct RowSet: Decodable {
        let conversations: [Conversation]
        let messages: [Message]
        let calls: [Call]
        let attachments: [Media]
        let reactions: [Reaction]
        let excludedMessageTypes: [MessageTypeCount]
    }

    private struct MessageTypeCount: Decodable {
        let type: String?
        let count: Int
    }

    private struct Conversation: Decodable {
        let id: String
        let name, profileFullName, profileName, serviceId, groupId, e164, json: String?

        var identity: String {
            let info = DesktopJSON(json)
            if let masterKey = info.string("masterKey").flatMap({ Data(base64Encoded: $0) }),
               masterKey.count == 32 {
                return "group:" + masterKey.sha.hex
            }
            if let groupId, !groupId.isEmpty { return "desktop-group:" + groupId }
            return Self.contact(serviceId) ?? e164.map { "contact:" + $0 } ?? "desktop-contact:" + id
        }

        static func contact(_ service: String?) -> String? {
            guard let service, let uuid = UUID(uuidString: service.uppercased().hasPrefix("PNI:")
                                                          ? String(service.dropFirst(4)) : service) else {
                return nil
            }
            return "contact:" + uuid.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        }

        var title: String {
            [name, profileFullName, profileName, e164].compactMap { $0 }.first { !$0.isEmpty } ?? "Signal conversation"
        }
    }

    private struct Message: Decodable {
        let id, conversationId, type: String
        let body, sourceServiceId, source, json, callId: String?
        let sent_at: UInt64
    }

    private struct Reaction: Decodable {
        let emoji: String?
        let fromId: String?
        let messageId: String?
        let timestamp: Int64?
    }

    private struct Call: Decodable {
        let callId, peerId, mode, type, direction, status: String
        let timestamp: UInt64
        let endedTimestamp: UInt64?

        var record: CallRecord {
            CallRecord(type: mode == "Group" ? "Group call" : type + " call",
                       direction: direction, outcome: status, participant: nil, started: timestamp,
                       ended: endedTimestamp.flatMap { $0 >= timestamp ? $0 : nil })
        }
    }

    private struct Media: Decodable {
        let messageId: String
        let path, localKey, plaintextHash, contentType, fileName, caption: String?
        let size: Int?
        let editHistoryIndex: Int
    }

    private struct DesktopJSON {
        let fields: [String: Any]
        init(_ json: String?) {
            fields = json.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] } ?? [:]
        }
        func string(_ key: String) -> String? { fields[key] as? String }
    }

    static func withImport<T>(_ use: (ArchiveImport) throws -> T) throws -> T {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let runtimePaths = [home.appendingPathComponent(".local/bin/node").path,
                            "/opt/homebrew/bin/node", "/usr/local/bin/node"]
        guard let node = runtimePaths.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            throw DesktopImportError.runtime
        }
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }

        let database = profile.appendingPathComponent("sql/db.sqlite")
        let copy = scratch.appendingPathComponent("db.sqlite")
        let wal = URL(fileURLWithPath: database.path + "-wal")
        let journal = URL(fileURLWithPath: database.path + "-journal")
        let before = try fm.attributesOfItem(atPath: database.path)
        guard !fm.fileExists(atPath: wal.path), !fm.fileExists(atPath: journal.path) else {
            throw DesktopImportError.active
        }
        try fm.copyItem(at: database, to: copy)
        let after = try fm.attributesOfItem(atPath: database.path)
        guard before[.modificationDate] as? Date == after[.modificationDate] as? Date,
              before[.size] as? NSNumber == after[.size] as? NSNumber,
              !fm.fileExists(atPath: wal.path), !fm.fileExists(atPath: journal.path) else {
            throw DesktopImportError.active
        }
        var key = try authorizedDatabaseKey()
        defer { key.resetBytes(in: 0..<key.count) }
        let (rows, digest) = try readRows(node: node, copy: copy, key: key)
        let mediaRoot = scratch.appendingPathComponent("files", isDirectory: true)
        let batch = try makeBatch(rows, fingerprint: digest, mediaRoot: mediaRoot)
        return try use(batch)
    }

    private static func readRows(node: String, copy: URL, key: Data) throws -> (RowSet, String) {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = ["-e", readerScript, copy.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        input.fileHandleForWriting.write(key)
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw DesktopImportError.database }
        return (try JSONDecoder().decode(RowSet.self, from: data), data.sha.hex)
    }

    private static func makeBatch(_ rows: RowSet, fingerprint: String, mediaRoot: URL) throws -> ArchiveImport {
        let conversations = Dictionary(uniqueKeysWithValues: rows.conversations.map { ($0.id, $0) })
        let calls = Dictionary(uniqueKeysWithValues: rows.calls.map { ($0.callId, $0) })
        let attachments = Dictionary(grouping: rows.attachments.filter { $0.editHistoryIndex == -1 }, by: \.messageId)
        let revisionAttachmentCounts = Dictionary(grouping: rows.attachments.filter { $0.editHistoryIndex >= 0 }) {
            $0.messageId + ":" + String($0.editHistoryIndex)
        }.mapValues(\.count)
        let reactions = Dictionary(grouping: rows.reactions.filter {
            guard let messageId = $0.messageId, !messageId.isEmpty,
                  let emoji = $0.emoji, !emoji.isEmpty else { return false }
            return true
        }, by: { $0.messageId ?? "" })
        let names = Dictionary(rows.conversations.map { ($0.identity, $0.title) }, uniquingKeysWith: { first, _ in first })
        var importCounts: [String: Int] = [
            "Messages returned by Signal": rows.messages.count,
            "Reactions returned by Signal": rows.reactions.count,
            "Other Signal message types outside the current import scope": rows.excludedMessageTypes.reduce(0) { $0 + $1.count }
        ]
        var revisionCount = 0
        var reactionCount = 0
        let profileID = Data(profile.path.utf8).sha.hex
        let namespace = "desktop-" + profileID
        let time = UInt64(Date().timeIntervalSince1970 * 1000)
        var linkedCalls = Set<String>()
        var mediaCounts: [String: Int] = [:]
        var entries = try rows.messages.compactMap { message -> Entry? in
            guard let thread = conversations[message.conversationId] else {
                importCounts["Messages skipped: unresolved conversation reference", default: 0] += 1
                return nil
            }
            let info = DesktopJSON(message.json)
            let outgoing = message.type == "outgoing"
            let sender = outgoing ? "self" : (Conversation.contact(message.sourceServiceId)
                ?? message.source.map { "contact:" + $0 } ?? "unknown")
            let author = outgoing ? "You" : (names[sender] ?? thread.title)
            let call = message.callId.flatMap { calls[$0] }
            if let call { linkedCalls.insert(call.callId) }
            let savedStates = info.fields["sendStateByConversationId"]
            let states = savedStates as? [String: [String: Any]]
                ?? Dictionary((savedStates as? [[Any]] ?? []).compactMap { pair -> (String, [String: Any])? in
                    guard pair.count == 2, let id = pair[0] as? String,
                          let state = pair[1] as? [String: Any] else { return nil }
                    return (id, state)
                }, uniquingKeysWith: { first, _ in first })
            let receipts = states.compactMap { id, state -> ReadReceipt? in
                guard let target = conversations[id], let stateName = state["status"] as? String,
                      stateName == "Read" || stateName == "Viewed" else { return nil }
                let timestamp = (state["updatedAt"] as? NSNumber)?.uint64Value
                return ReadReceipt(recipient: target.identity, name: target.title, status: stateName, timestamp: timestamp)
            }
            let media = try (attachments[message.id] ?? []).map { try stageMedia($0, into: mediaRoot, counts: &mediaCounts) }
            let history = info.fields["editHistory"] as? [[String: Any]] ?? []
            let revisions = history.enumerated().compactMap { index, revision -> MessageRevision? in
                guard let rawTimestamp = revision["timestamp"] as? NSNumber,
                      rawTimestamp.int64Value > 0 else { return nil }
                let count = revisionAttachmentCounts[message.id + ":" + String(index)] ?? 0
                return MessageRevision(timestamp: rawTimestamp.uint64Value,
                                       text: revision["body"] as? String ?? "",
                                       attachmentCount: count)
            }
            let messageReactions = (reactions[message.id] ?? []).compactMap { reaction -> MessageReaction? in
                guard let emoji = reaction.emoji, !emoji.isEmpty else { return nil }
                let reactionAuthor = reaction.fromId.flatMap { conversations[$0]?.title } ?? "Unknown participant"
                let reactionTime = reaction.timestamp.flatMap { $0 > 0 ? UInt64($0) : nil }
                return MessageReaction(emoji: emoji, author: reactionAuthor, timestamp: reactionTime)
            }
            revisionCount += revisions.count
            reactionCount += messageReactions.count
            let previews = info.fields["preview"] as? [[String: Any]] ?? []
            let threadID = namespace + ":" + thread.identity
            return Entry(id: threadID + ":" + sender + ":" + String(message.sent_at) + ":desktop-" + message.id,
                         conversation: threadID, name: thread.title, author: author, timestamp: message.sent_at,
                         outgoing: outgoing, text: call?.record.type ?? message.body ?? "",
                         quote: (info.fields["quote"] as? [String: Any])?["text"] as? String ?? "",
                         links: previews.compactMap { $0["url"] as? String }, attachments: media, snapshot: time,
                         readReceipts: ReadReceipt.merge(receipts.isEmpty ? nil : receipts, nil), call: call?.record,
                         revisions: revisions.isEmpty ? nil : revisions,
                         reactions: messageReactions.isEmpty ? nil : messageReactions)
        }
        importCounts["Edit history revisions imported"] = revisionCount
        importCounts["Message reactions imported"] = reactionCount
        importCounts["Messages imported"] = entries.count

        for call in rows.calls where !linkedCalls.contains(call.callId) {
            let thread = conversations[call.peerId] ?? rows.conversations.first {
                $0.serviceId == call.peerId || $0.groupId == call.peerId
            }
            let threadID = namespace + ":" + (thread?.identity ?? "desktop-call:" + call.peerId)
            let outgoing = call.direction == "Outgoing"
            entries.append(Entry(id: threadID + ":call:" + String(call.timestamp) + ":desktop-" + call.callId,
                                 conversation: threadID, name: thread?.title ?? "Signal calls", author: "",
                                 timestamp: call.timestamp, outgoing: outgoing, text: call.record.type,
                                 quote: "", links: [], attachments: [], snapshot: time, call: call.record))
        }
        importCounts["Standalone call records imported"] = entries.filter { $0.call != nil }.count
        return ArchiveImport(entries: entries, fingerprint: "desktop:" + fingerprint, mediaRoot: mediaRoot,
                             desktopMediaCounts: mediaCounts, desktopImportCounts: importCounts)
    }

    static func decodeAttachmentHash(_ value: String) -> Data? {
        let hex = Array(value.utf8)
        if hex.count == 64 {
            var result = Data()
            for offset in stride(from: 0, to: 64, by: 2) {
                guard let byte = UInt8(String(decoding: hex[offset..<offset + 2], as: UTF8.self),
                                       radix: 16) else { return nil }
                result.append(byte)
            }
            return result
        }
        guard let decoded = Data(base64Encoded: value), decoded.count == 32 else { return nil }
        return decoded
    }

    private static func stageMedia(_ row: Media, into mediaRoot: URL, counts: inout [String: Int]) throws -> Attachment {
        let hash = row.plaintextHash.flatMap(decodeAttachmentHash) ?? Data()
        let key = row.localKey.flatMap { Data(base64Encoded: $0) } ?? Data()
        let attachment = Attachment(name: row.fileName ?? "Attachment", type: row.contentType ?? "",
                                    key: key, hash: hash, size: max(0, row.size ?? 0), caption: row.caption ?? "")
        guard let relative = row.path, !relative.isEmpty else {
            counts["No local Signal file recorded", default: 0] += 1
            return attachment
        }
        guard let name = attachment.encryptedName else {
            counts["Missing or unsupported local key or hash", default: 0] += 1
            return attachment
        }
        let root = profile.appendingPathComponent("attachments.noindex", isDirectory: true).resolvingSymlinksInPath()
        let source = root.appendingPathComponent(relative).resolvingSymlinksInPath()
        guard source.path.hasPrefix(root.path + "/"),
              (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            counts["Local Signal file missing or unreadable", default: 0] += 1
            return attachment
        }
        guard (try? attachment.verify(file: source)) != nil else {
            counts["Local Signal file failed verification", default: 0] += 1
            return attachment
        }
        counts["Local Signal file verified", default: 0] += 1
        let parent = mediaRoot.appendingPathComponent(String(name.prefix(2)), isDirectory: true)
        let destination = parent.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.copyItem(at: source, to: destination)
        }
        return attachment
    }

    private static let readerScript = #"""
        const fs = require('node:fs');
        const addon = require('/Applications/Signal.app/Contents/Resources/app.asar.unpacked/node_modules/@signalapp/sqlcipher/prebuilds/darwin-' + process.arch + '/@signalapp+sqlcipher.node');
        const key = fs.readFileSync(0).toString('ascii');
        if (!/^[a-f0-9]{64}$/i.test(key)) process.exit(1);
        const db = addon.databaseOpen(process.argv[1]);
        function query(sql) {
          const s = addon.statementNew(db, sql, false, false, false, []);
          try {
            const rows = [], cache = [];
            let row = addon.statementStep(s, [], cache, false);
            while (row !== undefined) {
              rows.push(row);
              row = addon.statementStep(s, null, cache, false);
            }
            return rows;
          } finally { addon.statementClose(s); }
        }
        try {
          addon.databaseExec(db, `PRAGMA key="x'${key}'"; PRAGMA query_only=ON;`);
          if (query('PRAGMA user_version')[0].user_version !== 1890) process.exitCode = 2;
          else process.stdout.write(JSON.stringify({
            conversations: query("SELECT id,name,profileFullName,profileName,serviceId,groupId,e164,json_object('masterKey', json_extract(json, '$.masterKey')) AS json FROM conversations ORDER BY id"),
            messages: query("SELECT id,conversationId,type,body,sourceServiceId,source,json_object('sendStateByConversationId',json_extract(json,'$.sendStateByConversationId'),'preview',json_extract(json,'$.preview'),'quote',json_extract(json,'$.quote'),'editHistory',json_extract(json,'$.editHistory')) AS json,callId,sent_at FROM messages WHERE (type IN ('incoming','outgoing') OR callId IS NOT NULL) AND sent_at > 0 AND conversationId IS NOT NULL AND id IS NOT NULL AND isViewOnce IS NOT 1 AND isErased IS NOT 1 AND (expires_at IS NULL OR expires_at = 0 OR expires_at > unixepoch() * 1000) ORDER BY id"),
            calls: query('SELECT callId,peerId,mode,type,direction,status,timestamp,endedTimestamp FROM callsHistory ORDER BY callId'),
            attachments: query("SELECT messageId,path,localKey,plaintextHash,contentType,fileName,caption,size,editHistoryIndex FROM message_attachments WHERE isViewOnce IS NOT 1 ORDER BY messageId,editHistoryIndex,orderInMessage"),
            reactions: query("SELECT emoji,fromId,messageId,timestamp FROM reactions WHERE messageId IS NOT NULL AND emoji IS NOT NULL ORDER BY messageId,timestamp"),
            excludedMessageTypes: query("SELECT type,COUNT(*) AS count FROM messages WHERE (type NOT IN ('incoming','outgoing') OR type IS NULL) AND callId IS NULL AND isViewOnce IS NOT 1 AND isErased IS NOT 1 AND (expires_at IS NULL OR expires_at = 0 OR expires_at > unixepoch() * 1000) GROUP BY type ORDER BY type")
          }));
        } finally { addon.databaseClose(db); }
        """#
}

enum DesktopImportError: LocalizedError {
    case runtime, active, database

    var errorDescription: String? {
        switch self {
        case .runtime: "Direct import requires Node.js in a standard installation location."
        case .active: "Quit Signal Desktop completely, then try importing again."
        case .database: "Could not open the snapshot. This build supports Signal Desktop schema 1890 and needs the installed Signal SQLCipher module."
        }
    }
}
