import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

struct XtreamProfile: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var serverURL: String
    var username: String
    /// Nil is the legacy Xtream connection; existing saved profiles still read.
    var connectionKind: String? = nil
    var isPlaylist: Bool { connectionKind == "m3u" }

    init(id: UUID = UUID(), name: String, serverURL: String, username: String) {
        self.id = id
        self.name = name
        self.serverURL = serverURL
        self.username = username
    }
}

struct XtreamCategory: Codable, Identifiable, Hashable, Sendable {
    let categoryID: String
    let categoryName: String
    /// Display-only provider prefixes in a combined guide are not event evidence.
    /// This ephemeral value is never needed in a native provider cache.
    var sourceCategoryName: String? = nil
    var matchingName: String { sourceCategoryName ?? categoryName }

    var id: String { categoryID }

    enum CodingKeys: String, CodingKey {
        case categoryID = "category_id"
        case categoryName = "category_name"
    }
}

// In an extension, so the memberwise initializer stays.
extension XtreamCategory {
    /// Panels write a category's number as a string or as a number; either
    /// reads as its digits. A category with no name is called by its number.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = values.lenientString(.categoryID) else {
            throw DecodingError.keyNotFound(CodingKeys.categoryID, DecodingError.Context(
                codingPath: decoder.codingPath, debugDescription: "A category without a number"))
        }
        categoryID = id
        categoryName = values.lenientString(.categoryName) ?? id
    }
}

struct XtreamStream: Codable, Identifiable, Hashable, Sendable {
    let num: Int?
    let name: String
    let streamType: String?
    let streamID: Int
    let streamIcon: String?
    let epgChannelID: String?
    let categoryID: String?
    /// Additional category IDs reported by Xtream editors when a channel is
    /// placed in multiple custom groups.
    var categoryIDs: [String]? = nil
    /// Original provider `stream_id` when a channel is duplicated across custom
    /// groups so playback and catch-up still address the real upstream stream.
    var sourceStreamID: Int? = nil
    /// The provider records this channel, so what it showed can be played
    /// again -- from the start of what is on now, or from a past programme.
    var tvArchive: Bool = false
    /// How many days back the provider keeps it.
    var archiveDays: Int = 0

    var id: Int { streamID }
    var playbackStreamID: Int { sourceStreamID ?? streamID }

    /// Whether anything this channel showed can be played again.
    var hasCatchUp: Bool { tvArchive }

    enum CodingKeys: String, CodingKey {
        case num, name
        case streamType = "stream_type"
        case streamID = "stream_id"
        case streamIcon = "stream_icon"
        case epgChannelID = "epg_channel_id"
        case categoryID = "category_id"
        case categoryIDs = "category_ids"
        case sourceStreamID = "source_stream_id"
        case tvArchive = "tv_archive"
        case archiveDays = "tv_archive_duration"
    }
}

private struct LenientCategoryID: Decodable {
    let value: String?
    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let string = try? single.decode(String.self) {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            value = trimmed.isEmpty ? nil : trimmed
        } else if let int = try? single.decode(Int.self) {
            value = String(int)
        } else {
            value = nil
        }
    }
}

// In an extension, so the memberwise initializer stays.
extension XtreamStream {
    /// Every field as the synthesized decoder read it, so a list that read
    /// before reads the same now, and the two catch-up fields however a panel
    /// writes them: 1 or "1" or true, 7 or "7". A panel that leaves them out
    /// has no catch-up.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        num = values.lenientInt(.num)
        name = try values.decode(String.self, forKey: .name)
        streamType = try values.decodeIfPresent(String.self, forKey: .streamType)
        if let parsedID = values.lenientInt(.streamID) {
            streamID = parsedID
        } else {
            streamID = try values.decode(Int.self, forKey: .streamID)
        }
        streamIcon = try values.decodeIfPresent(String.self, forKey: .streamIcon)
        epgChannelID = try values.decodeIfPresent(String.self, forKey: .epgChannelID)
        categoryID = values.lenientString(.categoryID)
        if let raw = try? values.decodeIfPresent([LenientCategoryID].self, forKey: .categoryIDs) {
            let ids = raw.compactMap(\.value)
            categoryIDs = ids.isEmpty ? nil : ids
        } else if let rawString = try? values.decodeIfPresent(String.self, forKey: .categoryIDs) {
            let ids = rawString.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            categoryIDs = ids.isEmpty ? nil : ids
        } else {
            categoryIDs = nil
        }
        sourceStreamID = try values.decodeIfPresent(Int.self, forKey: .sourceStreamID)
        if let flag = try? values.decode(Bool.self, forKey: .tvArchive) {
            tvArchive = flag
        } else {
            tvArchive = (values.lenientInt(.tvArchive) ?? 0) > 0
        }
        archiveDays = max(0, values.lenientInt(.archiveDays) ?? 0)
    }
}

