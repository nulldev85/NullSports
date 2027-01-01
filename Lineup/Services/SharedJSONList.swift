import Foundation

/// A long JSON list, decoded side by side.
///
/// The list is cut between its entries and each piece decoded as a list of its
/// own, by the decoder that would have read it whole. Anything that does not
/// cut cleanly, and any piece that will not decode, sends the whole list to
/// that decoder instead: the entries and the errors are always its own.
enum SharedJSONList {
    static func decode<Entry: Decodable & Sendable>(_ data: Data) async throws -> [Entry] {
        try await decode(data, pieceSize: 512 << 10)
    }

    static func decode<Entry: Decodable & Sendable>(_ data: Data, pieceSize: Int) async throws -> [Entry] {
        if data.count > pieceSize * 2, let pieces = pieces(of: data, size: pieceSize), pieces.count > 1 {
            let read = try await ConcurrentWork.map(pieces) { piece -> [Entry]? in
                var list = Data(capacity: piece.count + 2)
                list.append(0x5B)
                list.append(data[piece])
                list.append(0x5D)
                return try? JSONDecoder().decode([Entry].self, from: list)
            }
            let whole = read.compactMap { $0 }
            if whole.count == read.count { return whole.flatMap { $0 } }
        }
        return try JSONDecoder().decode([Entry].self, from: data)
    }

    /// The entries of a list in runs of about this many bytes, without the
    /// commas between the runs. Nil for anything but one whole list with an
    /// entry either side of every comma.
    static func pieces(of data: Data, size: Int) -> [Range<Int>]? {
        let found: [Range<Int>]? = data.withUnsafeBytes { bytes in
            var index = 0
            func skipSpace() { while index < bytes.count, isSpace(bytes[index]) { index += 1 } }
            skipSpace()
            guard index < bytes.count, bytes[index] == 0x5B else { return nil }
            index += 1
            var pieces: [Range<Int>] = [], start = index, depth = 1, quoted = false, blank = true
            while index < bytes.count {
                let byte = bytes[index]
                if quoted {
                    if byte == 0x5C { index += 1 } else if byte == 0x22 { quoted = false }
                } else {
                    switch byte {
                    case 0x22: quoted = true; blank = false
                    case 0x5B, 0x7B: depth += 1; blank = false
                    case 0x5D, 0x7D:
                        depth -= 1
                        guard depth == 0 else { break }
                        guard byte == 0x5D, !blank else { return nil }
                        pieces.append(start..<index)
                        index += 1
                        skipSpace()
                        return index == bytes.count ? pieces : nil
                    case 0x2C where depth == 1:
                        guard !blank else { return nil }
                        blank = true
                        if index - start >= size {
                            pieces.append(start..<index)
                            start = index + 1
                        }
                    default: if !isSpace(byte) { blank = false }
                    }
                }
                index += 1
            }
            return nil
        }
        return found?.map { (data.startIndex + $0.lowerBound)..<(data.startIndex + $0.upperBound) }
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09
    }
}
