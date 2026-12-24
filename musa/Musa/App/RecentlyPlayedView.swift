import SwiftUI

/// The albums and playlists played lately, then every track played on this
/// phone, grouped by day. Older plays are in Stats.
struct RecentlyPlayedView: View {
    @Environment(PlayHistory.self) private var history
    @Environment(RecentContexts.self) private var recents
    @Environment(MusaPlayer.self) private var player
    @State private var confirmsClear = false

    private let context = PlayContext(kind: .queue, id: nil, name: "Recently played")

    var body: some View {
        let days = groupedByDay
        MusaList(rows: .page) {
            if !recents.items.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(recents.items) { item in
                                NavigationLink(value: item.route) {
                                    CoverCard(
                                        imageURL: item.cover?.url(width: 320),
                                        title: item.name,
                                        subtitle: item.kind == .album ? "Album" : "Playlist",
                                        width: 120
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } header: {
                    Text("Albums and playlists")
                }
            }

            if history.isLoaded, history.items.isEmpty {
                ContentUnavailableView(
                    "Nothing played yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Tracks you play show here, newest first.")
                )
                .listRowBackground(Color.clear)
            }

            ForEach(days, id: \.plays.last?.id) { day in
                Section(dayTitle(day.day)) {
                    ForEach(day.plays) { play in
                        TrackRow(track: play.track, context: context) {
                            playFrom(play)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Recently played")
        .toolbar {
            if !history.items.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Clear history", role: .destructive) { confirmsClear = true }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                }
            }
        }
        .confirmationDialog("Clear the history?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) { history.clear() }
        } message: {
            Text("This empties the list on this phone. Your plays stay in Stats.")
        }
    }

    private struct Day {
        let day: Date
        let plays: [PlayedTrack]
    }

    private var groupedByDay: [Day] {
        let calendar = Calendar.current
        var days: [Day] = []
        for play in history.items {
            let day = calendar.startOfDay(for: play.playedAt)
            if let last = days.last, last.day == day {
                days[days.count - 1] = Day(day: day, plays: last.plays + [play])
            } else {
                days.append(Day(day: day, plays: [play]))
            }
        }
        return days
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: day, to: calendar.startOfDay(for: Date())).day, days < 7 {
            return day.formatted(.dateTime.weekday(.wide))
        }
        return day.formatted(date: .abbreviated, time: .omitted)
    }

    /// Plays the history from this track back in time.
    private func playFrom(_ play: PlayedTrack) {
        guard let index = history.items.firstIndex(where: { $0.id == play.id }) else { return }
        let tracks = history.items[index...].prefix(200).map(\.track)
        player.play(Array(tracks), context: context, startAt: 0)
    }
}
