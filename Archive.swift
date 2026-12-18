import Foundation
import CryptoKit
import CommonCrypto
import zlib

enum ArchiveError: LocalizedError {
    case format, authentication, key, missing, large
    var errorDescription: String? {
        switch self {
        case .format: "The backup format is unsupported or the file is damaged."
        case .authentication: "Authentication failed. Check the key or password and the integrity of the file."
        case .key: "Enter the 64-character Signal backup recovery key."
        case .missing: "This attachment was unavailable in the imported backups."
        case .large: "This file exceeds the supported size limit."
        }
    }
}

// Check the on-disk size before asking Foundation to map or load a file.
// Keep the post-read check as a second guard in case the file changes meanwhile.
func readBoundedFile(_ url: URL, maximumBytes: Int, options: Data.ReadingOptions = []) throws -> Data {
    guard maximumBytes >= 0 else { throw ArchiveError.format }
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard let size = attributes[.size] as? NSNumber, size.int64Value >= 0 else {
        throw ArchiveError.format
    }
    guard UInt64(size.int64Value) <= UInt64(maximumBytes) else {
        throw ArchiveError.large
    }
    let data = try Data(contentsOf: url, options: options)
    guard data.count <= maximumBytes else { throw ArchiveError.large }
    return data
}

struct Proto {
    var numbers: [Int: UInt64] = [:]
    var blobs: [Int: [Data]] = [:]
    init(_ bytes: Data) throws {
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            let tag = try Self.varint(bytes, &cursor)
            let rawField = tag >> 3
            // Protobuf field numbers are limited to 2^29 - 1. Validate before
            // converting to Int so malformed input cannot trigger an overflow trap.
            guard rawField > 0, rawField <= 536_870_911 else {
                throw ArchiveError.format
            }
            let field = Int(rawField)
            switch tag & 7 {
            case 0: numbers[field] = try Self.varint(bytes, &cursor)
            case 1: _ = try Self.take(bytes, &cursor, 8)
            case 2:
                let length = try Self.varint(bytes, &cursor)
                blobs[field, default: []].append(try Self.take(bytes, &cursor, length))
            case 5: _ = try Self.take(bytes, &cursor, 4)
            default: throw ArchiveError.format
            }
        }
    }
    func data(_ field: Int) -> Data { blobs[field]?.last ?? Data() }
    func string(_ field: Int) -> String { String(decoding: data(field), as: UTF8.self) }
    func child(_ field: Int) throws -> Proto { try Proto(data(field)) }
    func children(_ field: Int) throws -> [Proto] { try (blobs[field] ?? []).map(Proto.init) }
    static func take(_ data: Data, _ cursor: inout Int, _ length: UInt64) throws -> Data {
        guard length <= UInt64(data.endIndex - cursor) else { throw ArchiveError.format }
        let end = cursor + Int(length)
        defer { cursor = end }
        return data[cursor..<end]
    }
    static func varint(_ data: Data, _ cursor: inout Int) throws -> UInt64 {
        var result: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard cursor < data.endIndex else { throw ArchiveError.format }
            let byte = data[cursor]
            cursor += 1
            guard shift < 63 || byte < 2 else { throw ArchiveError.format }
            result |= UInt64(byte & 127) << shift
            if byte < 128 { return result }
        }
        throw ArchiveError.format
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
    var sha: Data { Data(SHA256.hash(data: self)) }
}

func derive(_ key: Data, _ info: Data, _ count: Int) -> Data {
    HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), info: info, outputByteCount: count)
        .withUnsafeBytes { Data($0) }
}

func aes(_ input: Data, key: Data, iv: Data, ctr: Bool) throws -> Data {
    var output = Data(count: input.count + 16)
    var length = 0
    let capacity = output.count
    let status = key.withUnsafeBytes { keyBytes in
        iv.withUnsafeBytes { ivBytes in
            input.withUnsafeBytes { source in
                output.withUnsafeMutableBytes { target in
                    if ctr {
                        var handle: CCCryptorRef?
                        let created = CCCryptorCreateWithMode(CCOperation(kCCDecrypt), CCMode(kCCModeCTR),
                            CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding), ivBytes.baseAddress,
                            keyBytes.baseAddress, key.count, nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &handle)
                        guard created == kCCSuccess, let handle else { return created }
                        defer { CCCryptorRelease(handle) }
                        return CCCryptorUpdate(handle, source.baseAddress, input.count, target.baseAddress, capacity, &length)
                    }
                    return CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        keyBytes.baseAddress, key.count, ivBytes.baseAddress, source.baseAddress, input.count,
                        target.baseAddress, capacity, &length)
                }
            }
        }
    }
    guard status == kCCSuccess else { throw ArchiveError.format }
    output.count = length
    return output
}

