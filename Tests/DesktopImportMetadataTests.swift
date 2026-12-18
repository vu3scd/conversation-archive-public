import Foundation

@main
enum DesktopImportMetadataTests {
    static var passed = 0
    static var failed = 0

    static func check(_ name: String, _ body: () throws -> Void) {
        do {
            try body()
            passed += 1
            print("PASS: \(name)")
        } catch {
            failed += 1
            fputs("FAIL: \(name): \(error)\n", stderr)
        }
    }

    static func main() {
        check("preserve edit-history order, text and attachment counts") {
            let history: [[String: Any]] = [
                ["timestamp": 100, "body": "Original"],
                ["timestamp": 200, "body": "Edited"],
                ["timestamp": 300, "body": "Final"]
            ]
            let result = DesktopImportMetadata.revisions(from: history, attachmentCounts: [0: 1, 2: 2])
            guard result == [
                DesktopRevision(timestamp: 100, text: "Original", attachmentCount: 1),
                DesktopRevision(timestamp: 200, text: "Edited", attachmentCount: 0),
                DesktopRevision(timestamp: 300, text: "Final", attachmentCount: 2)
            ] else { throw TestFailure.assertion }
        }

        check("skip edit-history entries without a valid positive timestamp") {
            let history: [[String: Any]] = [
                ["body": "Missing timestamp"],
                ["timestamp": 0, "body": "Zero timestamp"],
                ["timestamp": -1, "body": "Negative timestamp"],
                ["timestamp": 400, "body": "Valid"]
            ]
            let result = DesktopImportMetadata.revisions(from: history, attachmentCounts: [:])
            guard result == [DesktopRevision(timestamp: 400, text: "Valid", attachmentCount: 0)] else {
                throw TestFailure.assertion
            }
        }

        check("map reaction sender to Signal conversation name") {
            let records = [
                DesktopReactionRecord(emoji: "👍", fromId: "contact-1", messageId: "message-1", timestamp: 500)
            ]
            let result = DesktopImportMetadata.reactions(from: records, conversationNames: ["contact-1": "Alex"])
            guard result == [DesktopReactionValue(emoji: "👍", author: "Alex", timestamp: 500)] else {
                throw TestFailure.assertion
            }
        }

        check("retain reaction when sender cannot be resolved without exposing an identifier") {
            let records = [
                DesktopReactionRecord(emoji: "❤️", fromId: "unknown-id", messageId: "message-2", timestamp: nil)
            ]
            let result = DesktopImportMetadata.reactions(from: records, conversationNames: [:])
            guard result == [DesktopReactionValue(emoji: "❤️", author: "Unknown participant", timestamp: nil)] else {
                throw TestFailure.assertion
            }
        }

        check("skip empty reactions and rows without a message reference") {
            let records = [
                DesktopReactionRecord(emoji: "", fromId: "contact-1", messageId: "message-1", timestamp: 1),
                DesktopReactionRecord(emoji: "🔥", fromId: "contact-1", messageId: nil, timestamp: 2),
                DesktopReactionRecord(emoji: "🎉", fromId: "contact-1", messageId: "", timestamp: 3)
            ]
            let result = DesktopImportMetadata.reactions(from: records, conversationNames: ["contact-1": "Alex"])
            guard result.isEmpty else { throw TestFailure.assertion }
        }

        print("\nDesktop metadata tests: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(EXIT_FAILURE) }
    }
}

enum TestFailure: Error {
    case assertion
}
