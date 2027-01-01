import Foundation

/// The guide as it is kept on disk: each channel's listings, one after the
/// other, as lengths and bytes.
///
/// It was JSON. A provider's guide is hundreds of thousands of listings, and
/// JSON spells out every field's name for each of them and has to be searched
/// for where each ends. Here everything says how long it is, so reading it back
/// is copying.
enum GuideArchive {
    private static let magic = Array("LineupGuide1".utf8)

    static func encode(_ guide: [String: [CurrentProgram]]) -> Data {
        var output = magic
        output.reserveCapacity(guide.count * 4096)
        func put(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { output.append(contentsOf: $0) } }
        func put(_ value: Int) { withUnsafeBytes(of: UInt32(clamping: value).littleEndian) { output.append(contentsOf: $0) } }
        func put(_ text: String) {
            put(text.utf8.count)
            output.append(contentsOf: text.utf8)
        }
        put(guide.count)
        for (channel, listings) in guide {
            put(channel)
            put(listings.count)
            for listing in listings {
                let sameChannel = listing.channelID == channel
                let isNew: UInt8 = listing.isNew.map { $0 ? 2 : 1 } ?? 0
                output.append(isNew | (sameChannel ? 0 : 4))
                if !sameChannel { put(listing.channelID) }
                put(listing.title)
                put(listing.detail)
                put(listing.start.timeIntervalSinceReferenceDate.bitPattern)
                put(listing.end.timeIntervalSinceReferenceDate.bitPattern)
            }
        }
        output.append(contentsOf: magic)
        return Data(output)
    }

    /// Nil for anything that is not a whole guide this wrote.
    static func decode(_ data: Data) -> [String: [CurrentProgram]]? {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [String: [CurrentProgram]]? in
            guard bytes.count >= magic.count * 2, bytes.prefix(magic.count).elementsEqual(magic),
                  bytes.suffix(magic.count).elementsEqual(magic) else { return nil }
            let end = bytes.count - magic.count
            var position = magic.count
            func count() -> Int? {
                guard position + 4 <= end else { return nil }
                defer { position += 4 }
                return Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: position, as: UInt32.self)))
            }
            func text() -> String? {
                guard let length = count(), length <= end - position else { return nil }
                defer { position += length }
                return String(decoding: UnsafeRawBufferPointer(rebasing: bytes[position..<(position + length)]), as: UTF8.self)
            }
            func date() -> Date? {
                guard position + 8 <= end else { return nil }
                defer { position += 8 }
                let bits = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: position, as: UInt64.self))
                return Date(timeIntervalSinceReferenceDate: Double(bitPattern: bits))
            }
            // A damaged count must not reserve memory the file could not fill.
            guard let channels = count(), channels <= end / 8 else { return nil }
            var guide = [String: [CurrentProgram]](minimumCapacity: channels)
            for _ in 0..<channels {
                guard let channel = text(), let number = count(), number <= (end - position) / 25 else { return nil }
                var listings: [CurrentProgram] = []
                listings.reserveCapacity(number)
                for _ in 0..<number {
                    guard position < end else { return nil }
                    let flags = bytes[position]
                    position += 1
                    guard flags < 8, flags & 3 != 3, let owner = flags & 4 == 0 ? channel : text(),
                          let title = text(), let detail = text(), let start = date(), let stop = date() else { return nil }
                    listings.append(CurrentProgram(savedChannelID: owner, title: title, detail: detail, start: start,
                                                   end: stop, isNew: flags & 3 == 0 ? nil : flags & 3 == 2))
                }
                guide[channel] = listings
            }
            return position == end && guide.count == channels ? guide : nil
        }
    }
}
