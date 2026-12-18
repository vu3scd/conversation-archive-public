import Foundation

struct DesktopRevision: Equatable {
    let timestamp: UInt64
    let text: String
    let attachmentCount: Int
}

struct DesktopReactionRecord: Decodable {
    let emoji: String?
    let fromId: String?
    let messageId: String?
    let timestamp: Int64?
}

struct DesktopReactionValue: Equatable {
    let emoji: String
    let author: String
    let timestamp: UInt64?
}

enum DesktopImportMetadata {
    static func revisions(from history: [[String: Any]], attachmentCounts: [Int: Int]) -> [DesktopRevision] {
        history.enumerated().compactMap { index, revision in
            guard let rawTimestamp = revision["timestamp"] as? NSNumber,
                  rawTimestamp.int64Value > 0 else { return nil }
            return DesktopRevision(timestamp: rawTimestamp.uint64Value,
                                   text: revision["body"] as? String ?? "",
                                   attachmentCount: max(0, attachmentCounts[index] ?? 0))
        }
    }

    static func reactions(from records: [DesktopReactionRecord],
                          conversationNames: [String: String]) -> [DesktopReactionValue] {
        records.compactMap { record in
            guard let emoji = record.emoji, !emoji.isEmpty,
                  let messageId = record.messageId, !messageId.isEmpty else { return nil }
            let author = record.fromId.flatMap { conversationNames[$0] } ?? "Unknown participant"
            let timestamp = record.timestamp.flatMap { $0 > 0 ? UInt64($0) : nil }
            return DesktopReactionValue(emoji: emoji, author: author, timestamp: timestamp)
        }
    }
}
