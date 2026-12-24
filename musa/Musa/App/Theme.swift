import CoreImage
import Observation
import SwiftUI
import UIKit

// MARK: - Themes

/// The highlight colour for buttons, the playing track and artist names.
enum AccentTheme: String, CaseIterable, Identifiable, Codable {
    case violet, indigo, blue, teal, mint, green, yellow, orange, red, pink, mono, artwork, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .violet: "Musa violet"
        case .indigo: "Indigo"
        case .blue: "Blue"
        case .teal: "Teal"
        case .mint: "Mint"
        case .green: "Green"
        case .yellow: "Yellow"
        case .orange: "Orange"
        case .red: "Red"
        case .pink: "Pink"
        case .mono: "Monochrome"
        case .artwork: "From cover art"
        case .custom: "Your own"
        }
    }

    /// The fixed colour. Nil for `artwork`, which follows the playing track,
    /// and for `custom`, which is in `AppSettings.customAccent`.
    var color: Color? {
        switch self {
        case .violet: Color(red: 0.64, green: 0.47, blue: 1.0)
        case .blue: Color(red: 0.32, green: 0.62, blue: 1.0)
        case .indigo: Color(red: 0.45, green: 0.47, blue: 1.0)
        case .teal: Color(red: 0.25, green: 0.82, blue: 0.80)
        case .mint: Color(red: 0.55, green: 0.94, blue: 0.76)
        case .yellow: Color(red: 1.0, green: 0.84, blue: 0.30)
        case .green: Color(red: 0.36, green: 0.86, blue: 0.46)
        case .pink: Color(red: 1.0, green: 0.44, blue: 0.72)
        case .orange: Color(red: 1.0, green: 0.62, blue: 0.26)
        case .red: Color(red: 1.0, green: 0.38, blue: 0.38)
        case .mono: Color.primary
        case .artwork, .custom: nil
        }
    }

    static let fallback = Color(red: 0.64, green: 0.47, blue: 1.0)
}

enum AppearanceMode: String, CaseIterable, Identifiable, Codable {
    case dark, system, light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: "Dark"
        case .system: "System"
        case .light: "Light"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .dark: .dark
        case .system: nil
        case .light: .light
        }
    }
}

/// Applies the chosen colours, font, cover corners and light or dark mode.
private struct MusaThemeModifier: ViewModifier {
    @Environment(AppSettings.self) private var settings
    @Environment(MusaPlayer.self) private var player
    @Environment(ArtworkColors.self) private var colors
    /// The last cover colour, kept until the next cover's is known.
    @State private var lastColor: UIColor?

    private var coverColor: UIColor? { colors.color(for: coverURL) ?? lastColor }

    func body(content: Content) -> some View {
        content
            .onChange(of: colors.color(for: coverURL), initial: true) { _, new in
                if let new { lastColor = new }
            }
            .tint(accent)
            .environment(\.musaAccent, accent)
            .environment(\.musaPalette, palette)
            .environment(\.coverCorners, settings.coverCorners)
            .environment(\.trackRowSize, settings.trackRowSize)
            .fontDesign(settings.font.design)
            .preferredColorScheme(settings.appearance.colorScheme)
            .task(id: "\(usesCoverColor) \(coverURL?.absoluteString ?? "")") {
                if usesCoverColor { await colors.load(coverURL) }
            }
            .animation(.easeInOut(duration: 0.4), value: coverURL)
    }

    private var coverURL: URL? { player.current?.track.coverURL(width: 160) }

    private var usesCoverColor: Bool { settings.theme == .artwork || settings.pageTheme == .artwork }

    /// Nil uses the system's page colours.
    private var palette: MusaPalette? {
        switch settings.pageTheme {
        case .artwork: coverColor.map { MusaPalette(seed: RGBColor($0)) }
        case .custom: MusaPalette(seed: settings.customPage)
        default: settings.pageTheme.palette
        }
    }

