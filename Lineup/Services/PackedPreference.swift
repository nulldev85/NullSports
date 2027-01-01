import Foundation

/// Long lists kept in an app's settings, made small enough to stay there.
///
/// Apple TV warns an app whose settings pass 512 KB and closes one whose
/// settings pass 1 MB -- at launch, every launch, since the settings are still
/// that size the next time. A viewer's whole watch history gets there: about
/// 3,000 episodes here, or the same list again from a tracking service. The
/// list packs to around a quarter of its size, so that is what is written.
///
/// Only on Apple TV and only once a list is long. What was written plainly
/// before is read as it always was, and either device reads both.
enum PackedPreference {
    /// Not the start of any JSON, so a plain list is never taken for a packed one.
    private static let mark = Data([0x00, 0x4C, 0x50, 0x31])
    static let threshold = 96 * 1024

    #if os(tvOS)
    static let packsByDefault = true
    #else
    static let packsByDefault = false
    #endif

    static func pack(_ data: Data, packs: Bool = packsByDefault) -> Data {
        #if canImport(Compression)
        guard packs, data.count >= threshold,
              let small = try? (data as NSData).compressed(using: .zlib) as Data,
              small.count + mark.count < data.count else { return data }
        return mark + small
        #else
        return data
        #endif
    }

    static func unpack(_ data: Data) -> Data {
        guard data.starts(with: mark) else { return data }
        #if canImport(Compression)
        return (try? (data.dropFirst(mark.count) as NSData).decompressed(using: .zlib) as Data) ?? data
        #else
        return data
        #endif
    }
}

extension UserDefaults {
    /// What `PackedPreference.pack` wrote, or a list written plainly.
    func unpackedData(forKey key: String) -> Data? { data(forKey: key).map(PackedPreference.unpack) }
}
