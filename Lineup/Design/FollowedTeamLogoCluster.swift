import SwiftUI

/// The logos of the teams a viewer follows, overlapping in a row at the end
/// of a Settings row, on the phone and the television alike.
struct FollowedTeamLogoCluster: View {
    let teams: [FollowedTeam]
    var maxVisible: Int = 8
    var badgeSize: CGFloat = 24
    var overlap: CGFloat = 5
    var countSize: CGFloat = 11

    var body: some View {
        let visible = Array(teams.prefix(maxVisible))
        let overflow = max(0, teams.count - visible.count)
        HStack(spacing: badgeSize / 6) {
            HStack(spacing: -overlap) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, team in
                    teamLogo(team)
                        .frame(width: badgeSize, height: badgeSize)
                        .zIndex(Double(visible.count - index))
                }
            }
            if overflow > 0 {
                Text("+\(overflow)")
                    .font(.interDigits(countSize, .bold))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .padding(.horizontal, countSize * 0.55)
                    .padding(.vertical, countSize * 0.18)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func teamLogo(_ team: FollowedTeam) -> some View {
        if let league = SportsLeague(rawValue: team.league.lowercased()),
           league.isRacing || team.abbreviation == "TOUR" {
            SportsMark(league: league, size: badgeSize)
        } else {
            TeamBadge(url: team.logo, fallback: team.abbreviation, size: badgeSize, tight: true, rimOnTelevision: true)
        }
    }
}