    private var accent: Color {
        if settings.theme == .custom { return settings.customAccent.color }
        if let fixed = settings.theme.color { return fixed }
        if let base = coverColor {
            return Color(base.adjusted(saturation: 0.35...0.9, brightness: 0.85...1.0))
        }
        return AccentTheme.fallback
    }
}

extension EnvironmentValues {
    /// The accent as a colour, for Swift Charts: a chart may draw `.tint` in
    /// a colour scale with the system's accent instead of Musa's.
    @Entry var musaAccent: Color = AccentTheme.fallback
    /// The page and card colours. Nil uses the system's.
    @Entry var musaPalette: MusaPalette? = nil
    @Entry var coverCorners: CoverCorners = .standard
    @Entry var trackRowSize: TrackRowSize = .standard
}

extension View {
    func musaTheme() -> some View { modifier(MusaThemeModifier()) }
}

// MARK: - Page colours

/// The page colour behind a list or scroll view. Without a palette the
/// system's own background stays.
private struct PageColorModifier: ViewModifier {
    @Environment(\.musaPalette) private var palette
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(palette == nil ? .automatic : .hidden)
            .background {
                if let palette { palette.page(scheme).ignoresSafeArea() }
            }
    }
}

/// What a list's rows are drawn on when a palette is set.
enum ListRowStyle {
    /// The palette's card colour, for grouped lists and forms.
    case card
    /// The page itself, for plain lists.
    case page
}

private struct RowColorModifier: ViewModifier {
    let style: ListRowStyle
    @Environment(\.musaPalette) private var palette
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        // Two branches rather than a background that may be nil: rows already
        // on the page lost their background when it went from nil to a colour
        // while another page covered them. This way they are made anew.
        if let palette {
            content.listRowBackground(style == .card ? palette.card(scheme) : Color.clear)
        } else {
            content
        }
    }
}

extension View {
    /// Goes on a page's list or scroll view.
    func musaPage() -> some View { modifier(PageColorModifier()) }

    /// Goes on rows or sections of a list. `MusaList` and `MusaForm` do this
    /// for all their rows.
    func musaRows(_ style: ListRowStyle = .card) -> some View { modifier(RowColorModifier(style: style)) }
}

/// A `List` in the theme's page and card colours. A page with rows that have
/// their own background uses `List` with `musaPage` and `musaRows` instead.
struct MusaList<Content: View>: View {
    var rows: ListRowStyle = .card
    @ViewBuilder let content: Content

    var body: some View {
        List {
            Group { content }.musaRows(rows)
        }
        .musaPage()
    }
}

/// A `Form` in the theme's page and card colours.
struct MusaForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Form {
            Group { content }.musaRows()
        }
        .musaPage()
    }
}

// MARK: - Colours from cover art

/// The average colour of each cover, used to tint backgrounds and tiles.
/// Colours are kept on the phone, so Home's tiles have them at once on the
/// next launch. A new colour comes from the cover ImageStore already has,
/// not from a second download.
@MainActor
@Observable
final class ArtworkColors {
    private var colors: [URL: UIColor] = [:]
    /// New colours, put in together, because each change to `colors`
    /// redraws every view that shows one.
    @ObservationIgnored private var pending: [URL: UIColor] = [:]
    @ObservationIgnored private var loading: Set<URL> = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// Cover URLs in the order their colours came in, oldest first, so the
    /// newest are the ones kept.
    @ObservationIgnored private var order: [URL] = []

    nonisolated private static let cacheKey = "artwork-colours"
    private static let limit = 1500

    /// Red, green and blue from 0 to 1, keyed by the cover URL.
    private struct Saved: Codable {
        var colors: [String: [Double]]
        /// The keys, oldest first. Nil in a file from before it was saved.
        var order: [String]?
    }

    /// One colour as it's read from the file.
    struct SavedColor: Sendable {
        let url: URL
        let red, green, blue: Double
    }

    /// Reads the saved colours on another thread, for `init` a moment later.
    static func startLoading() -> EarlyLoad<[SavedColor]> { EarlyLoad { ArtworkColors.readSaved() } }

