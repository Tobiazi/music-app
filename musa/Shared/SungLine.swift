import SwiftUI

/// The line being sung in the lyrics Live Activity. With karaoke, iOS
/// moves the sung part itself from the line's start and end times.
struct SungLine: View {
    let state: LyricsActivityAttributes.ContentState
    let font: Font

    var body: some View {
        let text = Text(state.line ?? "♪").font(font).lineLimit(2)
        if let start = state.lineStart, let end = state.lineEnd, start < end, state.karaoke != .off {
            switch state.karaoke {
            case .fill:
                text
                    .foregroundStyle(.white.opacity(0.4))
                    .overlay {
                        // A linear progress bar stretched over the text,
                        // cut to the shape of its letters. The bar is
                        // first given the text's whole size, so the copy
                        // used to cut it wraps exactly as the text does.
                        Self.bar(start...end)
                            .scaleEffect(x: 1, y: 60, anchor: .center)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .mask {
                                text.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            }
                    }
            case .bar, .off:
                VStack(alignment: .leading, spacing: 4) {
                    text
                    Self.bar(start...end)
                }
            }
        } else {
            text
        }
    }

    private static func bar(_ range: ClosedRange<Date>) -> some View {
        ProgressView(timerInterval: range, countsDown: false) {
            EmptyView()
        } currentValueLabel: {
            EmptyView()
        }
        .progressViewStyle(.linear)
        .tint(.white)
    }
}