enum SignalDesktop {
    private struct Configuration: Decodable {
        let encryptedKey: String
    }

    static var profile: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Signal", isDirectory: true)
    }

    static var isAvailable: Bool {
        FileManager.default.fileExists(atPath: profile.appendingPathComponent("sql/db.sqlite").path)
    }

    static func authorizedDatabaseKey() throws -> Data {
        let config = try JSONDecoder().decode(Configuration.self,
            from: Data(contentsOf: profile.appendingPathComponent("config.json")))
        let hex = Array(config.encryptedKey.utf8)
        guard hex.count.isMultiple(of: 2) else { throw ArchiveError.format }
        var wrapped = Data()
        for offset in stride(from: 0, to: hex.count, by: 2) {
            guard let byte = UInt8(String(decoding: hex[offset..<offset + 2], as: UTF8.self),
                                   radix: 16) else { throw ArchiveError.format }
            wrapped.append(byte)
        }
        guard wrapped.starts(with: Data("v10".utf8)), wrapped.count > 3,
              (wrapped.count - 3).isMultiple(of: 16) else { throw ArchiveError.format }

        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-a", "Signal Key", "-s", "Signal Safe Storage", "-w"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        var password = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if password.last == 10 { password.removeLast() }
        defer { password.resetBytes(in: 0..<password.count) }
        guard process.terminationStatus == 0, !password.isEmpty else {
            throw ArchiveError.authentication
        }

        let salt = Array("saltysalt".utf8)
        var wrappingKey = Data(count: 16)
        defer { wrappingKey.resetBytes(in: 0..<wrappingKey.count) }
        let result = password.withUnsafeBytes { passwordBytes in
            wrappingKey.withUnsafeMutableBytes { keyBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBytes.bindMemory(to: Int8.self).baseAddress, password.count,
                    salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                    keyBytes.bindMemory(to: UInt8.self).baseAddress, 16)
            }
        }
        guard result == kCCSuccess else { throw ArchiveError.authentication }
        let key = try aes(Data(wrapped.dropFirst(3)), key: wrappingKey,
                          iv: Data(repeating: 32, count: 16), ctr: false)
        guard key.count == 64,
              key.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            throw ArchiveError.authentication
        }
        return key
    }
}

func openEnvelope(_ data: Data, mac: Data, key: Data) throws -> Data {
    guard data.count >= 64, data.count % 16 == 0 else { throw ArchiveError.format }
    let signed = data.dropLast(32)
    guard HMAC<SHA256>.isValidAuthenticationCode(data.suffix(32), authenticating: signed,
            using: SymmetricKey(data: mac)) else { throw ArchiveError.authentication }
    return try aes(Data(signed.dropFirst(16)), key: key, iv: Data(signed.prefix(16)), ctr: false)
}

func inflateArchive(_ input: Data) throws -> Data {
    guard input.count <= Int(UInt32.max) else { throw ArchiveError.large }
    var stream = z_stream()
    guard inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
        throw ArchiveError.format
    }
    defer { inflateEnd(&stream) }
    return try input.withUnsafeBytes { source in
        stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: UInt8.self).baseAddress)
        stream.avail_in = UInt32(input.count)
        var result = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let status = chunk.withUnsafeMutableBufferPointer { buffer in
                stream.next_out = buffer.baseAddress
                stream.avail_out = UInt32(buffer.count)
                return inflate(&stream, Z_NO_FLUSH)
            }
            result.append(contentsOf: chunk.prefix(chunk.count - Int(stream.avail_out)))
            guard result.count <= 512 * 1024 * 1024 else { throw ArchiveError.large }
            if status == Z_STREAM_END { return result }
            guard status == Z_OK else { throw ArchiveError.format }
        }
    }
}

