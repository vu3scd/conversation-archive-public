#!/bin/bash
set -euo pipefail

if [[ $# != 2 ]]; then
    printf 'Usage: %s <archive folder> <Signal backup snapshot folder>\n' "$0" >&2
    exit 2
fi

repo="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat >"$work/main.swift" <<'SWIFT'
import Darwin
import Foundation

func hiddenInput(_ prompt: String) throws -> String {
    guard let response = getpass(prompt) else { throw ArchiveError.authentication }
    let length = strlen(response)
    defer { memset(response, 0, length) }
    guard length > 0 else { throw ArchiveError.authentication }
    return String(cString: response)
}

struct MediaIdentity: Hashable {
    let hash: Data
    let size: Int

    init?(_ attachment: Attachment) {
        guard attachment.hash.count == 32, attachment.size >= 0 else { return nil }
        hash = attachment.hash
        size = attachment.size
    }
}

func diagnose() throws {
    let archiveRoot = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let snapshot = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    let store = Store(root: archiveRoot)
    let data = try Data(contentsOf: store.database)
    guard data.count > 16 else { throw ArchiveError.format }
    let salt = Data(data.prefix(16))
    let key = try store.passwordKey(try hiddenInput("Test archive password: "), salt: salt)
    let archive = try store.decode(data, salt: salt, key: key)
    let backup = try SignalBackup.read(snapshot, recovery: try hiddenInput("Signal backup recovery key: "))

    let manager = FileManager.default
    var exactBackupNames = Set<String>()
    var backupByIdentity: [MediaIdentity: [Attachment]] = [:]
    var backupReferences = 0, referencesWithFile = 0, referencesWithoutFile = 0, referencesWithoutKey = 0

    func backupFile(_ name: String) -> URL {
        backup.mediaRoot.appendingPathComponent(String(name.prefix(2))).appendingPathComponent(name)
    }

    for attachment in backup.entries.lazy.flatMap(\.attachments) {
        backupReferences += 1
        guard let name = attachment.encryptedName, let identity = MediaIdentity(attachment) else {
            referencesWithoutKey += 1
            continue
        }
        guard manager.fileExists(atPath: backupFile(name).path) else {
            referencesWithoutFile += 1
            continue
        }
        referencesWithFile += 1
        if exactBackupNames.insert(name).inserted { backupByIdentity[identity, default: []].append(attachment) }
    }

    var archiveHealth: [String: Bool] = [:]
    var candidateHealth: [String: Bool] = [:]
    var unhealthyReferences = 0
    var counts: [String: Int] = [:]

    func backupCandidateVerifies(_ candidate: Attachment) -> Bool {
        guard let name = candidate.encryptedName else { return false }
        if let cached = candidateHealth[name] { return cached }
        let result = (try? candidate.verify(file: backupFile(name))) != nil
        candidateHealth[name] = result
        return result
    }

    for attachment in archive.messages.values.lazy.flatMap(\.attachments) {
        if let name = attachment.encryptedName {
            if archiveHealth[name] == nil {
                archiveHealth[name] = (try? attachment.verify(at: store.media)) != nil
            }
            if archiveHealth[name] == true { continue }
        }
        unhealthyReferences += 1
        guard let identity = MediaIdentity(attachment) else {
            counts["No usable hash or size in the archive", default: 0] += 1
            continue
        }
        guard let candidates = backupByIdentity[identity] else {
            counts["No backup file with the same hash and size", default: 0] += 1
            continue
        }
        if candidates.contains(where: {
            $0.encryptedName == attachment.encryptedName && backupCandidateVerifies($0)
        }) {
            counts["Verified backup file with the same storage ID", default: 0] += 1
        } else if candidates.contains(where: backupCandidateVerifies) {
            counts["Verified backup file with a different storage ID", default: 0] += 1
        } else {
            counts["Matching backup files failed verification", default: 0] += 1
        }
    }

    print("Archive records: \(archive.messages.count)")
    print("Backup records: \(backup.entries.count)")
    print("Backup attachment references: \(backupReferences)")
    print("  Local file present: \(referencesWithFile)")
    print("  Local file absent: \(referencesWithoutFile)")
    print("  No usable key, hash or size: \(referencesWithoutKey)")
    print("Unhealthy archive attachment references: \(unhealthyReferences)")
    for reason in counts.keys.sorted() { print("  \(reason): \(counts[reason, default: 0])") }
}

do {
    try diagnose()
} catch {
    fputs("Diagnostic stopped: \(error.localizedDescription)\n", stderr)
    exit(1)
}
SWIFT

swiftc -module-cache-path "$work/cache" "$repo/Archive.swift" "$repo/Store.swift" "$work/main.swift" -lz -o "$work/diagnose"
"$work/diagnose" "$1" "$2"
