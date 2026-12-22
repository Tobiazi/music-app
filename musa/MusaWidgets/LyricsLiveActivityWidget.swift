import ActivityKit
import SwiftUI
import WidgetKit

@main
struct MusaWidgets: WidgetBundle {
    var body: some Widget {
        LyricsLiveActivityWidget()
    }
}

private extension ActivityViewContext<LyricsActivityAttributes> {
    /// The state, without anything that moves on its own once Musa has
    /// stopped updating the card, as after it was closed.
    var shown: LyricsActivityAttributes.ContentState {
        guard isStale else { return state }
        var state = state
        state.isPlaying = false
        state.lineStart = nil
        state.lineEnd = nil
        state.songStart = nil
        state.songEnd = nil
        return state
    }
}

/// The line being sung, on the lock screen and in the Dynamic Island.
struct LyricsLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsActivityAttributes.self) { context in
            LockScreenLyrics(state: context.shown)
                .activityBackgroundTint(Color.black.opacity(0.45))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Cover(base64: context.shown.cover, size: 44)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Image(systemName: context.shown.isPlaying ? "waveform" : "pause.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .symbolEffect(.variableColor.iterative, isActive: context.shown.isPlaying)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 1) {
                        Text(context.shown.title).font(.caption.weight(.semibold)).lineLimit(1)
                        Text(context.shown.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        SungLine(state: context.shown, font: .headline)
                            .lyricTransition(context.shown.transition, id: context.shown.line)
                        if let next = context.shown.next {
                            Text(next).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                .lyricTransition(context.shown.transition, id: next)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                }
            } compactLeading: {
                Cover(base64: context.shown.cover, size: 22)
            } compactTrailing: {
                Text(context.shown.line ?? "♪")
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .contentTransition(context.shown.transition == .cut ? .identity : .opacity)
                    .frame(maxWidth: 64)
            } minimal: {
                Cover(base64: context.shown.cover, size: 22)
            }
        }
    }
}

private struct LockScreenLyrics: View {
    let state: LyricsActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Cover(base64: state.cover, size: 22)
                Text(state.title).font(.caption.weight(.semibold)).lineLimit(1)
                Text(state.artist).font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                Spacer(minLength: 0)
            }
            SungLine(state: state, font: .headline)
                .lyricTransition(state.transition, id: state.line)
            if let next = state.next {
                Text(next)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .lyricTransition(state.transition, id: next)
            }
            if let start = state.songStart, let end = state.songEnd, start < end {
                SongProgress(range: start...end)
            }
        }
        .foregroundStyle(.white)
        .padding(14)
    }
}

/// The line being sung. With karaoke on, iOS fills it from left to right
/// between the line's start and the next line's, without updates.
/// How far into the song, moved by iOS between updates.
private struct SongProgress: View {
    let range: ClosedRange<Date>

    var body: some View {
        VStack(spacing: 2) {
            ProgressView(timerInterval: range, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .progressViewStyle(.linear)
            .tint(.white.opacity(0.8))
            HStack {
                Text(timerInterval: range, countsDown: false)
                Spacer()
                // A timer text takes all the width it gets.
                Text(timerInterval: range, countsDown: true).multilineTextAlignment(.trailing)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
    }
}

private extension View {
    /// A new line comes in as `transition` says. The view takes `id` as
    /// its identity, so a new line is a new view that the system animates
    /// in while the old one goes. The system picks the timing.
    @ViewBuilder
    func lyricTransition(_ transition: LyricTransition, id: String?) -> some View {
        switch transition {
        case .cut:
            self.contentTransition(.identity)
        case .fade:
            self.id(id).transition(.opacity)
        case .rise:
            self.id(id).transition(.asymmetric(
                insertion: .move(edge: .bottom).combined(with: .opacity),
                removal: .move(edge: .top).combined(with: .opacity)
            ))
        case .push:
            self.id(id).transition(.push(from: .bottom))
        case .zoom:
            self.id(id).transition(.asymmetric(
                insertion: .scale(scale: 0.85).combined(with: .opacity),
                removal: .scale(scale: 1.15).combined(with: .opacity)
            ))
        }
    }
}

private struct Cover: View {
    let base64: String?
    let size: CGFloat

    var body: some View {
        Group {
            if let base64, let data = Data(base64Encoded: base64), let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .frame(width: size, height: size)
                    .background(Color.white.opacity(0.15))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
    }
}