struct Attachment: Codable, Identifiable {
    let name: String
    let type: String
    let key: Data
    let hash: Data
    let size: Int
    let caption: String
    var id: String { key.count == 64 && hash.count == 32 ? (hash + key).sha.hex : name + type + caption }
    var encryptedName: String? { key.count == 64 && hash.count == 32 ? id : nil }
    init(_ pointer: Proto) throws {
        let locator = try pointer.child(13)
        name = pointer.string(7).isEmpty ? "Attachment" : pointer.string(7)
        type = pointer.string(4)
        caption = pointer.string(10)
        key = locator.data(9)
        hash = locator.data(10)
        size = Int(locator.numbers[3] ?? 0)
    }
    init(name: String, type: String, key: Data, hash: Data, size: Int, caption: String) {
        self.name = name
        self.type = type
        self.key = key
        self.hash = hash
        self.size = size
        self.caption = caption
    }

    func verify(at root: URL) throws {
        guard let encryptedName else { throw ArchiveError.missing }
        try verify(file: root.appendingPathComponent(encryptedName))
    }

    func verify(file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { throw ArchiveError.missing }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        guard length >= 64, length % 16 == 0 else { throw ArchiveError.format }
        try handle.seek(toOffset: 0)
        guard let iv = try handle.read(upToCount: 16), iv.count == 16 else { throw ArchiveError.format }
        var cryptor: CCCryptorRef?
        let created = key.prefix(32).withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                CCCryptorCreate(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionPKCS7Padding), keyBytes.baseAddress, 32, ivBytes.baseAddress, &cryptor)
            }
        }
        guard created == kCCSuccess, let cryptor else { throw ArchiveError.format }
        defer { CCCryptorRelease(cryptor) }
        var mac = HMAC<SHA256>(key: SymmetricKey(data: key.suffix(32)))
        mac.update(data: iv)
        var digest = SHA256()
        var remainingClear = size
        var remainingCipher = length - 48
        let blockSize = 1024 * 1024
        var plain = Data(count: blockSize + 16)
        let capacity = plain.count
        func hashPlaintext(_ written: Int) {
            let count = min(remainingClear, written)
            digest.update(data: plain.prefix(count))
            remainingClear -= count
        }
        while remainingCipher > 0 {
            let requested = Int(min(remainingCipher, UInt64(blockSize)))
            guard let chunk = try handle.read(upToCount: requested), !chunk.isEmpty else { throw ArchiveError.format }
            remainingCipher -= UInt64(chunk.count)
            mac.update(data: chunk)
            var written = 0
            let status = plain.withUnsafeMutableBytes { target in
                chunk.withUnsafeBytes { bytes in
                    CCCryptorUpdate(cryptor, bytes.baseAddress, chunk.count, target.baseAddress, capacity, &written)
                }
            }
            guard status == kCCSuccess else { throw ArchiveError.format }
            hashPlaintext(written)
        }
        guard let tag = try handle.read(upToCount: 32), tag.count == 32 else { throw ArchiveError.format }
        let mismatch = zip(mac.finalize(), tag).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) }
        guard mismatch == 0 else { throw ArchiveError.authentication }
        var written = 0
        let status = plain.withUnsafeMutableBytes { target in
            CCCryptorFinal(cryptor, target.baseAddress, capacity, &written)
        }
        guard status == kCCSuccess else { throw ArchiveError.format }
        hashPlaintext(written)
        guard remainingClear == 0, Data(digest.finalize()) == hash else { throw ArchiveError.authentication }
    }

    func read(at root: URL) throws -> Data {
        guard let encryptedName else { throw ArchiveError.missing }
        let url = root.appendingPathComponent(encryptedName)
        guard FileManager.default.fileExists(atPath: url.path) else { throw ArchiveError.missing }
        let bytes = try readBoundedFile(url, maximumBytes: 512 * 1024 * 1024,
                                        options: .mappedIfSafe)
        let plain = try openEnvelope(bytes, mac: Data(key.suffix(32)), key: Data(key.prefix(32)))
        guard size <= plain.count else { throw ArchiveError.format }
        let result = Data(plain.prefix(size))
        guard result.sha == hash else { throw ArchiveError.authentication }
        return result
    }
}

