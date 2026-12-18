import Foundation
import CryptoKit
import CommonCrypto

struct VerificationReceipt: Codable {
    struct Issue: Codable, Identifiable {
        let id: String
        let conversation: String
        let filename: String
        let reason: String
        var encryptedName: String?
    }
    let checked: Date
    let snapshotsAdded: Int?
    let messagesAdded: Int?
    let previouslyArchived: Int?
    var uncertainMatches: Int?
    var matchReasons: [String: Int]?
    var desktopMediaCounts: [String: Int]?
    var desktopImportCounts: [String: Int]?
    var previousAttachmentIssues: Int?
    var newAttachmentIssues: Int?
    var resolvedAttachmentIssues: Int?
    var repairedAttachmentReferences: Int?
    let verified: Int
    let encryptedBytes: Int64
    let issues: [Issue]
}

enum StorageError: LocalizedError {
    case unavailable, noArchive, destination, passwordLength, backupFailed, rollbackFailed
    var errorDescription: String? {
        switch self {
        case .passwordLength: "Choose a new password of at least 12 characters."
        case .unavailable: "The archive folder is unavailable. Reconnect the drive and choose the folder again."
        case .noArchive: "Choose the folder containing an existing Conversation Archive database."
        case .destination: "Choose a different location. The destination archive must not already exist."
        case .backupFailed: "The archive could not be backed up safely. The import was cancelled and your existing archive was not changed."
        case .rollbackFailed: "The import failed and automatic rollback could not be completed. Your pre-import backup has been preserved in the ImportBackups folder. Do not delete it."
        }
    }
}

struct Store {
    let root: URL
    var allowsCreatingRoot = false
    var database: URL { root.appendingPathComponent("archive.db") }
    var media: URL { root.appendingPathComponent("Media", isDirectory: true) }
    var exists: Bool { FileManager.default.fileExists(atPath: database.path) }

    static func local() throws -> Store {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
        return Store(root: support.appendingPathComponent("ConversationArchive", isDirectory: true), allowsCreatingRoot: true)
    }

