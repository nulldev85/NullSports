import Foundation

/// What channels' names and listings say, read once and shared by every game
/// asking about them. A channel's HD, FHD and 4K copies share one guide, and
/// a slate of a hundred games asks about the same few listings each time.
///
/// Good only for the guide it was first used with: make one for each pass.
final class EventChannelReadings: Sendable {
    /// A listing by where it stands in its channel's guide.
    private struct Place: Hashable, Sendable {
        let guide: String
        let index: Int
    }

    private struct Category: Hashable, Sendable {
        let league: SportsLeague
        let name: String
    }

    /// What a game asks of a channel's name and category. Only the teams
    /// named have to be held against the game itself.
    struct Source: Sendable {
        let isAllowed: Bool
        let namesMatchup: Bool
        fileprivate let teams: [EventChannelEvidence.Team]

        func names(anyBut participants: Set<String>) -> Bool {
            teams.contains { $0.aliases.isDisjoint(with: participants) }
        }
    }

    /// The same of a listing, whose description counts only under a title
    /// that says no more than the sport.
    struct Program: Sendable {
        let isAllowed: Bool
        let isGeneric: Bool
        fileprivate let teams: [EventChannelEvidence.Team]

        func names(anyBut participants: Set<String>) -> Bool {
            teams.contains { $0.aliases.isDisjoint(with: participants) }
        }
    }

    private struct Name: Sendable {
        let reading: ProfessionalChannelMatcher.PreparedChannel
        let hasYear: Bool
    }

    private struct SourceKey: Hashable, Sendable {
        let category: Category
        let channel: String
        let date: Date
    }

    private struct ProgramKey: Hashable, Sendable {
        let place: Place
        let league: SportsLeague
        let date: Date
    }

    private let categories = SharedAnswers<Category, Bool>()
    private let sources = SharedAnswers<SourceKey, Source>()
    private let programs = SharedAnswers<ProgramKey, Program>()
    private let names = SharedAnswers<String, Name>()
    private let listings = SharedAnswers<Place, ProfessionalChannelMatcher.PreparedListing>()
    private let channels: SharedAnswers<Int, ProfessionalChannelMatcher.PreparedChannel>
    private let collegeNames: SharedAnswers<Int, CollegeChannelMatcher.Candidate>
    private let collegeListings = SharedAnswers<Place, CollegeChannelMatcher.Listing>()
    private let collegeTitles = SharedAnswers<Place, CollegeChannelMatcher.Listing>()
    private let start: Date

    /// `channels` are those already read whole. Listings over by `start` are
    /// left out of the ones read here.
    init(channels: [Int: ProfessionalChannelMatcher.PreparedChannel] = [:],
         collegeNames: SharedAnswers<Int, CollegeChannelMatcher.Candidate> = .init(),
         from start: Date = .distantPast) {
        self.channels = SharedAnswers(channels)
        self.collegeNames = collegeNames
        self.start = start
    }

    /// Whether a category may hold a league's channels at all. It is the same
    /// for every game in the league: only a channel's name is read by date.
    func allows(category: String, league: SportsLeague) -> Bool {
        categories.answer(for: Category(league: league, name: category)) {
            EventChannelEvidence.allowsSource(league: league.rawValue, channel: "", category: category,
                                              date: .distantPast, participants: [], teams: [])
        }
    }

    func source(_ stream: XtreamStream, category: String, league: SportsLeague, date: Date,
                teams: [EventChannelEvidence.Team]) -> Source {
        let name = name(stream)
        return sources.answer(for: SourceKey(category: Category(league: league, name: category), channel: stream.name,
                                             date: name.hasYear ? date : .distantPast)) {
            let isAllowed = EventChannelEvidence.allowsSource(league: league.rawValue, channel: stream.name,
                category: category, date: date, participants: [], teams: [])
            return Source(isAllowed: isAllowed, namesMatchup: EventChannelEvidence.namesMatchup(stream.name),
                          teams: isAllowed ? EventChannelEvidence.teamsNamed(in: name.reading.padded, teams: teams) : [])
        }
    }

    func program(_ stream: XtreamStream, guide: [CurrentProgram], at index: Int, league: SportsLeague, date: Date,
                 teams: [EventChannelEvidence.Team]) -> Program {
        programs.answer(for: ProgramKey(place: Place(guide: stream.epgChannelID ?? "", index: index),
                                        league: league, date: date)) {
            let program = guide[index]
            let isAllowed = EventChannelEvidence.allowsProgram(title: program.title, detail: program.detail,
                                                              league: league.rawValue, date: date)
            let isGeneric = EventChannelEvidence.isGenericTitle(program.title, league: league.rawValue)
            let detail = ProfessionalChannelMatcher.pad(ProfessionalChannelMatcher.normalize(program.detail))
            return Program(isAllowed: isAllowed, isGeneric: isGeneric, teams: isAllowed && isGeneric
                ? EventChannelEvidence.teamsNamed(in: detail, teams: teams) : [])
        }
    }

    /// A channel's name as the matchers compare it.
    func paddedName(_ stream: XtreamStream) -> String { name(stream).reading.padded }

    private func name(_ stream: XtreamStream) -> Name {
        names.answer(for: stream.name) {
            let reading = ProfessionalChannelMatcher.prepare(channel: stream.name, listings: [])
            return Name(reading: reading, hasYear: !EventChannelEvidence.years(in: reading.padded).isEmpty)
        }
    }

    /// A channel and its whole guide.
    func channel(_ stream: XtreamStream, guide: [CurrentProgram]) -> ProfessionalChannelMatcher.PreparedChannel {
        channels.answer(for: stream.id) {
            ProfessionalChannelMatcher.prepare(channel: stream.name, listings: ProfessionalChannelMatcher.prepare(
                guide.filter { $0.end > start }.map {
                    .init(title: $0.title, detail: $0.detail, start: $0.start, end: $0.end)
                }))
        }
    }

    /// A channel as if the listings at `places` were its whole guide, or only
    /// their titles.
    func channel(_ stream: XtreamStream, guide: [CurrentProgram], at places: [Int],
                 titlesOnly: Bool = false) -> ProfessionalChannelMatcher.PreparedChannel {
        let name = name(stream).reading
        return .init(padded: name.padded, eligible: name.eligible, listings: places.map { index in
            let listing = listings.answer(for: Place(guide: stream.epgChannelID ?? "", index: index)) {
                let program = guide[index]
                return ProfessionalChannelMatcher.prepare([.init(title: program.title, detail: program.detail,
                                                                 start: program.start, end: program.end)])[0]
            }
            guard titlesOnly else { return listing }
            return .init(title: listing.title, detail: "", text: ProfessionalChannelMatcher.pad(listing.title),
                         start: listing.start, end: listing.end)
        })
    }

    /// The same, as the college matcher reads it.
    func collegeChannel(_ stream: XtreamStream, guide: [CurrentProgram], at places: [Int],
                        titlesOnly: Bool = false) -> CollegeChannelMatcher.Candidate {
        let name = collegeNames.answer(for: stream.id) { .init(id: stream.id, name: stream.name, listings: []) }
        return .init(name, listings: places.map { index in
            let program = guide[index]
            return (titlesOnly ? collegeTitles : collegeListings)
                .answer(for: Place(guide: stream.epgChannelID ?? "", index: index)) {
                    .init(title: program.title, detail: titlesOnly ? "" : program.detail,
                          start: program.start, end: program.end)
                }
        })
    }
}
