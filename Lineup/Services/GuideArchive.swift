import Foundation

/// The provider's guide and channel list as they are kept on disk: every value
/// one after the other, as lengths and bytes.
///
/// They were JSON. A provider's guide is hundreds of thousands of listings and
/// its channel list tens of thousands of channels, and JSON spells out every
/// field's name for each of them and has to be searched for where each ends.
/// Here everything says how long it is, so reading it back is copying.
enum GuideArchive {
    private static let magic = "LineupGuide1"

    static func encode(_ guide: [String: [CurrentProgram]]) -> Data {
        var output = ArchiveWriter(magic, capacity: guide.count * 4096)
        output.put(count: guide.count)
        for (channel, listings) in guide {
            output.put(channel)
            output.put(count: listings.count)
            for listing in listings {
                let sameChannel = listing.channelID == channel
                let isNew: UInt8 = listing.isNew.map { $0 ? 2 : 1 } ?? 0
                output.put(flags: isNew | (sameChannel ? 0 : 4))
                if !sameChannel { output.put(listing.channelID) }
                output.put(listing.title)
                output.put(listing.detail)
                output.put(listing.start.timeIntervalSinceReferenceDate.bitPattern)
                output.put(listing.end.timeIntervalSinceReferenceDate.bitPattern)
            }
        }
        return output.finish(magic)
    }

    /// Nil for anything that is not a whole guide this wrote.
    static func decode(_ data: Data) -> [String: [CurrentProgram]]? {
        ArchiveReader.read(data, magic: magic) { input in
            func date() -> Date? {
                input.number().map { Date(timeIntervalSinceReferenceDate: Double(bitPattern: $0)) }
            }
            guard let channels = input.count(ofAtLeast: 8) else { return nil }
            var guide = [String: [CurrentProgram]](minimumCapacity: channels)
            for _ in 0..<channels {
                guard let channel = input.text(), let number = input.count(ofAtLeast: 25) else { return nil }
                var listings: [CurrentProgram] = []
                listings.reserveCapacity(number)
                for _ in 0..<number {
                    guard let flags = input.flags(), flags < 8, flags & 3 != 3,
                          let owner = flags & 4 == 0 ? channel : input.text(),
                          let title = input.text(), let detail = input.text(),
                          let start = date(), let stop = date() else { return nil }
                    listings.append(CurrentProgram(savedChannelID: owner, title: title, detail: detail, start: start,
                                                   end: stop, isNew: flags & 3 == 0 ? nil : flags & 3 == 2))
                }
                guide[channel] = listings
            }
            return guide.count == channels ? guide : nil
        }
    }
}

/// The channel list, its categories, and which channels each league's sports
/// index holds. The index is kept as places in the list: written out whole, a
/// channel went to disk once for the list and again for every league it might
/// show, and all of them were read back before anything was on screen.
enum ChannelArchive {
    private static let magic = "LineupChannels1"

    static func encode(_ cache: ChannelCache) -> Data {
        var output = ArchiveWriter(magic, capacity: cache.streams.count * 256)
        output.put(count: cache.categories.count)
        for category in cache.categories {
            output.put(category.categoryID)
            output.put(category.categoryName)
        }
        output.put(count: cache.streams.count)
        for stream in cache.streams {
            output.put(flags: (stream.num == nil ? 0 : 1) | (stream.streamType == nil ? 0 : 2)
                | (stream.streamIcon == nil ? 0 : 4) | (stream.epgChannelID == nil ? 0 : 8)
                | (stream.categoryID == nil ? 0 : 16) | (stream.categoryIDs == nil ? 0 : 32)
                | (stream.sourceStreamID == nil ? 0 : 64) | (stream.tvArchive ? 128 : 0))
            output.put(stream.streamID)
            output.put(stream.archiveDays)
            output.put(stream.name)
            if let num = stream.num { output.put(num) }
            if let type = stream.streamType { output.put(type) }
            if let icon = stream.streamIcon { output.put(icon) }
            if let guideID = stream.epgChannelID { output.put(guideID) }
            if let category = stream.categoryID { output.put(category) }
            if let categories = stream.categoryIDs {
                output.put(count: categories.count)
                for category in categories { output.put(category) }
            }
            if let source = stream.sourceStreamID { output.put(source) }
        }
        let places = cache.sportsIndex.flatMap { Self.places($0, in: cache.streams) }
        output.put(flags: places == nil ? 0 : 1)
        if let places {
            func put(_ list: [Int]) {
                output.put(count: list.count)
                for place in list { output.put(count: place) }
            }
            put(places.professional)
            output.put(count: places.leagues.count)
            for (league, list) in places.leagues {
                output.put(league)
                put(list)
            }
        }
        return output.finish(magic)
    }