struct CurrentProgram: Codable, Hashable, Sendable {
    let channelID: String
    let title: String
    let detail: String
    let start: Date
    let end: Date
    let isNew: Bool?

    init(channelID: String, title: String, detail: String, start: Date, end: Date, isNew: Bool? = nil) {
        let marked = Self.markedTitle(title)
        self.channelID = channelID
        self.title = marked.title
        self.detail = detail
        self.start = start
        self.end = end
        self.isNew = marked.isNew ? true : isNew
    }

    /// A listing this app saved, whose title was read when it arrived.
    init(savedChannelID channelID: String, title: String, detail: String, start: Date, end: Date, isNew: Bool?) {
        self.channelID = channelID
        self.title = title
        self.detail = detail
        self.start = start
        self.end = end
        self.isNew = isNew
    }

    private enum CodingKeys: String, CodingKey { case channelID, title, detail, start, end, isNew }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(channelID: try values.decode(String.self, forKey: .channelID),
                  title: try values.decode(String.self, forKey: .title),
                  detail: try values.decode(String.self, forKey: .detail),
                  start: try values.decode(Date.self, forKey: .start),
                  end: try values.decode(Date.self, forKey: .end),
                  isNew: try values.decodeIfPresent(Bool.self, forKey: .isNew))
    }

    /// A title as some guides write it, with a tag in raised letters on the
    /// end -- "The View ᴺᵉʷ" -- and the title without it. A tag that reads
    /// New marks the programme new; any other raised word (ᴸᶦᵛᵉ, ᴴᴰ) only
    /// comes off.
    static func markedTitle(_ raw: String) -> (title: String, isNew: Bool) {
        // Nothing raised to take off, and no space to trim: most titles.
        if let first = raw.utf8.first, let last = raw.utf8.last,
           0x21...0x7E ~= first, 0x21...0x7E ~= last { return (raw, false) }
        var title = Substring(raw)
        var isNew = false
        // By scalars, from the end: most titles have no tag, and their last
        // letter says so.
        while true {
            let scalars = title.unicodeScalars
            var end = scalars.endIndex
            while end > scalars.startIndex, [" ", "\u{00A0}"].contains(scalars[scalars.index(before: end)]) {
                end = scalars.index(before: end)
            }
            var start = end, letters = 0
            while start > scalars.startIndex, isRaisedLetter(scalars[scalars.index(before: start)]) {
                start = scalars.index(before: start)
                letters += 1
            }
            guard letters >= 2, title[..<start].contains(where: { $0 != " " }) else { break }
            if letters == 3, zip(scalars[start..<end], newLetters).allSatisfy({ $1.contains($0) }) { isNew = true }
            title = title[..<start]
        }
        let cleaned = String(title).trimmedOf(.whitespaces)
        return (cleaned.isEmpty ? raw : cleaned, isNew)
    }

    /// Every raised way to write N, E and W.
    private static let newLetters: [[Unicode.Scalar]] = [["\u{1D3A}", "\u{207F}", "\u{2099}"],
                                                         ["\u{1D31}", "\u{1D49}", "\u{2091}"], ["\u{1D42}", "\u{02B7}"]]

    /// A letter written small and raised: the modifier letters, the
    /// superscript and subscript letters, and the small capitals.
    private static func isRaisedLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1D00...0x1D6A, 0x1D9B...0x1DBF, 0x02B0...0x02B8, 0x02E0...0x02E4,
             0x2071, 0x207F, 0x2090...0x209C, 0xA7F8...0xA7F9:
            return true
        default:
            return false
        }
    }

    var isLive: Bool {
        let now = Date()
        return start <= now && now < end
    }
}

extension String {
    /// `trimmingCharacters(in:)`, which has nothing to do for most text.
    func trimmedOf(_ set: CharacterSet) -> String {
        // No set trimmed here holds a letter, a digit or ASCII punctuation.
        if let first = utf8.first, let last = utf8.last, 0x21...0x7E ~= first, 0x21...0x7E ~= last { return self }
        // A space is in every one.
        func trims(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || !(0x21...0x7E ~= scalar.value) && set.contains(scalar) }
        var kept = unicodeScalars[...]
        while let first = kept.first, trims(first) { kept.removeFirst() }
        while let last = kept.last, trims(last) { kept.removeLast() }
        return kept.startIndex == startIndex && kept.endIndex == endIndex ? self : String(kept)
    }

