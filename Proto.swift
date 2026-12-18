import Foundation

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