struct ReadReceipt: Codable, Identifiable {
    let recipient: String
    let name: String
    let status: String
    let timestamp: UInt64?
    var id: String { recipient + ":" + status }
    var date: Date? { timestamp.map { Date(timeIntervalSince1970: Double($0) / 1000) } }

    static func merge(_ newest: [Self]?, _ previous: [Self]?) -> [Self]? {
        guard newest != nil || previous != nil else { return nil }
        var receipts: [String: Self] = [:]
        for candidate in (newest ?? []) + (previous ?? []) {
            if let current = receipts[candidate.id] {
                let earliest = [current.timestamp, candidate.timestamp].compactMap { $0 }.min()
                receipts[candidate.id] = Self(recipient: current.recipient, name: current.name,
                                              status: current.status, timestamp: earliest)
            } else {
                receipts[candidate.id] = candidate
            }
        }
        return receipts.values.sorted { ($0.name, $0.status, $0.id) < ($1.name, $1.status, $1.id) }
    }
}

struct CallRecord: Codable {
    let type: String
    let direction: String?
    let outcome: String?
    let participant: String?
    let started: UInt64
    let ended: UInt64?
    var startDate: Date { Date(timeIntervalSince1970: Double(started) / 1000) }
    var endDate: Date? { ended.map { Date(timeIntervalSince1970: Double($0) / 1000) } }

    func retainingEnd(from older: Self?) -> Self {
        guard ended == nil, let older, older.started == started, older.type == type else { return self }
        return Self(type: type, direction: direction, outcome: outcome, participant: participant ?? older.participant,
                    started: started, ended: older.ended)
    }
}

struct Entry: Codable, Identifiable {
    var id: String
    var conversation: String
    let name: String
    let author: String
    let timestamp: UInt64
    let outgoing: Bool
    let text: String
    let quote: String
    let links: [String]
    var attachments: [Attachment]
    let snapshot: UInt64
    var readReceipts: [ReadReceipt]?
    var call: CallRecord?
    var date: Date { Date(timeIntervalSince1970: Double(timestamp) / 1000) }
}

struct Archive: Codable {
    var messages: [String: Entry] = [:]
    var imports: Set<String> = []
    var receipt: VerificationReceipt?
    var sourceAliases: [String: String]?
}

struct ArchiveImport {
    let entries: [Entry]
    let fingerprint: String
    let mediaRoot: URL
    var desktopMediaCounts: [String: Int]?
}

