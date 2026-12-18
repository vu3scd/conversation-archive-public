import Foundation

@main
enum ProtoRegressionTests {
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

    static func expectFormatError(_ name: String, _ body: () throws -> Void) {
        check(name) {
            do {
                try body()
                throw TestFailure.expectedFormatError
            } catch ArchiveError.format {
                // Expected.
            }
        }
    }

    static func encodeVarint(_ value: UInt64) -> [UInt8] {
        var value = value
        var bytes: [UInt8] = []
        while value >= 0x80 {
            bytes.append(UInt8(value & 0x7f) | 0x80)
            value >>= 7
        }
        bytes.append(UInt8(value))
        return bytes
    }

    static func temporaryFile(_ bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("conversation-archive-test-\(UUID().uuidString)")
        try Data(bytes).write(to: url)
        return url
    }

    static func main() {
        check("decode varint and length-delimited fields") {
            let message = try Proto(Data([0x08, 0x96, 0x01, 0x12, 0x03, 0x61, 0x62, 0x63]))
            guard message.numbers[1] == 150, message.string(2) == "abc" else {
                throw TestFailure.assertion
            }
        }

        check("retain repeated length-delimited fields and return the last value") {
            let message = try Proto(Data([0x0a, 0x01, 0x41, 0x0a, 0x01, 0x42]))
            guard message.blobs[1]?.count == 2, message.string(1) == "B" else {
                throw TestFailure.assertion
            }
        }

        check("decode repeated nested ChatItem revision records") {
            let item = try Proto(Data([0x32, 0x02, 0x18, 0x07,
                                       0x32, 0x02, 0x18, 0x08]))
            let revisions = try item.children(6)
            guard revisions.count == 2,
                  revisions[0].numbers[3] == 7,
                  revisions[1].numbers[3] == 8 else {
                throw TestFailure.assertion
            }
        }

        check("decode repeated nested StandardMessage reaction records") {
            let standard = try Proto(Data([0x32, 0x07, 0x0a, 0x01, 0x2b, 0x10, 0x02, 0x18, 0x09]))
            let reactions = try standard.children(6)
            guard reactions.count == 1,
                  reactions[0].string(1) == "+",
                  reactions[0].numbers[2] == 2,
                  reactions[0].numbers[3] == 9 else {
                throw TestFailure.assertion
            }
        }

        check("decode voice-message attachment flag") {
            let standard = try Proto(Data([0x1a, 0x02, 0x10, 0x01]))
            let attachments = try standard.children(3)
            guard attachments.count == 1, attachments[0].numbers[2] == 1 else {
                throw TestFailure.assertion
            }
        }

        check("skip unknown varint fields without losing known fields") {
            let message = try Proto(Data([0x08, 0x2a, 0xf0, 0x01, 0x07]))
            guard message.numbers[1] == 42, message.numbers[30] == 7 else {
                throw TestFailure.assertion
            }
        }

        check("skip valid fixed-width fields") {
            let message = try Proto(Data([0x09, 1, 2, 3, 4, 5, 6, 7, 8,
                                          0x15, 9, 10, 11, 12,
                                          0x18, 0x01]))
            guard message.numbers[3] == 1 else { throw TestFailure.assertion }
        }

        expectFormatError("reject field number zero") {
            _ = try Proto(Data([0x00]))
        }

        expectFormatError("reject field number above protobuf maximum") {
            let tag = UInt64(536_870_912) << 3
            _ = try Proto(Data(encodeVarint(tag)))
        }

        expectFormatError("reject truncated varint") {
            _ = try Proto(Data([0x08, 0x80]))
        }

        expectFormatError("reject overflowing 64-bit varint") {
            _ = try Proto(Data([0x08, 0xff, 0xff, 0xff, 0xff, 0xff,
                                0xff, 0xff, 0xff, 0xff, 0x02]))
        }

        expectFormatError("reject length-delimited field extending past input") {
            _ = try Proto(Data([0x0a, 0x05, 0x01]))
        }

        expectFormatError("reject truncated fixed64 field") {
            _ = try Proto(Data([0x09, 0x01, 0x02]))
        }

        expectFormatError("reject truncated fixed32 field") {
            _ = try Proto(Data([0x0d, 0x01]))
        }

        expectFormatError("reject unsupported protobuf wire type") {
            _ = try Proto(Data([0x0b]))
        }

        check("allow bounded file exactly at limit") {
            let url = try temporaryFile([1, 2, 3, 4])
            defer { try? FileManager.default.removeItem(at: url) }
            let data = try readBoundedFile(url, maximumBytes: 4)
            guard data == Data([1, 2, 3, 4]) else { throw TestFailure.assertion }
        }

        check("reject file larger than limit") {
            let url = try temporaryFile([1, 2, 3, 4, 5])
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                _ = try readBoundedFile(url, maximumBytes: 4)
                throw TestFailure.assertion
            } catch ArchiveError.large {
                // Expected.
            }
        }

        check("reject negative file-size limit") {
            let url = try temporaryFile([1])
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                _ = try readBoundedFile(url, maximumBytes: -1)
                throw TestFailure.assertion
            } catch ArchiveError.format {
                // Expected.
            }
        }

        print("\nProto regression tests: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(EXIT_FAILURE) }
    }
}

enum TestFailure: Error {
    case assertion
    case expectedFormatError
}