    /// The saved colours, oldest first.
    nonisolated private static func readSaved() -> [SavedColor] {
        guard let saved = DiskCache.load(Saved.self, key: cacheKey) else { return [] }
        return (saved.order ?? Array(saved.colors.keys)).compactMap { key in
            guard let rgb = saved.colors[key], rgb.count == 3, let url = URL(string: key) else { return nil }
            return SavedColor(url: url, red: rgb[0], green: rgb[1], blue: rgb[2])
        }
    }

    init(early: EarlyLoad<[SavedColor]>? = nil) {
        let saved = early?.wait() ?? Self.readSaved()
        var found: [URL: UIColor] = [:]
        for color in saved { found[color.url] = UIColor(red: color.red, green: color.green, blue: color.blue, alpha: 1) }
        colors = found
        order = saved.map(\.url)
    }

    func color(for url: URL?) -> UIColor? {
        guard let url else { return nil }
        return colors[url]
    }

    func load(_ url: URL?) async {
        guard let url, colors[url] == nil, pending[url] == nil, !loading.contains(url) else { return }
        loading.insert(url)
        defer { loading.remove(url) }
        guard let image = await ImageStore.shared.image(for: url) else { return }
        let average = await Task.detached(priority: .utility) { ArtworkColors.averageColor(of: image) }.value
        if let average {
            if pending.isEmpty { schedulePutIn() }
            pending[url] = average
        }
    }

    /// Puts the colours found in the last moment in at once, so a screen of
    /// tiles redraws once rather than once a tile. Saves them too.
    private func schedulePutIn() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self else { return }
            self.colors.merge(self.pending) { _, new in new }
            let added = Set(self.pending.keys)
            self.order.removeAll { added.contains($0) }
            self.order += added
            // Only the newest colours stay, in memory as on disk.
            if self.order.count > Self.limit {
                for old in self.order.prefix(self.order.count - Self.limit) { self.colors[old] = nil }
                self.order.removeFirst(self.order.count - Self.limit)
            }
            self.pending = [:]
            self.scheduleSave()
        }
    }

    /// Saves a second after the last new colour, so a screen of tiles saves once.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            // Copied here, and the rest is done off the main thread.
            let colors = self.colors, order = self.order
            Self.saves.async { Self.save(colors, order: order) }
        }
    }

    /// Runs one after another, so an older list never lands after a newer one.
    private static let saves = DispatchQueue(label: "io.github.tobiazi.musa.artwork-colours", qos: .utility)

    nonisolated private static func save(_ colors: [URL: UIColor], order: [URL]) {
        var saved: [String: [Double]] = [:]
        for url in order {
            guard let color = colors[url] else { continue }
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            saved[url.absoluteString] = [Double(red), Double(green), Double(blue)]
        }
        DiskCache.save(Saved(colors: saved, order: order.map(\.absoluteString)), key: cacheKey)
    }

    nonisolated static func averageColor(of image: UIImage) -> UIColor? {
        if let cgImage = image.cgImage {
            return averageColor(of: CIImage(cgImage: cgImage))
        }
        guard let data = image.pngData() else { return nil }
        return averageColor(of: data)
    }

    /// A page background: dark and muted in dark mode, pale in light mode.
    /// Nil until the cover's colour is known.
    func backdrop(for url: URL?, scheme: ColorScheme) -> Color? {
        guard let base = color(for: url) else { return nil }
        return scheme == .dark
            ? Color(base.adjusted(saturation: 0.25...0.65, brightness: 0.30...0.40))
            : Color(base.adjusted(saturation: 0.10...0.30, brightness: 0.90...0.96))
    }

    /// A Home tile background, a little deeper than the page.
    func tile(for url: URL?, scheme: ColorScheme) -> Color {
        guard let base = color(for: url) else { return Color.primary.opacity(0.08) }
        return scheme == .dark
            ? Color(base.adjusted(saturation: 0.25...0.60, brightness: 0.22...0.30))
            : Color(base.adjusted(saturation: 0.10...0.30, brightness: 0.86...0.92))
    }

    nonisolated static func averageColor(of data: Data) -> UIColor? {
        guard let image = CIImage(data: data) else { return nil }
        return averageColor(of: image)
    }

    /// Made once: a CIContext is slow to make. It's safe to share between threads.
    nonisolated(unsafe) private static let averagingContext = CIContext(options: [.workingColorSpace: NSNull()])

    nonisolated static func averageColor(of image: CIImage) -> UIColor? {
        let extent = CIVector(cgRect: image.extent)
        guard let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: image, kCIInputExtentKey: extent]),
              let output = filter.outputImage
        else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        averagingContext.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        return UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
    }
}