    func passwordKey(_ password: String, salt: Data) throws -> SymmetricKey {
        let bytes = Data(password.utf8)
        var output = Data(count: 32)
        let status = bytes.withUnsafeBytes { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                output.withUnsafeMutableBytes { target in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.bindMemory(to: Int8.self).baseAddress, bytes.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                        target.bindMemory(to: UInt8.self).baseAddress, 32)
                }
            }
        }
        guard status == kCCSuccess else { throw ArchiveError.format }
        return SymmetricKey(data: output)
    }

    func open(password: String, allowCreate: Bool = true) throws -> (Data, SymmetricKey, Archive) {
        if allowsCreatingRoot && allowCreate {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        return try withLock {
            if exists {
                let data = try Data(contentsOf: database)
                guard data.count > 16 else { throw ArchiveError.format }
                let salt = Data(data.prefix(16))
                let key = try passwordKey(password, salt: salt)
                return (salt, key, try decode(data, salt: salt, key: key))
            }
            guard allowCreate else { throw StorageError.noArchive }
            var generator = SystemRandomNumberGenerator()
            let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255, using: &generator) })
            let key = try passwordKey(password, salt: salt)
            let archive = Archive()
            try save(archive, salt: salt, key: key)
            return (salt, key, archive)
        }
    }

    func decode(_ data: Data, salt: Data, key: SymmetricKey) throws -> Archive {
        guard data.prefix(16) == salt else { throw ArchiveError.authentication }
        let plain: Data
        do {
            plain = try AES.GCM.open(AES.GCM.SealedBox(combined: Data(data.dropFirst(16))), using: key,
                                     authenticating: salt)
        } catch {
            throw ArchiveError.authentication
        }
        return try JSONDecoder().decode(Archive.self, from: plain)
    }

    func save(_ archive: Archive, salt: Data, key: SymmetricKey) throws {
        try seal(archive, salt: salt, key: key).write(to: database, options: .atomic)
    }

    private func seal(_ archive: Archive, salt: Data, key: SymmetricKey) throws -> Data {
        let encrypted = try AES.GCM.seal(JSONEncoder().encode(archive), using: key, authenticating: salt)
        guard let box = encrypted.combined else { throw ArchiveError.format }
        return salt + box
    }

    func changePassword(current: String, new: String) throws -> (Data, SymmetricKey, Archive) {
        guard new.count >= 12 else { throw StorageError.passwordLength }
        return try withLock {
            let existing = try Data(contentsOf: database)
            guard existing.count > 16 else { throw ArchiveError.format }
            let oldSalt = Data(existing.prefix(16))
            let oldKey = try passwordKey(current, salt: oldSalt)
            let archive = try decode(existing, salt: oldSalt, key: oldKey)

            var generator = SystemRandomNumberGenerator()
            let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255, using: &generator) })
            let key = try passwordKey(new, salt: salt)
            let staged = root.appendingPathComponent(".rotation-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: staged) }
            let data = try seal(archive, salt: salt, key: key)
            try data.write(to: staged, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
            let verified = try decode(Data(contentsOf: staged), salt: salt, key: key)
            guard Darwin.rename(staged.path, database.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return (salt, key, verified)
        }
    }

    func withLock<T>(_ operation: () throws -> T) throws -> T {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &directory), directory.boolValue else {
            throw StorageError.unavailable
        }
        let descriptor = Darwin.open(root.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.EACCES) }
        defer { Darwin.close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        defer { flock(descriptor, LOCK_UN) }
        return try operation()
    }

    func merge(_ imports: [ArchiveImport], salt: Data, key: SymmetricKey) throws -> (Archive, Int, Int) {
        try withLock {
            let recoveryBackup = try createImportRecoveryBackup()
            do {
                var archive = try decode(Data(contentsOf: database), salt: salt, key: key)
                try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let before = archive.messages.count
                let previousIssueIDs = archive.receipt.map { Set($0.issues.map(\.id)) }
                let knownIssues = Set(archive.receipt?.issues.compactMap(\.encryptedName) ?? [])
                var copiedMedia = Set<String>()
                var encountered = Set<String>()
                var alreadyArchived = 0
                var count = 0
                var matchReasons: [String: Int] = [:]
                var desktopMediaCounts: [String: Int]?
                var desktopImportCounts: [String: Int]?
                var repairedReferences = 0
                var aliases = archive.sourceAliases ?? [:]
                for batch in imports {
                    if let mediaCounts = batch.desktopMediaCounts {
                        desktopMediaCounts = (desktopMediaCounts ?? [:]).merging(mediaCounts, uniquingKeysWith: +)
                    }
                    if let importCounts = batch.desktopImportCounts {
                        desktopImportCounts = (desktopImportCounts ?? [:]).merging(importCounts, uniquingKeysWith: +)
                    }
                    let byIdentity = Dictionary(grouping: archive.messages.values, by: \.crossSourceIdentity)
                    var matches: [String: String] = [:]
                    var conversations: [String: Set<String>] = [:]
                    var unresolved: [String: String] = [:]
                    for entry in batch.entries {
                        if let id = aliases[entry.id], let old = archive.messages[id] {
                            matches[entry.id] = id
                            conversations[entry.conversation, default: []].insert(old.conversation)
                        } else if archive.messages[entry.id] == nil, let identity = entry.crossSourceIdentity {
                            let candidates = (byIdentity[identity] ?? []).filter { $0.isDesktopEntry != entry.isDesktopEntry }
                            let comparisons = candidates.map { ($0, entry.contentDifferences(from: $0)) }
                            let equal = comparisons.filter { $0.1.isEmpty }.map(\.0)
                            if equal.count == 1, let old = equal.first {
                                matches[entry.id] = old.id
                                conversations[entry.conversation, default: []].insert(old.conversation)
                            } else if !candidates.isEmpty {
                                if equal.isEmpty {
                                    let fields = Set(comparisons.flatMap(\.1)).sorted()
                                    unresolved[entry.id] = "Differs in " + fields.joined(separator: ", ")
                                } else {
                                    unresolved[entry.id] = "Multiple matching archive records"
                                }
                            }
                        }
                    }
                    let competingMatches = Dictionary(grouping: matches.keys, by: { matches[$0] ?? "" })
                    for entry in batch.entries {
                        let proposedID = matches[entry.id]
                        var reason = unresolved[entry.id]
                        if (proposedID.flatMap { competingMatches[$0]?.count } ?? 0) > 1 {
                            reason = "Multiple source records target one archived record"
                        } else if proposedID == nil && archive.messages[entry.id] == nil
                                  && (conversations[entry.conversation]?.count ?? 0) > 1 {
                            reason = reason ?? "Conversation has multiple archive destinations"
                        }
                        if let reason {
                            matchReasons[reason, default: 0] += 1
                            continue
                        }
                        let mergedSources = proposedID.flatMap { archive.messages[$0] }
                            .map { $0.isDesktopEntry != entry.isDesktopEntry } ?? false
                        var entry = entry
                        if let proposedID, let old = archive.messages[proposedID] {
                            aliases[entry.id] = proposedID
                            entry.id = proposedID
                            entry.conversation = old.conversation
                        } else if let conversation = conversations[entry.conversation]?.first {
                            entry.conversation = conversation
                        }
                        if encountered.insert(entry.id).inserted && archive.messages[entry.id] != nil {
                            alreadyArchived += 1
                        }
                        for attachment in entry.attachments {
                            guard let name = attachment.encryptedName else { continue }
                            let source = batch.mediaRoot.appendingPathComponent(String(name.prefix(2))).appendingPathComponent(name)
                            let destination = media.appendingPathComponent(name)
                            let manager = FileManager.default
                            guard !copiedMedia.contains(name), manager.fileExists(atPath: source.path) else { continue }
                            let exists = manager.fileExists(atPath: destination.path)
                            if exists && !knownIssues.contains(name) { continue }
                            let pending = media.appendingPathComponent(UUID().uuidString)
                            defer { try? manager.removeItem(at: pending) }
                            try manager.copyItem(at: source, to: pending)
                            if exists {
                                guard (try? attachment.verify(file: pending)) != nil else { continue }
                                _ = try manager.replaceItemAt(destination, withItemAt: pending)
                            } else {
                                try manager.moveItem(at: pending, to: destination)
                            }
                            copiedMedia.insert(name)
                        }
                        if let old = archive.messages[entry.id] {
                            let newest = old.snapshot > entry.snapshot ? old : entry
                            let previous = old.snapshot > entry.snapshot ? entry : old
                            let hasSupplementalMedia = mergedSources && newest.hasEquivalentAttachmentSubset(of: previous)
                            let primaryMedia = hasSupplementalMedia && previous.attachments.count > newest.attachments.count
                                ? previous.attachments : newest.attachments
                            let alternateMedia = hasSupplementalMedia && previous.attachments.count > newest.attachments.count
                                ? newest.attachments : previous.attachments
                            let preferred = mergedSources ? primaryMedia.map { current in
                                guard current.hash.count == 32, !available(current, excluding: knownIssues, copied: copiedMedia),
                                      let fallback = alternateMedia.first(where: {
                                          $0.hash == current.hash && available($0, excluding: knownIssues, copied: copiedMedia)
                                      }) else { return current }
                                return fallback
                            } : newest.attachments
                            let retained = Set(preferred.compactMap(\.encryptedName))
                            let retainedHashes = Set(preferred.filter {
                                available($0, excluding: knownIssues, copied: copiedMedia)
                            }.map(\.hash))
                            let earlier = alternateMedia.filter {
                                guard let name = $0.encryptedName else { return false }
                                if hasSupplementalMedia { return false }
                                return !retained.contains(name) && (!mergedSources || !retainedHashes.contains($0.hash))
                            }
                            let deleted = ["Deleted message", "Removed by an admin"].contains(newest.text)
                            let sameMessage = newest.text == previous.text && newest.links == previous.links &&
                                newest.attachments.map(\.hash) == previous.attachments.map(\.hash)
                            archive.messages[entry.id] = Entry(id: newest.id, conversation: newest.conversation,
                                name: newest.name, author: newest.author, timestamp: newest.timestamp,
                                outgoing: newest.outgoing, text: deleted && !previous.text.isEmpty ? previous.text : newest.text,
                                quote: newest.quote, links: deleted ? previous.links : newest.links,
                                attachments: preferred + earlier, snapshot: newest.snapshot,
                                readReceipts: ReadReceipt.merge(newest.readReceipts, (sameMessage || hasSupplementalMedia) ? previous.readReceipts : nil),
                                call: newest.call?.retainingEnd(from: previous.call) ?? previous.call,
                                revisions: newest.revisions ?? previous.revisions,
                                reactions: sameMessage ? (newest.reactions ?? previous.reactions) : newest.reactions)
                        } else {
                            archive.messages[entry.id] = entry
                        }
                    }
                    if batch.desktopMediaCounts != nil {
                        repairedReferences += try repairAttachments(in: &archive, using: batch,
                                                                   knownIssues: knownIssues, copied: &copiedMedia)
                    }
                    if archive.imports.insert(batch.fingerprint).inserted { count += 1 }
                }
                let added = archive.messages.count - before
                archive.sourceAliases = aliases.isEmpty ? nil : aliases
                archive.receipt = try audit(archive, importCounts: (count, added, alreadyArchived))
                archive.receipt?.uncertainMatches = matchReasons.values.reduce(0, +)
                archive.receipt?.matchReasons = matchReasons
                archive.receipt?.desktopMediaCounts = desktopMediaCounts
                archive.receipt?.desktopImportCounts = desktopImportCounts
                if desktopMediaCounts != nil { archive.receipt?.repairedAttachmentReferences = repairedReferences }
                if let previousIssueIDs, let current = archive.receipt {
                    let currentIDs = Set(current.issues.map(\.id))
                    archive.receipt?.previousAttachmentIssues = previousIssueIDs.count
                    archive.receipt?.newAttachmentIssues = currentIDs.subtracting(previousIssueIDs).count
                    archive.receipt?.resolvedAttachmentIssues = previousIssueIDs.subtracting(currentIDs).count
                }
                try save(archive, salt: salt, key: key)
                return (archive, added, count)

            } catch {
                do {
                    try restoreImportRecoveryBackup(recoveryBackup)
                } catch {
                    throw StorageError.rollbackFailed
                }
                throw error
            }
        }
    }

    /// Creates a durable pre-import copy of the encrypted archive database and its media.
    /// A failed backup aborts the import before any archive or media mutation can occur.
    private func createImportRecoveryBackup() throws -> URL {
        let manager = FileManager.default
        let backups = root.appendingPathComponent("ImportBackups", isDirectory: true)
        let identifier = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            + "-" + UUID().uuidString
        let final = backups.appendingPathComponent(identifier, isDirectory: true)
        let staging = backups.appendingPathComponent(".staging-" + UUID().uuidString, isDirectory: true)
        do {
            try manager.createDirectory(at: backups, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            guard manager.fileExists(atPath: database.path) else { throw StorageError.backupFailed }
            try manager.copyItem(at: database, to: staging.appendingPathComponent("archive.db"))
            if manager.fileExists(atPath: media.path) {
                try manager.copyItem(at: media, to: staging.appendingPathComponent("Media", isDirectory: true))
            }
            try manager.createDirectory(at: staging.appendingPathComponent("Media", isDirectory: true),
                                        withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            try Data((identifier + "\nCreated before an archive import. Contains the encrypted archive database and media.\n")
                .utf8).write(to: staging.appendingPathComponent("BACKUP-INFO.txt"), options: .atomic)
            try manager.moveItem(at: staging, to: final)
            return final
        } catch {
            try? manager.removeItem(at: staging)
            try? manager.removeItem(at: final)
            throw StorageError.backupFailed
        }
    }

    /// Restores the pre-import database and media if any import or final archive save fails.
    /// The backup itself is never removed, even after a successful rollback.
    private func restoreImportRecoveryBackup(_ backup: URL) throws {
        let manager = FileManager.default
        let stagedDatabase = root.appendingPathComponent(".rollback-db-" + UUID().uuidString)
        let stagedMedia = root.appendingPathComponent(".rollback-media-" + UUID().uuidString, isDirectory: true)
        let previousMedia = root.appendingPathComponent(".failed-import-media-" + UUID().uuidString, isDirectory: true)
        defer {
            try? manager.removeItem(at: stagedDatabase)
            try? manager.removeItem(at: stagedMedia)
        }
        try manager.copyItem(at: backup.appendingPathComponent("archive.db"), to: stagedDatabase)
        try manager.copyItem(at: backup.appendingPathComponent("Media", isDirectory: true), to: stagedMedia)
        guard Darwin.rename(stagedDatabase.path, database.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let hadMedia = manager.fileExists(atPath: media.path)
        if hadMedia {
            try manager.moveItem(at: media, to: previousMedia)
        }
        do {
            try manager.moveItem(at: stagedMedia, to: media)
            if hadMedia { try? manager.removeItem(at: previousMedia) }
        } catch {
            if hadMedia && !manager.fileExists(atPath: media.path) {
                try? manager.moveItem(at: previousMedia, to: media)
            }
            throw error
        }
    }

    private func repairAttachments(in archive: inout Archive, using batch: ArchiveImport,
                                   knownIssues: Set<String>, copied: inout Set<String>) throws -> Int {
        let manager = FileManager.default
        var sources: [Data: Attachment] = [:]
        for attachment in batch.entries.lazy.flatMap(\.attachments) {
            guard sources[attachment.hash] == nil, let name = attachment.encryptedName,
                  manager.fileExists(atPath: batch.mediaRoot
                    .appendingPathComponent(String(name.prefix(2))).appendingPathComponent(name).path) else { continue }
            sources[attachment.hash] = attachment
        }
        var verified: [String: Bool] = [:]
        var repairs = 0
        for id in Array(archive.messages.keys) {
            guard var entry = archive.messages[id] else { continue }
            for index in entry.attachments.indices {
                let current = entry.attachments[index]
                guard !available(current, excluding: knownIssues, copied: copied),
                      let candidate = sources[current.hash], candidate.size == current.size,
                      let name = candidate.encryptedName else { continue }
                if verified[name] == nil {
                    let target = media.appendingPathComponent(name)
                    if (try? candidate.verify(file: target)) != nil {
                        verified[name] = true
                    } else {
                        let source = batch.mediaRoot.appendingPathComponent(String(name.prefix(2))).appendingPathComponent(name)
                        let staged = media.appendingPathComponent(UUID().uuidString)
                        defer { try? manager.removeItem(at: staged) }
                        try manager.copyItem(at: source, to: staged)
                        if (try? candidate.verify(file: staged)) == nil {
                            verified[name] = false
                        } else {
                            if manager.fileExists(atPath: target.path) {
                                _ = try manager.replaceItemAt(target, withItemAt: staged)
                            } else {
                                try manager.moveItem(at: staged, to: target)
                            }
                            verified[name] = true
                            copied.insert(name)
                        }
                    }
                }
                if verified[name] == true {
                    entry.attachments[index] = Attachment(name: current.name, type: current.type,
                        key: candidate.key, hash: current.hash, size: current.size, caption: current.caption)
                    repairs += 1
                }
            }
            archive.messages[id] = entry
        }
        return repairs
    }

    private func available(_ attachment: Attachment, excluding knownIssues: Set<String>,
                           copied: Set<String>) -> Bool {
        guard let name = attachment.encryptedName else { return false }
        return copied.contains(name) || (!knownIssues.contains(name)
            && FileManager.default.fileExists(atPath: media.appendingPathComponent(name).path))
    }

    func verify(salt: Data, key: SymmetricKey) throws -> Archive {
        try withLock {
            var archive = try decode(Data(contentsOf: database), salt: salt, key: key)
            archive.receipt = try audit(archive)
            try save(archive, salt: salt, key: key)
            return archive
        }
    }

    private func audit(_ archive: Archive, importCounts: (Int, Int, Int)? = nil) throws -> VerificationReceipt {
        var results: [String: String] = [:]
        var issues: [VerificationReceipt.Issue] = []
        var reported = Set<String>()
        for entry in archive.messages.values.sorted(by: { $0.id < $1.id }) {
            for (index, attachment) in entry.attachments.enumerated() {
                let reference = attachment.encryptedName ?? entry.id + ":" + String(index)
                let result: String
                if let cached = results[reference] {
                    result = cached
                } else {
                    do {
                        try attachment.verify(at: media)
                        result = ""
                    } catch ArchiveError.missing {
                        result = "Missing from the archive"
                    } catch ArchiveError.authentication {
                        result = "Authentication failed"
                    } catch ArchiveError.format {
                        result = "Damaged or unsupported format"
                    } catch {
                        result = "Could not read the file"
                    }
                    results[reference] = result
                }
                let issueID = entry.conversation + "|" + reference
                if !result.isEmpty, reported.insert(issueID).inserted {
                    issues.append(.init(id: issueID, conversation: entry.name, filename: attachment.name,
                                        reason: result, encryptedName: attachment.encryptedName))
                }
            }
        }
        let manager = FileManager.default
        let files = manager.fileExists(atPath: media.path)
            ? try manager.contentsOfDirectory(at: media, includingPropertiesForKeys: [.fileSizeKey]) : []
        let bytes = try ([database] + files).reduce(Int64(0)) { total, url in
            total + Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        return VerificationReceipt(checked: Date(), snapshotsAdded: importCounts?.0, messagesAdded: importCounts?.1,
                                   previouslyArchived: importCounts?.2, verified: results.values.filter(\.isEmpty).count,
                                   encryptedBytes: bytes, issues: issues)
    }

    func copy(to parent: URL, salt: Data, key: SymmetricKey) throws -> Store {
        try withLock {
            let manager = FileManager.default
            let target = parent.appendingPathComponent("ConversationArchive", isDirectory: true)
            let sourcePath = root.resolvingSymlinksInPath().standardizedFileURL.path
            let targetPath = target.resolvingSymlinksInPath().standardizedFileURL.path
            guard targetPath != sourcePath, !targetPath.hasPrefix(sourcePath + "/"),
                  !manager.fileExists(atPath: target.path) else { throw StorageError.destination }
            let stage = parent.appendingPathComponent(".ConversationArchive-" + UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: stage, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: stage) }
            let staged = Store(root: stage)
            try manager.copyItem(at: database, to: staged.database)
            if manager.fileExists(atPath: media.path) { try manager.copyItem(at: media, to: staged.media) }
            _ = try staged.verify(salt: salt, key: key)
            try manager.moveItem(at: stage, to: target)
            return Store(root: target)
        }
    }

    static func mediaReady(for folder: URL) throws -> Bool {
        let path = folder.appendingPathComponent("files")
        guard FileManager.default.fileExists(atPath: path.path) else { return false }
        let files = try Data(contentsOf: path)
        let mediaRoot = folder.deletingLastPathComponent().appendingPathComponent("files")
        var index = files.startIndex
        while index < files.endIndex {
            let length = try Proto.varint(files, &index)
            let frame = try Proto(Proto.take(files, &index, length))
            let name = frame.string(1)
            let hex = name.utf8
            guard hex.count == 64, hex.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw ArchiveError.format
            }
            let url = mediaRoot.appendingPathComponent(String(name.prefix(2))).appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) { return false }
        }
        return true
    }

    static func snapshots(in folder: URL) throws -> [URL] {
        let manager = FileManager.default
        func isSnapshot(_ url: URL) -> Bool {
            ["main", "metadata"].allSatisfy { manager.fileExists(atPath: url.appendingPathComponent($0).path) }
        }
        if isSnapshot(folder) { return [folder] }
        let children = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                       options: [.skipsHiddenFiles])
        let snapshots = children.filter { $0.lastPathComponent.hasPrefix("signal-backup-") && isSnapshot($0) }
        guard !snapshots.isEmpty else { throw ArchiveError.format }
        return snapshots.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

private extension Entry {
    var isDesktopEntry: Bool { id.hasPrefix("desktop-") }

    var crossSourceIdentity: String? {
        let parts = id.split(separator: ":")
        guard parts.count >= 5, parts[1] == "contact" || parts[1] == "group" || parts[1] == "self",
              let sentAt = UInt64(parts[parts.count - 2]), sentAt == timestamp else { return nil }
        return parts.dropFirst().dropLast().joined(separator: ":") + (outgoing ? ":out" : ":in")
    }

    func hasEquivalentAttachmentSubset(of other: Entry) -> Bool {
        guard call == nil, other.call == nil, !text.isEmpty, text == other.text, links == other.links,
              attachments.count != other.attachments.count else { return false }
        let lhs = attachments.map(\.hash)
        let rhs = other.attachments.map(\.hash)
        let (smaller, larger) = lhs.count < rhs.count ? (lhs, rhs) : (rhs, lhs)
        guard !smaller.isEmpty, larger.allSatisfy({ $0.count == 32 }),
              smaller.allSatisfy({ $0.count == 32 }) else { return false }
        var matched = 0
        for hash in larger where matched < smaller.count && hash == smaller[matched] {
            matched += 1
        }
        return matched == smaller.count
    }

    func contentDifferences(from other: Entry) -> [String] {
        if let call, let previous = other.call {
            var fields: [String] = []
            if call.type != previous.type { fields.append("call type") }
            if call.started != previous.started { fields.append("call start time") }
            return fields
        }
        if call != nil || other.call != nil { return ["call record presence"] }
        var fields: [String] = []
        if text != other.text { fields.append("message text") }
        if links != other.links { fields.append("links") }
        let hashes = attachments.map(\.hash)
        let otherHashes = other.attachments.map(\.hash)
        if hashes.count != otherHashes.count {
            if !hasEquivalentAttachmentSubset(of: other) { fields.append("attachment count") }
        } else if hashes != otherHashes {
            fields.append("attachment hashes or order")
        }
        if fields.isEmpty && text.isEmpty && links.isEmpty && hashes.isEmpty {
            fields.append("no comparable content")
        }
        return fields
    }
}