    /// Nil where the index holds a channel the list does not, or says something
    /// else about one: it was made from another list, and is built again.
    private static func places(_ index: SportsIndex, in streams: [XtreamStream])
        -> (professional: [Int], leagues: [(String, [Int])])? {
        let place = Dictionary(streams.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        func places(_ channels: [XtreamStream]) -> [Int]? {
            let found = channels.compactMap { channel in place[channel.id].flatMap { streams[$0] == channel ? $0 : nil } }
            return found.count == channels.count ? found : nil
        }
        guard let professional = places(index.professional) else { return nil }
        var leagues: [(String, [Int])] = []
        for (league, channels) in index.leagues {
            guard let list = places(channels) else { return nil }
            leagues.append((league.rawValue, list))
        }
        return (professional, leagues)
    }

    /// Nil for anything that is not a whole channel list this wrote.
    static func decode(_ data: Data) -> ChannelCache? {
        ArchiveReader.read(data, magic: magic) { input in
            guard let categoryCount = input.count(ofAtLeast: 8) else { return nil }
            var categories: [XtreamCategory] = []
            categories.reserveCapacity(categoryCount)
            for _ in 0..<categoryCount {
                guard let id = input.text(), let name = input.text() else { return nil }
                categories.append(XtreamCategory(categoryID: id, categoryName: name))
            }
            guard let streamCount = input.count(ofAtLeast: 21) else { return nil }
            var streams: [XtreamStream] = []
            streams.reserveCapacity(streamCount)
            for _ in 0..<streamCount {
                guard let flags = input.flags(), let id = input.integer(), let days = input.integer(),
                      let name = input.text() else { return nil }
                // A field that is there has to read.
                func has(_ flag: UInt8) -> Bool { flags & flag != 0 }
                let num = has(1) ? input.integer() : nil
                let type = has(2) ? input.text() : nil
                let icon = has(4) ? input.text() : nil
                let guideID = has(8) ? input.text() : nil
                let category = has(16) ? input.text() : nil
                let groups = has(32) ? input.texts() : nil
                let source = has(64) ? input.integer() : nil
                guard !input.failed else { return nil }
                streams.append(XtreamStream(num: num, name: name, streamType: type, streamID: id, streamIcon: icon,
                    epgChannelID: guideID, categoryID: category, categoryIDs: groups, sourceStreamID: source,
                    tvArchive: has(128), archiveDays: days))
            }
            guard let hasIndex = input.flags(), hasIndex < 2 else { return nil }
            guard hasIndex == 1 else { return ChannelCache(categories: categories, streams: streams, sportsIndex: nil) }
            func channels() -> [XtreamStream]? {
                guard let number = input.count(ofAtLeast: 4) else { return nil }
                var list: [XtreamStream] = []
                list.reserveCapacity(number)
                for _ in 0..<number {
                    guard let place = input.count(), place < streams.count else { return nil }
                    list.append(streams[place])
                }
                return list
            }
            guard let professional = channels(), let leagueCount = input.count(ofAtLeast: 8) else { return nil }
            var leagues: [SportsLeague: [XtreamStream]] = [:]
            for _ in 0..<leagueCount {
                guard let name = input.text(), let list = channels() else { return nil }
                // One a later version follows and this one does not.
                if let league = SportsLeague(rawValue: name) { leagues[league] = list }
            }
            return ChannelCache(categories: categories, streams: streams,
                                sportsIndex: SportsIndex(professional: professional, leagues: leagues))
        }
    }
}

private struct ArchiveWriter {
    private var output: [UInt8]

    init(_ magic: String, capacity: Int) {
        output = Array(magic.utf8)
        output.reserveCapacity(capacity)
    }

    mutating func put(flags: UInt8) { output.append(flags) }
    mutating func put(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { output.append(contentsOf: $0) } }
    mutating func put(_ value: Int) { put(UInt64(bitPattern: Int64(value))) }
    mutating func put(count: Int) {
        withUnsafeBytes(of: UInt32(clamping: count).littleEndian) { output.append(contentsOf: $0) }
    }
    mutating func put(_ text: String) {
        put(count: text.utf8.count)
        output.append(contentsOf: text.utf8)
    }

    func finish(_ magic: String) -> Data { Data(output + Array(magic.utf8)) }
}

/// Reads what `ArchiveWriter` wrote, never past its end: anything that does
/// not fit is nil, and stays nil from there on.
private final class ArchiveReader {
    private let bytes: UnsafeRawBufferPointer
    private let end: Int
    private var position: Int
    private(set) var failed = false

    private init(_ bytes: UnsafeRawBufferPointer, from start: Int, to end: Int) {
        self.bytes = bytes
        self.end = end
        position = start
    }

    /// The archive has to start and end with its name, and be read to its end.
    static func read<Value>(_ data: Data, magic: String, _ body: (ArchiveReader) -> Value?) -> Value? {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Value? in
            let name = Array(magic.utf8)
            guard bytes.count >= name.count * 2, bytes.prefix(name.count).elementsEqual(name),
                  bytes.suffix(name.count).elementsEqual(name) else { return nil }
            let reader = ArchiveReader(bytes, from: name.count, to: bytes.count - name.count)
            guard let value = body(reader), !reader.failed, reader.position == reader.end else { return nil }
            return value
        }
    }

    private func take(_ length: Int) -> Int? {
        guard !failed, length <= end - position else { failed = true; return nil }
        defer { position += length }
        return position
    }

    func flags() -> UInt8? { take(1).map { bytes[$0] } }
    func number() -> UInt64? {
        take(8).map { UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt64.self)) }
    }
    func integer() -> Int? { number().map { Int(Int64(bitPattern: $0)) } }
    func count() -> Int? {
        take(4).map { Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self))) }
    }

    /// How many of something follow, each of at least this many bytes. A
    /// damaged count must not reserve memory the file could not fill.
    func count(ofAtLeast size: Int) -> Int? {
        guard let number = count(), number <= (end - position) / size else { failed = true; return nil }
        return number
    }

    func text() -> String? {
        guard let length = count(), let start = take(length) else { return nil }
        return String(decoding: UnsafeRawBufferPointer(rebasing: bytes[start..<(start + length)]), as: UTF8.self)
    }

    func texts() -> [String]? {
        guard let number = count(ofAtLeast: 4) else { return nil }
        var list: [String] = []
        for _ in 0..<number {
            guard let value = text() else { return nil }
            list.append(value)
        }
        return list
    }
}