enum SignalBackup {
    static func read(_ folder: URL, recovery: String) throws -> ArchiveImport {
        let canonical = recovery.filter { !$0.isWhitespace }.lowercased()
            .replacingOccurrences(of: "#", with: "o").replacingOccurrences(of: "=", with: "0")
        guard canonical.utf8.count == 64,
              canonical.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) }) else {
            throw ArchiveError.key
        }
        let backupKey = derive(Data(canonical.utf8), Data("20240801_SIGNAL_BACKUP_KEY".utf8), 32)
        let metadataURL = folder.appendingPathComponent("metadata")
        let metadata = try Proto(readBoundedFile(metadataURL, maximumBytes: 1024 * 1024))
        let encrypted = try metadata.child(2)
        guard metadata.numbers[1] == 1, encrypted.data(1).count == 12, encrypted.data(2).count == 16 else {
            throw ArchiveError.format
        }
        let metadataKey = derive(backupKey, Data("20241011_SIGNAL_LOCAL_BACKUP_METADATA_KEY".utf8), 32)
        let backupID = try aes(encrypted.data(2), key: metadataKey,
                               iv: encrypted.data(1) + Data(repeating: 0, count: 4), ctr: true)
        let keys = derive(backupKey, Data("20241007_SIGNAL_BACKUP_ENCRYPT_MESSAGE_BACKUP:".utf8) + backupID, 64)
        let envelopeURL = folder.appendingPathComponent("main")
        let envelope = try readBoundedFile(envelopeURL, maximumBytes: 256 * 1024 * 1024 - 1,
                                           options: .mappedIfSafe)
        let fingerprint = envelope.sha.hex
        let data = try inflateArchive(openEnvelope(envelope, mac: Data(keys.prefix(32)), key: Data(keys.suffix(32))))
        let mediaRoot = folder.deletingLastPathComponent().appendingPathComponent("files")
        var cursor = data.startIndex
        let infoLength = try Proto.varint(data, &cursor)
        let info = try Proto(Proto.take(data, &cursor, infoLength))
        guard info.numbers[1] == 1 else { throw ArchiveError.format }
        let snapshotTime = info.numbers[2] ?? 0
        let account = backupID.hex
        var recipients: [UInt64: (String, String)] = [:]
        var chats: [UInt64: UInt64] = [:]
        var occurrence: [String: Int] = [:]
        var result: [Entry] = []
        while cursor < data.endIndex {
            let length = try Proto.varint(data, &cursor)
            let frame = try Proto(Proto.take(data, &cursor, length))
            if frame.blobs[2] != nil {
                let recipient = try frame.child(2)
                guard let id = recipient.numbers[1] else { continue }
                recipients[id] = try Self.recipient(recipient, id: id)
            }
            if frame.blobs[3] != nil {
                let chat = try frame.child(3)
                guard let id = chat.numbers[1], let recipient = chat.numbers[2] else { continue }
                chats[id] = recipient
            }
            if frame.blobs[6] != nil {
                let adHoc = try frame.child(6)
                if let id = adHoc.numbers[1], let timestamp = adHoc.numbers[4], timestamp > 0,
                   let recipient = adHoc.numbers[2], let link = recipients[recipient], link.0.hasPrefix("call-link:") {
                    let conversation = account + ":" + link.0
                    let call = CallRecord(type: "Call link", direction: nil, outcome: nil, participant: nil,
                                          started: timestamp, ended: nil)
                    result.append(Entry(id: conversation + ":" + String(id), conversation: conversation,
                        name: link.1, author: "", timestamp: timestamp, outgoing: false, text: call.type,
                        quote: "", links: [], attachments: [], snapshot: snapshotTime, call: call))
                }
            }
            guard frame.blobs[4] != nil else { continue }
            let item = try frame.child(4)
            guard let chat = item.numbers[1], let recipient = chats[chat], let thread = recipients[recipient],
                  let timestamp = item.numbers[3] else { continue }
            let author = recipients[item.numbers[2] ?? 0] ?? ("unknown", "Unknown sender")
            let conversation = account + ":" + thread.0
            let base = conversation + ":" + author.0 + ":" + String(timestamp)
            let counter = occurrence[base, default: 0]
            occurrence[base] = counter + 1
            let standard = try item.child(11)
            let previews = try standard.children(4)
            let sticker = try item.child(13).child(1)
            let story = try item.child(19)
            let storyReply = try story.child(1)
            var attachments = try standard.children(3).map { try Attachment($0.child(1)) }
            attachments += try previews.filter { $0.blobs[3] != nil }.map { try Attachment($0.child(3)) }
            if sticker.blobs[5] != nil { attachments.append(try Attachment(sticker.child(5))) }
            if standard.blobs[5] != nil { attachments.append(try Attachment(standard.child(5))) }
            if storyReply.blobs[2] != nil { attachments.append(try Attachment(storyReply.child(2))) }
            if item.blobs[18] != nil {
                let viewOnce = try item.child(18)
                if viewOnce.blobs[1] != nil { attachments.append(try Attachment(viewOnce.child(1).child(1))) }
            }
            var body = try standard.child(2).string(1)
            if body.isEmpty && item.blobs[11] == nil {
                if item.blobs[19] != nil {
                    body = try storyReply.child(1).string(1)
                    if body.isEmpty { body = story.string(2) }
                } else {
                    let labels = [12: "Contact card", 13: "Sticker", 14: "Deleted message",
                                  15: "Conversation event", 16: "Payment", 17: "Gift badge",
                                  18: "View-once message", 20: "Poll", 22: "Removed by an admin"]
                    body = labels.keys.sorted().first(where: { item.blobs[$0] != nil }).flatMap { labels[$0] }
                        ?? "Unsupported message"
                }
            }
            let call = try Self.callRecord(in: item.child(15), fallback: timestamp, recipients: recipients)
            let receipts = try item.child(9).children(1).compactMap { status -> ReadReceipt? in
                guard let id = status.numbers[1], let recipient = recipients[id], recipient.0 != "self" else { return nil }
                let label: String
                if status.blobs[6] != nil { label = "Read" }
                else if status.blobs[7] != nil { label = "Viewed" }
                else { return nil }
                let date = status.numbers[2].flatMap { $0 > 0 ? $0 : nil }
                return ReadReceipt(recipient: recipient.0, name: recipient.1, status: label, timestamp: date)
            }
            result.append(Entry(id: base + ":" + String(counter), conversation: conversation,
                name: thread.1, author: author.1, timestamp: timestamp, outgoing: item.blobs[9] != nil,
                text: call?.type ?? body, quote: try standard.child(1).child(3).string(1),
                links: previews.map { $0.string(1) }, attachments: attachments, snapshot: snapshotTime,
                readReceipts: receipts.isEmpty ? nil : ReadReceipt.merge(receipts, nil), call: call))
        }
        return ArchiveImport(entries: result, fingerprint: fingerprint, mediaRoot: mediaRoot)
    }

    static func callRecord(in update: Proto, fallback: UInt64,
                           recipients: [UInt64: (String, String)]) throws -> CallRecord? {
        if update.blobs[7] != nil {
            let call = try update.child(7)
            let type = call.numbers[2] == 2 ? "Video call" : "Audio call"
            let direction = call.numbers[3] == 2 ? "Outgoing" : "Incoming"
            let outcomes: [UInt64: String] = [0: "Accepted", 1: "Accepted", 2: "Not accepted",
                                               3: "Missed", 4: "Missed during a notification profile"]
            return CallRecord(type: type, direction: direction, outcome: outcomes[call.numbers[4] ?? 0],
                              participant: nil, started: call.numbers[5].flatMap { $0 > 0 ? $0 : nil } ?? fallback, ended: nil)
        }
        if update.blobs[8] != nil {
            let call = try update.child(8)
            let outcomes: [UInt64: String] = [2: "Joined", 3: "Ringing", 4: "Accepted", 5: "Declined",
                                               6: "Missed", 7: "Missed during a notification profile", 8: "Outgoing ring"]
            let started = call.numbers[5].flatMap { $0 > 0 ? $0 : nil } ?? fallback
            let ended = call.numbers[6].flatMap { $0 > 0 && $0 >= started ? $0 : nil }
            let initiator = (call.numbers[4] ?? call.numbers[3]).flatMap { recipients[$0]?.1 }
            return CallRecord(type: "Group call", direction: nil, outcome: outcomes[call.numbers[2] ?? 0],
                              participant: initiator, started: started, ended: ended)
        }
        return nil
    }

    static func recipient(_ value: Proto, id: UInt64) throws -> (String, String) {
        if value.blobs[5] != nil { return ("self", "Note to Self") }
        if value.blobs[6] != nil { return ("release", "Signal release notes") }
        if value.blobs[7] != nil {
            let link = try value.child(7)
            let title = link.string(3)
            let identity = link.data(1).isEmpty ? String(id) : link.data(1).sha.hex
            return ("call-link:" + identity, title.isEmpty ? "Call Link" : title)
        }
        if value.blobs[3] != nil {
            let group = try value.child(3)
            let title = try group.child(5).child(2).string(1)
            return ("group:" + (group.data(1).isEmpty ? String(id) : group.data(1).sha.hex),
                    title.isEmpty ? "Group" : title)
        }
        let contact = try value.child(2)
        let nickname = try contact.child(16)
        let phone = contact.numbers[4].map { "+\($0)" } ?? ""
        let options = [
            [nickname.string(1), nickname.string(2)], [contact.string(20)],
            [contact.string(18), contact.string(19)], [contact.string(11), contact.string(12)],
            [contact.string(3)], [phone]
        ]
        let name = options.map { $0.filter { !$0.isEmpty }.joined(separator: " ") }.first { !$0.isEmpty }
        let identifier = [contact.data(1).hex, contact.data(2).hex, phone, contact.string(3)]
            .first { !$0.isEmpty } ?? "unknown:" + String(id)
        return ("contact:" + identifier, name ?? "Unknown contact")
    }
}
