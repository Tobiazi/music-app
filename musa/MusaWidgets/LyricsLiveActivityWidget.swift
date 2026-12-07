import ActivityKit
import SwiftUI
import WidgetKit

@main
struct MusaWidgets: WidgetBundle {
    var body: some Widget {
        LyricsLiveActivityWidget()
    }
}

/// The line being sung, on the lock screen and in the Dynamic Island.
struct LyricsLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsActivityAttributes.self) { context in
            LockScreenLyrics(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.45))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Cover(data: context.state.cover, size: 44)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .symbolEffect(.variableColor.iterative, isActive: context.state.isPlaying)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 1) {
                        Text(context.state.title).font(.caption.weight(.semibold)).lineLimit(1)
                        Text(context.state.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(context.state.line ?? "♪")
                            .font(.headline)
                            .lineLimit(2)
                            .lyricTransition(context.state.transition, id: context.state.line)
                        if let next = context.state.next {
                            Text(next).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                .lyricTransition(context.state.transition, id: next)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                }
            } compactLeading: {
                Cover(data: context.state.cover, size: 22)
            } compactTrailing: {
                Text(context.state.line ?? "♪")
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .contentTransition(context.state.transition == .cut ? .identity : .opacity)
                    .frame(maxWidth: 64)
            } minimal: {
                Cover(data: context.state.cover, size: 22)
            }
        }
    }
}

private struct LockScreenLyrics: View {
    let state: LyricsActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Cover(data: state.cover, size: 22)
                Text(state.title).font(.caption.weight(.semibold)).lineLimit(1)
                Text(state.artist).font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(state.line ?? "♪")
                .font(.headline)
                .lineLimit(2)
                .lyricTransition(state.transition, id: state.line)
            if let next = state.next {
                Text(next)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .lyricTransition(state.transition, id: next)
            }
        }
        .foregroundStyle(.white)
        .padding(14)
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
    let data: Data?
    let size: CGFloat

    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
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
