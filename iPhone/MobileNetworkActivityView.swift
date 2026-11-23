import SwiftUI

/// Settings › Diagnostics › Network Activity: a live monitor of every request
/// this phone sends, as it happens, and the count by server since Lineup
/// opened.
struct MobileNetworkActivityView: View {
    @Environment(SportsLibrary.self) private var library
    @Environment(MediaLibrary.self) private var media
    @State private var confirmingReset = false

    private var yourServers: [String: NetworkActivityLabel] {
        NetworkActivityLabel.yourServers(
            providers: library.profiles.map { ($0.name, $0.serverURL, $0.isPlaylist) },
            mediaServers: media.profiles.map { ($0.name, $0.serverURL, $0.software?.name ?? "media") })
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let report = NetworkActivityReport(NetworkActivity.shared.snapshot(), yours: yourServers)
            Form {
                Section {
                    summary(report)
                    MobileNetworkActivityGraph(perSecond: report.snapshot.perSecond)
                        .frame(height: 64)
                        .padding(.vertical, 4)
                    Label {
                        Text(report.headline).font(.inter(14)).foregroundStyle(LineupStyle.text)
                    } icon: {
                        Image(systemName: report.isBusy ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                            .foregroundStyle(report.isBusy ? LineupIconTile.red : LineupIconTile.green)
                    }
                    .padding(.vertical, 4)
                } header: {
                    MobileNetworkActivityLiveHeader(now: report.lastSecond, peak: report.peakPerSecond)
                } footer: {
                    Text("Counting since \(NetworkActivityReport.ago(report.snapshot.since, now: context.date)) · \(NetworkActivityReport.size(report.snapshot.bytes)) received")
                        .lineupSettingsFooter()
                }
                .lineupSettingsRows()

                Section {
                    if report.snapshot.events.isEmpty {
                        Text("Waiting for the next request…")
                            .font(.inter(14)).foregroundStyle(LineupPanelStyle.listValue)
                    }
                    ForEach(report.snapshot.events.prefix(25)) { event in
                        eventRow(event, label: report.label(for: event))
                    }
                } header: { Text("As It Happens").lineupSettingsHeader() }
                .lineupSettingsRows()
                .animation(.easeOut(duration: 0.25), value: report.snapshot.events.first?.id)

                if !report.yours.isEmpty {
                    Section {
                        ForEach(report.yours) { row(for: $0, now: context.date) }
                    } header: { Text("Your Providers and Servers").lineupSettingsHeader() }
                    .lineupSettingsRows()
                }
                if !report.others.isEmpty {
                    Section {
                        ForEach(report.others) { row(for: $0, now: context.date) }
                    } header: { Text("Services Lineup Uses").lineupSettingsHeader() }
                    .lineupSettingsRows()
                }
                Section {
                    Button("Start Counting Again", role: .destructive) { confirmingReset = true }
                        .font(.inter(15, .semibold))
                } footer: {
                    Text(NetworkActivityReport.footnote).lineupSettingsFooter()
                }
                .lineupSettingsRows()
            }
        }
        .lineupSettingsList()
        .navigationTitle("Network Activity")
        .navigationBarTitleDisplayMode(.inline)
        .lineupChoices("Start counting again?", symbol: "arrow.counterclockwise", isPresented: $confirmingReset,
                       message: "The counts go back to zero. Nothing else changes.") {
            [MobileMenuItem("Start Again", isDestructive: true) { NetworkActivity.shared.reset() }]
        }
    }

    private func summary(_ report: NetworkActivityReport) -> some View {
        HStack(spacing: 0) {
            stat(report.snapshot.lastMinute, "Last minute")
            stat(report.snapshot.lastHour, "Last hour")
            stat(report.snapshot.total, "Total")
            stat(report.snapshot.failed, "Failed")
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func stat(_ value: Int, _ title: String) -> some View {
        VStack(spacing: 3) {
            Text(NetworkActivityReport.count(value))
                .font(.inter(22, .bold)).monospacedDigit()
                .foregroundStyle(LineupStyle.text)
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.2), value: value)
            Text(title).font(.inter(11, .medium)).foregroundStyle(LineupPanelStyle.listValue)
        }
        .frame(maxWidth: .infinity)
    }