extension UIColor {
    /// The same hue with saturation and brightness moved into the given ranges.
    func adjusted(saturation: ClosedRange<CGFloat>, brightness: ClosedRange<CGFloat>) -> UIColor {
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        guard getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha) else { return self }
        return UIColor(
            hue: hue,
            // A cover without colour stays grey: its hue is 0, which is red.
            saturation: min(max(sat, min(saturation.lowerBound, sat * 4)), saturation.upperBound),
            brightness: min(max(bri, brightness.lowerBound), brightness.upperBound),
            alpha: 1
        )
    }
}

/// White, or black on a light accent, for text and symbols on the accent.
struct OnAccent: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        let accent = environment.musaAccent.resolve(in: environment)
        let luminance = 0.2126 * accent.linearRed + 0.7152 * accent.linearGreen + 0.0722 * accent.linearBlue
        return luminance > 0.37 ? .black : .white
    }
}

// MARK: - Glass controls

extension View {
    /// Glass behind a `Menu`. With the glass modifier on the menu itself, its
    /// button lags behind the page when scrolling after the menu has closed,
    /// so the glass is a separate view under it.
    func menuGlass<S: Shape>(in shape: S) -> some View {
        background { Color.clear.glassEffect(.regular, in: shape) }
    }
}

/// A round glass button with a symbol, such as back, more or queue.
struct GlassIconButton: View {
    let systemImage: String
    let label: String
    var size: CGFloat = 44
    var tinted = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(tinted ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }
}

/// Shuffle, a wide Play button and a menu, under a detail page's title.
struct DetailActions<MenuItems: View>: View {
    var isDisabled = false
    let play: () -> Void
    let shuffle: () -> Void
    @ViewBuilder let menuItems: MenuItems

    var body: some View {
        GlassEffectContainer(spacing: 14) {
            HStack(spacing: 14) {
                Button(action: shuffle) {
                    Image(systemName: "shuffle")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.tint)
                        .frame(width: 54, height: 54)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Shuffle")
                .disabled(isDisabled)
                .opacity(isDisabled ? 0.6 : 1)

                Button(action: play) {
                    Label("Play", systemImage: "play.fill")
                        .font(.headline)
                        .foregroundStyle(.tint)
                        .frame(width: 136, height: 54)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(Color.white.opacity(0.10)).interactive(), in: .capsule)
                .disabled(isDisabled)
                .opacity(isDisabled ? 0.6 : 1)

                Menu {
                    menuItems
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 54, height: 54)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .menuGlass(in: .circle)
                .accessibilityLabel("More")
            }
        }
        // The menu stays usable on an empty list, such as a new playlist
        // that can still be edited, shared or deleted.
    }
}

/// A small glass tile with a symbol over a short label, as in the queue's bottom row.
struct GlassTileLabel: View {
    let title: String
    let systemImage: String
    var isOn = false

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage).font(.title3.weight(.semibold))
            Text(title).font(.caption.weight(.medium)).lineLimit(1)
        }
        .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .frame(maxWidth: .infinity, minHeight: 66)
        .contentShape(RoundedRectangle(cornerRadius: 18))
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 18))
    }
}

/// The page background under a detail page: the cover's colour fading into the page colour.
struct BackdropGradient: View {
    let color: Color

    @Environment(\.musaPalette) private var palette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: color, location: 0),
                .init(color: color, location: 0.35),
                .init(color: palette?.page(scheme) ?? Color(.systemBackground), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }
}