    /// `caseInsensitiveCompare(_:) == .orderedSame`. Letters outside ASCII are
    /// Foundation's to compare.
    fileprivate func isSameIgnoringCase(_ other: String) -> Bool {
        if self == other { return true }
        var left = utf8.makeIterator(), right = other.utf8.makeIterator()
        while true {
            switch (left.next(), right.next()) {
            case (nil, nil): return true
            case (let a?, let b?):
                if a == b { continue }
                if a >= 0x80 || b >= 0x80 { return caseInsensitiveCompare(other) == .orderedSame }
                let lowerA = a >= 65 && a <= 90 ? a | 0x20 : a, lowerB = b >= 65 && b <= 90 ? b | 0x20 : b
                guard lowerA == lowerB else {
                    // Different, unless a mark after one changes the letter.
                    return (left.next() ?? 0) < 0x80 && (right.next() ?? 0) < 0x80
                        ? false : caseInsensitiveCompare(other) == .orderedSame
                }
            case (let rest?, nil), (nil, let rest?):
                return rest < 0x80 ? false : caseInsensitiveCompare(other) == .orderedSame
            }
        }
    }
}

extension Array where Element == CurrentProgram {
    /// Whether the listings are already in order, apart, and no two in a row
    /// the same show: most channels' are, and need no sorting or copying.
    private var isTidyEPG: Bool {
        for index in indices {
            guard self[index].end > self[index].start else { return false }
            guard index > startIndex else { continue }
            guard self[index - 1].end <= self[index].start else { return false }
            if self[index - 1].end == self[index].start,
               self[index - 1].title.trimmedOf(.whitespacesAndNewlines)
                   .isSameIgnoringCase(self[index].title.trimmedOf(.whitespacesAndNewlines)) { return false }
        }
        return true
    }

    /// Produces a stable, non-overlapping XMLTV timeline. Providers sometimes
    /// repeat the same listing or publish a corrected listing over an older one.
    func normalizedEPG() -> [CurrentProgram] {
        if isTidyEPG { return self }
        let sorted = self.sorted {
            $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start
        }
        var result: [CurrentProgram] = []
        // The tail's trimmed title, carried rather than recomputed. This ran
        // once per programme over every programme a provider publishes, and it
        // was trimming the same previous title again on each pass.
        var previousTitleKey = ""

        for program in sorted where program.end > program.start {
            let titleKey = program.title.trimmedOf(.whitespacesAndNewlines)
            guard let previous = result.last else {
                result.append(program)
                previousTitleKey = titleKey
                continue
            }

            // Not localized. These are two titles out of the same feed, so a
            // locale-aware collation decides nothing here that a plain
            // case-insensitive comparison does not, and it costs a great deal
            // more over a guide's worth of programmes.
            let sameTitle = previousTitleKey.isSameIgnoringCase(titleKey)

            if sameTitle && program.start <= previous.end {
                result[result.count - 1] = CurrentProgram(
                    channelID: previous.channelID,
                    title: previous.title.isEmpty ? program.title : previous.title,
                    detail: previous.detail.isEmpty ? program.detail : previous.detail,
                    start: Swift.min(previous.start, program.start),
                    end: Swift.max(previous.end, program.end),
                    isNew: previous.isNew == true || program.isNew == true
                )
                if previous.title.isEmpty { previousTitleKey = titleKey }
                continue
            }

            if program.start < previous.end {
                if program.start > previous.start {
                    result[result.count - 1] = CurrentProgram(
                        channelID: previous.channelID,
                        title: previous.title,
                        detail: previous.detail,
                        start: previous.start,
                        end: program.start,
                        isNew: previous.isNew
                    )
                } else {
                    result.removeLast()
                }
            }
            result.append(program)
            previousTitleKey = titleKey
        }
        return result
    }
}