    private func eventRow(_ event: NetworkActivity.Event, label: NetworkActivityLabel) -> some View {
        HStack(spacing: 10) {
            Circle().fill(event.failed ? LineupIconTile.red : LineupIconTile.green).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(label.name).font(.inter(14, .semibold)).foregroundStyle(LineupStyle.text).lineLimit(1)
                Text(event.what).font(.inter(12)).foregroundStyle(LineupPanelStyle.listValue).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(NetworkActivityReport.time(event.time))
                    .font(.inter(12, .medium)).monospacedDigit().foregroundStyle(LineupPanelStyle.listValue)
                Text(event.failed ? NetworkActivityReport.outcome(event) : NetworkActivityReport.size(Int64(event.bytes)))
                    .font(.inter(12, .semibold)).monospacedDigit()
                    .foregroundStyle(event.failed ? LineupIconTile.red : LineupStyle.text)
            }
        }
        .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
        .accessibilityElement(children: .combine)
    }

    private func row(for row: NetworkActivityReport.Row, now: Date) -> some View {
        let server = row.server
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.label.name).font(.inter(16, .semibold)).foregroundStyle(LineupStyle.text).lineLimit(1)
                if row.wasBusy {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13))
                        .foregroundStyle(LineupIconTile.red)
                        .accessibilityLabel("Busier than expected")
                }
                Spacer(minLength: 8)
                Text("\(NetworkActivityReport.count(server.lastHour)) this hour")
                    .font(.inter(14, .semibold)).monospacedDigit().foregroundStyle(LineupStyle.text)
            }
            Text(row.label.name == server.host ? row.label.purpose : "\(row.label.purpose) · \(server.host)")
                .font(.inter(12)).foregroundStyle(LineupPanelStyle.listValue).lineLimit(1)
            Text("\(NetworkActivityReport.count(server.total)) total · busiest minute \(server.busiestMinute) · \(server.failed) failed · \(NetworkActivityReport.size(server.bytes)) · \(NetworkActivityReport.ago(server.last, now: now))")
                .font(.inter(12)).monospacedDigit().foregroundStyle(LineupPanelStyle.listValue)
                .lineLimit(2)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// "LIVE" with a pulsing dot, and how many requests went in the last second.
private struct MobileNetworkActivityLiveHeader: View {
    let now: Int
    let peak: Int
    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(LineupIconTile.red).frame(width: 7, height: 7)
                .opacity(pulsing ? 0.25 : 1)
                .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulsing)
                .onAppear { pulsing = true }
            Text("Live").lineupSettingsHeader()
            Spacer()
            Text("\(now)/s now · peak \(peak)/s").lineupSettingsHeader().monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

/// Requests in each of the last sixty seconds, newest on the right.
private struct MobileNetworkActivityGraph: View {
    let perSecond: [Int]

    var body: some View {
        let peak = max(perSecond.max() ?? 0, 4)
        GeometryReader { geometry in
            let gap: CGFloat = 2
            let width = max(1, (geometry.size.width - gap * CGFloat(perSecond.count - 1)) / CGFloat(max(perSecond.count, 1)))
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(perSecond.indices, id: \.self) { index in
                    let value = perSecond[index]
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(value == 0 ? Color.white.opacity(0.08) : LineupStyle.highlight)
                        .frame(width: width, height: value == 0 ? 2 : max(3, geometry.size.height * CGFloat(value) / CGFloat(peak)))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .animation(.easeOut(duration: 0.3), value: perSecond)
        }
        .accessibilityLabel("Requests per second over the last minute")
    }
}