struct SportsGame: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let league: SportsLeague
    let start: Date
    let awayTeam: String
    let homeTeam: String
    let awayAbbreviation: String
    let homeAbbreviation: String
    let awayLogo: String
    let homeLogo: String
    let awayScore: String
    let homeScore: String
    let awayColor: String?
    let homeColor: String?
    let awayRecord: String?
    let homeRecord: String?
    let venue: String?
    let location: String?
    let status: String
    let state: String
    let broadcast: String
    /// Event-level title for cards that contain multiple contests, such as UFC.
    let eventName: String?
    /// A college football team's place in the Top 25, where it has one, or a
    /// tennis player's seed in the draw.
    var awayRank: Int? = nil
    var homeRank: Int? = nil
    /// A tennis match's games, set by set. Every other sport has one number
    /// a side and leaves this empty.
    var tennis: TennisScore? = nil
    var competition: SportsCompetition? = nil
    var awayTeamID: String? = nil
    var homeTeamID: String? = nil
    var soccer: SoccerScore? = nil
    var race: RacingSession? = nil

    // How long a game can run before an unchanged status is stale rather than late.
    static let longestPlausibleGame: TimeInterval = 6 * 60 * 60
    static let nflRedZoneWindow: TimeInterval = 7 * 60 * 60

    // The schedule feed's own status can lag the first pitch by minutes, and
    // while it does the game is neither live nor upcoming to anything that asks:
    // no red dot, nothing in On Air, and -- worse -- the retry that rematches
    // live games never runs for it, so it can sit unmatched until something
    // reloads the whole library by hand.
    //
    // The clock settles what the feed has not. Once the start time has passed
    // the game is live, until either the feed says it finished or enough time
    // has gone by that a status still reading "pre" is broken rather than slow.
    var isLive: Bool {
        if state == "in" { return true }
        guard state == "pre" else { return false }
        // A tennis match's time is when its court opens, not when it starts:
        // the third match on a court is listed at the first one's time and
        // goes on hours later. Only the feed can say it has begun.
        guard !league.requiresConfirmedLiveState else { return false }
        let now = Date()
        let duration = isNFLRedZone ? Self.nflRedZoneWindow
            : (league == .ufc ? 9 * 60 * 60 : Self.longestPlausibleGame)
        return start <= now && now < start.addingTimeInterval(duration)
    }

    var isUpcoming: Bool {
        guard state == "pre" else { return false }
        // Still to come until the feed says otherwise, for as long as a day
        // of play could keep it waiting -- see `isLive`.
        if league.requiresConfirmedLiveState { return Date() < start.addingTimeInterval(Self.longestPlausibleGame * 2) }
        return start > Date()
    }

    /// Between the two sides: a team plays at another's ground, a tennis
    /// player plays against someone.
    var sidesWord: String { league.isTennis || league == .soccer ? "vs" : "at" }
    var sidesSymbol: String { league.isTennis || league == .soccer ? "vs" : "@" }
    /// "Bruins at Rangers", "Jannik Sinner vs Carlos Alcaraz", or an
    /// event's own name.
    var matchupLine: String {
        if isEvent {
            let name = eventName ?? league.shortName
            return race.map { "\(name) · \($0.title)" } ?? name
        }
        return "\(awayTeam) \(sidesWord) \(homeTeam)"
    }

    /// Where a tennis tournament's card is played: "Shanghai", from
    /// "Shanghai, China PR".
    var tennisCity: String? {
        guard league.isTennis, isEvent else { return nil }
        return location?.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespaces)
    }

    /// The tournament a tennis card belongs to: an event card's own name, or
    /// the first part of a match's "Tournament · Round".
    var tennisTournament: String? {
        guard league.isTennis else { return nil }
        if isEvent { return eventName }
        return venue?.components(separatedBy: " \u{00B7} ").first
    }

    /// A card for an event rather than a single contest. UFC puts a night of
    /// bouts behind one broadcast, so naming one of them is both arbitrary and
    /// wrong: nobody tunes in for the fight the feed happens to list first.
    var isEvent: Bool { !(eventName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// RedZone is one all-afternoon NFL event rather than one of the games it
    /// moves between. Keeping that identity on the model lets channel matching
    /// handle it explicitly without weakening matchup checks for team games.
    var isNFLRedZone: Bool {
        id.hasPrefix("nfl-redzone-") || eventName?.caseInsensitiveCompare("NFL RedZone") == .orderedSame
    }

    /// Where it is being held, in one short line or not at all.
    ///
    /// The venue is the line worth having. A home side's name already implies
    /// its city -- nobody needs telling the Mariners are in Seattle -- but it
    /// does not name the ballpark, so that is the part that adds something.
    /// The city stands in only when the schedule knows no venue, which still
    /// beats a card that says nothing about where the game is.
    ///
    /// An event gets both, because its name implies neither.
    /// When it starts, in as few words as carry the meaning.
    ///
    /// A list that is not grouped by day cannot show a bare time: "1:05 PM" is
    /// the same string tonight and tomorrow night, and My Teams holds both.
    /// Today is left unqualified, because a time with nothing beside it is
    /// today and saying so would be noise on most rows.
    var startLabel: String { Self.startLabel(for: start) }

    static func startLabel(for start: Date, calendar: Calendar = .current) -> String {
        let time = start.formatted(.dateTime.hour().minute())
        if calendar.isDateInToday(start) { return time }
        if calendar.isDateInTomorrow(start) { return "Tomorrow \(time)" }
        return start.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    var placeLine: String? {
        let venue = Self.cleaned(self.venue)
        let city = Self.cleaned(self.location)
        // A tennis match's "venue" is its tournament and round, which says
        // nothing about the court, so it keeps both too.
        let parts = isEvent || league.isTennis ? [venue, city].compactMap { $0 }
            : [venue ?? city].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    /// The venue and the city and state together, "Rogers Arena · Vancouver,
    /// BC", for a card wide enough for both: the television's matchup rows.
    /// Either alone when the schedule has only one.
    var fullPlaceLine: String? {
        let parts = [Self.cleaned(venue), Self.cleaned(location)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    private static func cleaned(_ value: String?) -> String? {
        let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }
}

/// A tennis match's score as a scoreboard prints it: the games of each set,
/// and the tiebreak of any set that went to one.
struct TennisScore: Codable, Hashable, Sendable {
    struct SetGames: Codable, Hashable, Sendable {
        let away: Int
        let home: Int
        /// Tiebreak points, when the set went to one.
        var awayTiebreak: Int? = nil
        var homeTiebreak: Int? = nil
        /// Who took it, once it is over. Empty while it is being played.
        var awayWon: Bool? = nil

        var isFinished: Bool { awayWon != nil }
    }

    let sets: [SetGames]
    /// Three sets, or five.
    let bestOf: Int

    var awaySets: Int { sets.filter { $0.awayWon == true }.count }
    var homeSets: Int { sets.filter { $0.awayWon == false }.count }
    /// The set being played, if one is.
    var current: SetGames? { sets.last.flatMap { $0.isFinished ? nil : $0 } }

    /// One set to decide it: level, a set each short of winning.
    var isDecidingSet: Bool {
        let toWin = bestOf / 2 + 1
        return current != nil && awaySets == toWin - 1 && homeSets == toWin - 1
    }

    /// "6-4 3-6 7-6(5)", from the first side's side of the net.
    var line: String {
        sets.map { set in
            var text = "\(set.away)-\(set.home)"
            // The loser's tiebreak points are the ones a score shows.
            if let away = set.awayTiebreak, let home = set.homeTiebreak {
                text += "(\(min(away, home)))"
            }
            return text
        }.joined(separator: " ")
    }
}

/// The server's own clock, from the same answer as the account's details.
/// Catch-up addresses are written in the server's local time, so this is
/// what turns a programme's start into the address that plays it.
struct XtreamServerInfo: Codable, Sendable {
    let timezone: String?
    let timestampNow: Int?
    let timeNow: String?

    enum CodingKeys: String, CodingKey {
        case timezone
        case timestampNow = "timestamp_now"
        case timeNow = "time_now"
    }

    init(timezone: String?, timestampNow: Int?, timeNow: String?) {
        self.timezone = timezone
        self.timestampNow = timestampNow
        self.timeNow = timeNow
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        timezone = values.lenientString(.timezone)
        timestampNow = values.lenientInt(.timestampNow)
        timeNow = values.lenientString(.timeNow)
    }

    /// The server's time zone: by name when it gives one Foundation knows,
    /// otherwise worked out from its clock against the true time, to the
    /// nearest quarter hour.
    var timeZone: TimeZone? {
        if let timezone, let zone = TimeZone(identifier: timezone) { return zone }
        guard let timeNow, let timestampNow, let wall = CatchUpPolicy.wallClock.date(from: timeNow) else { return nil }
        let offset = wall.timeIntervalSince1970 - TimeInterval(timestampNow)
        let quarters = (offset / 900).rounded()
        guard abs(quarters) <= 14 * 4 else { return nil }
        return TimeZone(secondsFromGMT: Int(quarters) * 900)
    }
}

struct XtreamEnvelope: Codable {
    struct UserInfo: Codable {
        let auth: Int?
        let status: String?
        let expDate: String?
        let maxConnections: String?

        enum CodingKeys: String, CodingKey {
            case auth, status
            case expDate = "exp_date"
            case maxConnections = "max_connections"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            if let number = try? values.decode(Int.self, forKey: .auth) {
                auth = number
            } else if let text = try? values.decode(String.self, forKey: .auth) {
                auth = Int(text)
            } else {
                auth = nil
            }
            status = try? values.decode(String.self, forKey: .status)
            expDate = try? values.decode(String.self, forKey: .expDate)
            maxConnections = try? values.decode(String.self, forKey: .maxConnections)
        }
    }

    let userInfo: UserInfo?
    let serverInfo: XtreamServerInfo?

    enum CodingKeys: String, CodingKey {
        case userInfo = "user_info"
        case serverInfo = "server_info"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        userInfo = try values.decodeIfPresent(UserInfo.self, forKey: .userInfo)
        // Never a reason to refuse the account: a server that writes it
        // oddly just has no clock to offer.
        serverInfo = try? values.decodeIfPresent(XtreamServerInfo.self, forKey: .serverInfo)
    }
}

enum SportsLeague: String, Codable, CaseIterable, Identifiable, Sendable {
    case nfl, nba, nhl, mlb, ncaaf, ncaab, ufc, atp, wta, soccer, f1, nascar, cricket

    var id: String { rawValue }
    var shortName: String {
        switch self {
        case .soccer: "Soccer"
        case .cricket: "Cricket"
        default: rawValue.uppercased()
        }
    }
    /// The men's tour and the women's: one sport, two tabs, each under its
    /// own tour's mark the way every other league is under its own.
    var isTennis: Bool { self == .atp || self == .wta }
    var isRacing: Bool { self == .f1 || self == .nascar }
    /// College football and basketball: matched to channels by the college
    /// policy, which reads the networks and guide listings rather than a
    /// professional league's team names.
    var isCollege: Bool { self == .ncaaf || self == .ncaab }
    var requiresConfirmedLiveState: Bool { isTennis || isRacing || self == .soccer || self == .cricket }
    var fullName: String {
        switch self {
        case .nfl: "Football"
        case .ncaaf: "College Football"
        case .ncaab: "College Basketball"
        case .nba: "Basketball"
        case .nhl: "Hockey"
        case .mlb: "Baseball"
        case .ufc: "Mixed Martial Arts"
        case .atp: "Men's Tennis"
        case .wta: "Women's Tennis"
        case .soccer: "Soccer"
        case .f1: "Formula 1"
        case .nascar: "NASCAR Cup Series"
        case .cricket: "Cricket"
        }
    }
    /// The theme owns the set. These were five literals mixed against one
    /// background, which is why a second theme could not have its own.
    #if canImport(SwiftUI)
    var color: Color { LineupStyle.leagueColor(self) }
    #endif

    /// Kept for callers holding a plain string. Anything asking more than one
    /// league about the same text should prepare it once instead.
    func matches(_ text: String) -> Bool { matches(SportsMatchText(text)) }

    /// One word is looked up; only a phrase is searched for.
    ///
    /// A day of a channel's listings is thousands of characters, and asking
    /// "does this contain 'bears'" scanned all of them. Thirty team names, six
    /// leagues, five thousand channels: thirty-five seconds of a launch spent
    /// scanning the same text for words already sitting in a set beside it.
    ///
    /// Single words are now a set lookup, which is stricter than the scan it
    /// replaces: "bears" no longer matches inside "bearsville". For a team
    /// name that is the answer anyone wanted -- a listing says Bears, it does
    /// not say Bearsville -- and phrases like "blue jays" still search the
    /// text, because a set of words cannot hold them.
    func matches(_ text: SportsMatchText) -> Bool {
        switch self {
        case .ncaaf:
            // Include shared broadcasters as candidates; game matching still
            // requires team evidence before offering playback.
            return text.words.contains(rawValue)
                || !text.words.isDisjoint(with: Self.ncaafBroadcasters)
                || text.has(Self.ncaafWords, Self.ncaafPhrases)
        case .ncaab:
            return text.words.contains(rawValue)
                || !text.words.isDisjoint(with: Self.ncaafBroadcasters)
                || text.has(Self.ncaabWords, Self.ncaabPhrases)
        case .ufc:
            return text.has(Self.ufcWords, Self.ufcPhrases)
        case .atp, .wta:
            // Tennis channels carry both tours, so a channel for one is a
            // channel to look at for the other.
            return text.has(Self.tennisWords, Self.tennisPhrases)
        case .soccer:
            return text.has(Self.soccerWords, Self.soccerPhrases)
        case .f1:
            return text.has(Self.f1Words, Self.f1Phrases)
        case .nascar:
            return text.has(Self.nascarWords, Self.nascarPhrases)
        case .cricket:
            return text.has(Self.cricketWords, Self.cricketPhrases)
        default:
            return text.words.contains(rawValue)
                || text.has(Self.teamWords[self] ?? [], Self.teamPhrases[self] ?? [])
        }
    }

    /// Every league's terms in one scanner, in `allCases` order. The answers
    /// are `matches`'s, for all thirteen leagues in one reading of the text.
    private static let scanner = SportsTermScanner(allCases.map { league in
        switch league {
        case .ncaaf: .init(words: ncaafBroadcasters.union([league.rawValue]), looseWords: ncaafWords, phrases: ncaafPhrases)
        case .ncaab: .init(words: ncaafBroadcasters.union([league.rawValue]), looseWords: ncaabWords, phrases: ncaabPhrases)
        case .ufc: .init(looseWords: ufcWords, phrases: ufcPhrases)
        case .atp, .wta: .init(looseWords: tennisWords, phrases: tennisPhrases)
        case .soccer: .init(looseWords: soccerWords, phrases: soccerPhrases)
        case .f1: .init(looseWords: f1Words, phrases: f1Phrases)
        case .nascar: .init(looseWords: nascarWords, phrases: nascarPhrases)
        case .cricket: .init(looseWords: cricketWords, phrases: cricketPhrases)
        case .nfl, .nba, .nhl, .mlb:
            .init(words: [league.rawValue], looseWords: teamWords[league] ?? [], phrases: teamPhrases[league] ?? [])
        }
    })

    /// The leagues these pieces of text point at, read as one text.
    static func named(in pieces: some Collection<String>, scannable: Bool = true) -> Set<SportsLeague> {
        guard let found = scanner.groups(in: pieces, scannable: scannable) else {
            let text = SportsMatchText(alreadyLowercased: pieces.joined(separator: " ").lowercased(), scannable: scannable)
            return Set(allCases.filter { $0.matches(text) })
        }
        return Set(allCases.enumerated().lazy.filter { found & (1 << UInt32($0.offset)) != 0 }.map(\.element))
    }

    /// A term can be looked up only if it survives tokenizing as one piece.
    /// "pay-per-view" has no space in it but splits into three words, so it
    /// has to keep searching the text; "76ers" does not.
    private static func isOneWord(_ term: String) -> Bool {
        !term.isEmpty && term.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains)
    }

    private static func words(_ terms: [String]) -> Set<String> {
        Set(terms.filter(isOneWord))
    }

    private static func phrases(_ terms: [String]) -> [SportsPhrase] {
        terms.filter { !isOneWord($0) }.map(SportsPhrase.init)
    }

    private static let ncaafWords = words(ncaafTerms)
    private static let ncaafPhrases = phrases(ncaafTerms)
    private static let ncaabWords = words(ncaabTerms)
    private static let ncaabPhrases = phrases(ncaabTerms)
    private static let ufcWords = words(ufcTerms)
    private static let ufcPhrases = phrases(ufcTerms)
    private static let tennisWords = words(tennisTerms)
    private static let tennisPhrases = phrases(tennisTerms)
    private static let soccerCatalogTerms = Array(Set(soccerTerms + SportsTeamDirectory.bundled.teams
        .filter { $0.league == .soccer }.flatMap { [$0.name.lowercased(), ProfessionalChannelMatcher.normalize($0.name)] }))
    private static let soccerWords = words(soccerCatalogTerms)
    private static let soccerPhrases = phrases(soccerCatalogTerms)
    private static let f1Words = words(f1Terms)
    private static let f1Phrases = phrases(f1Terms)
    private static let nascarWords = words(nascarTerms)
    private static let nascarPhrases = phrases(nascarTerms)
    private static let cricketWords = words(cricketTerms)
    private static let cricketPhrases = phrases(cricketTerms)
    private static let teamWords: [SportsLeague: Set<String>] = teamTerms.mapValues { words($0) }
    private static let teamPhrases: [SportsLeague: [SportsPhrase]] = teamTerms.mapValues { phrases($0) }

    private static let ncaafTerms = ["college football", "ncaa football", "cfb", "sec network", "acc network", "big ten", "big 12", "pac-12"]
    private static let ncaabTerms = ["college basketball", "ncaa basketball", "men's college basketball", "mens college basketball", "cbb", "march madness", "sec network", "acc network", "big ten", "big 12", "big east", "pac-12"]
    private static let ncaafBroadcasters: Set<String> = ["espn", "espn2", "espnu", "abc", "fox", "fs1", "fs2", "cbs", "cbssn", "nbc", "btn", "cw"]
    /// The tours, the four majors and the team events. "US Open" is golf too,
    /// which is harmless: this only decides where to look, and a match is
    /// still not found on a channel until its players are.
    private static let tennisTerms = ["tennis", "atp", "wta", "wimbledon", "us open", "roland garros", "roland-garros", "french open", "australian open", "davis cup", "billie jean king cup", "laver cup", "united cup", "masters 1000", "tennis channel"]
    private static let ufcTerms = ["ufc", "ultimate fighting", "fight night", "mma", "pay per view", "pay-per-view", "ppv", "prelims", "early prelims", "contender series", "road to ufc", "fight pass"]
    // Shared broadcasters are candidates only. Playback still requires the
    // exact matchup/session in the current listing or a dedicated event feed.
    private static let soccerTerms = ["soccer", "premier league", "epl", "la liga", "laliga", "bundesliga", "serie a", "ligue 1", "mls", "nwsl", "champions league", "europa league", "world cup", "copa america", "gold cup", "nations league", "afcon", "asian cup", "football", "futbol", "futebol", "bein", "tnt sports", "sky sports", "dazn", "espn", "usa network", "usa net", "peacock", "paramount", "univision", "telemundo", "universo", "apple tv"]
    private static let f1Terms = ["f1", "formula 1", "formula one", "grand prix", "sky sports", "espn", "tsn", "rds", "f1 tv", "apple tv"]
    private static let nascarTerms = ["nascar", "cup series", "motor racing", "fs1", "fs2", "fox sports", "nbc", "usa network", "usa net", "tnt sports", "tru tv", "trutv", "prime video"]
    private static let cricketTerms = ["cricket", "willow", "willow tv", "sky cricket", "sky sports cricket", "sky sport nz", "sky sports nz", "sky new zealand", "sky nz", "fox cricket", "fox sports australia", "fox sports au", "fox sports 501", "star sports", "sony ten", "ten sports", "supersport cricket", "astro cricket", "ptv sports", "a sports", "tnt sport", "tnt sports", "ipl", "bbl", "big bash", "psl", "cpl", "sa20", "the hundred", "ashes", "icc", "t20", "t20i", "odi", "test match"]

    // Stored, not computed. As a computed property every one of these arrays
    // was built again on every call, and the call happens once per league per
    // channel.
    private static let teamTerms: [SportsLeague: [String]] = [
        // NCAAF is left out on purpose: ambiguous shared mascots such as
        // Tigers and Bulldogs.
        .nfl: ["redzone", "red zone", "49ers", "bears", "bengals", "bills", "broncos", "browns", "buccaneers", "cardinals", "chargers", "chiefs", "colts", "commanders", "cowboys", "dolphins", "eagles", "falcons", "giants", "jaguars", "jets", "lions", "packers", "panthers", "patriots", "raiders", "rams", "ravens", "saints", "seahawks", "steelers", "texans", "titans", "vikings"],
        .nba: ["76ers", "bucks", "bulls", "cavaliers", "celtics", "clippers", "grizzlies", "hawks", "heat", "hornets", "jazz", "kings", "knicks", "lakers", "magic", "mavericks", "nets", "nuggets", "pacers", "pelicans", "pistons", "raptors", "rockets", "spurs", "suns", "thunder", "timberwolves", "trail blazers", "warriors", "wizards"],
        .nhl: ["avalanche", "blackhawks", "blue jackets", "blues", "bruins", "canadiens", "canucks", "capitals", "devils", "ducks", "flames", "flyers", "golden knights", "hurricanes", "islanders", "jets", "kings", "kraken", "lightning", "maple leafs", "mammoth", "oilers", "panthers", "penguins", "predators", "rangers", "red wings", "sabres", "senators", "sharks", "stars"],
        .mlb: ["angels", "astros", "athletics", "blue jays", "braves", "brewers", "cardinals", "cubs", "diamondbacks", "dodgers", "giants", "guardians", "mariners", "marlins", "mets", "nationals", "orioles", "padres", "phillies", "pirates", "rangers", "rays", "red sox", "reds", "rockies", "royals", "tigers", "twins", "white sox", "yankees"]
    ]
}

/// A channel's searchable text, prepared once.
///
/// League matching asks the same text the same six questions, and each
/// question used to lowercase the whole string again and split it into words
/// again. That text is not short: it carries the channel's entire day of
/// listings, and the caller had already lowercased it. Six redundant lowercase
/// passes and seven tokenizations per channel, across twenty-six thousand
/// channels, is where a launch spent most of a minute.
struct SportsMatchText {
    let value: String
    let words: Set<String>

    /// Whether scanning the whole string for a term is affordable here.
    ///
    /// A channel's name is a few dozen characters and a day of its listings is
    /// several thousand. Scanning the short one is free, and it is also where
    /// terms turn up glued to their neighbours -- a channel called "PPV01" is
    /// a pay-per-view channel, and no amount of tokenizing will say so. The
    /// long one is where the same scan cost thirty-five seconds of a launch,
    /// and where a term glued inside a word is noise rather than a match.
    let scannable: Bool

    /// Hoisted: `inverted` builds a new character set every time it is read,
    /// and this was read once per league per channel.
    private static let wordSeparators = CharacterSet.alphanumerics.inverted

    /// For text the caller has already lowercased, which is the hot path.
    init(alreadyLowercased value: String, scannable: Bool = true) {
        self.value = value
        self.words = Set(value.components(separatedBy: Self.wordSeparators))
        self.scannable = scannable
    }

    init(_ text: String) { self.init(alreadyLowercased: text.lowercased()) }

    /// Whether any of these terms is here: the words by lookup, the phrases by
    /// search, and -- only where searching is cheap -- the words by search too.
    func has(_ words: Set<String>, _ phrases: [SportsPhrase]) -> Bool {
        if !self.words.isDisjoint(with: words) { return true }
        // A phrase cannot be here unless every word of it is here, and that is
        // two hash lookups against a scan of several thousand characters. For
        // the phrases that are absent -- which is nearly all of them, nearly
        // always -- the scan never happens. The scan still decides the ones
        // that pass, so adjacency and punctuation are judged exactly as before.
        if phrases.contains(where: { phrase in
            phrase.words.allSatisfy(self.words.contains) && value.contains(phrase.text)
        }) { return true }
        // Acronyms are searched for even in the long text. A provider writes
        // "UFC299" and "PPV01", and tokenizing cannot find a term glued to its
        // neighbour -- which is how five hundred channels fell out of the
        // index. There are four of these against thirty team names, so the
        // scan they cost is not the one that mattered.
        if words.contains(where: { $0.count <= 3 && value.contains($0) }) { return true }
        guard scannable else { return false }
        return words.contains { value.contains($0) }
    }
}
