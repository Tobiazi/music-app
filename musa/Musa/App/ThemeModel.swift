import SwiftUI
import UIKit

// MARK: - Colours as numbers

/// A colour with 8 bits a channel, saved as "#RRGGBB". Whole numbers, so a
/// colour is the same before and after it's saved.
struct RGBColor: Codable, Hashable, Sendable {
    let red: Int
    let green: Int
    let blue: Int

    init(red: Int, green: Int, blue: Int) {
        self.red = min(max(red, 0), 255)
        self.green = min(max(green, 0), 255)
        self.blue = min(max(blue, 0), 255)
    }

    /// 0xRRGGBB.
    init(_ value: Int) {
        self.init(red: (value >> 16) & 0xFF, green: (value >> 8) & 0xFF, blue: value & 0xFF)
    }

    /// "#RRGGBB", with or without the "#".
    init?(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let value = Int(digits, radix: 16) else { return nil }
        self.init(value)
    }

    init(_ color: UIColor) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        self.init(
            red: Int((red * 255).rounded()),
            green: Int((green * 255).rounded()),
            blue: Int((blue * 255).rounded())
        )
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let color = RGBColor(hex: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a colour: \(text)")
        }
        self = color
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }

    var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }

    var uiColor: UIColor {
        UIColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }

    var color: Color { Color(uiColor) }

    /// How light the colour looks, from 0 to 1, as WCAG defines it.
    var luminance: Double {
        func linear(_ channel: Int) -> Double {
            let value = Double(channel) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// The WCAG contrast between two colours, from 1 to 21.
    func contrast(with other: RGBColor) -> Double {
        let lighter = max(luminance, other.luminance), darker = min(luminance, other.luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

// MARK: - Page colours

/// The colours of the pages and of the cards on them, in dark and light mode.
struct MusaPalette: Hashable, Sendable {
    var darkPage: RGBColor
    var darkCard: RGBColor
    var lightPage: RGBColor
    var lightCard: RGBColor

    init(darkPage: Int, darkCard: Int, lightPage: Int, lightCard: Int) {
        self.darkPage = RGBColor(darkPage)
        self.darkCard = RGBColor(darkCard)
        self.lightPage = RGBColor(lightPage)
        self.lightCard = RGBColor(lightCard)
    }

    /// A palette in the hue of one colour. The colour is darkened for dark
    /// mode and lightened for light mode, so text on it can be read.
    init(seed: RGBColor) {
        let base = seed.uiColor
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        base.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let dark = min(brightness, 0.18)
        darkPage = RGBColor(base.adjusted(saturation: 0...0.70, brightness: dark...dark))
        darkCard = RGBColor(base.adjusted(saturation: 0...0.55, brightness: (dark + 0.09)...(dark + 0.09)))
        // Never white, or the white cards on it can't be told apart.
        lightPage = RGBColor(base.adjusted(saturation: 0...0.12, brightness: 0.95...0.97))
        lightCard = RGBColor(base.adjusted(saturation: 0...0.04, brightness: 1...1))
    }

    func page(_ scheme: ColorScheme) -> Color { (scheme == .dark ? darkPage : lightPage).color }
    func card(_ scheme: ColorScheme) -> Color { (scheme == .dark ? darkCard : lightCard).color }

    /// iOS's own colours, for the previews in Settings. The pages themselves
    /// use the system's colours when no palette is set.
    static let system = MusaPalette(darkPage: 0x000000, darkCard: 0x1C1C1E, lightPage: 0xFFFFFF, lightCard: 0xF2F2F7)
}

/// The colour behind Musa's pages.
enum PageTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard, graphite, midnight, ocean, forest, plum, ember, paper, artwork, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: "Standard"
        case .graphite: "Graphite"
        case .midnight: "Midnight"
        case .ocean: "Ocean"
        case .forest: "Forest"
        case .plum: "Plum"
        case .ember: "Ember"
        case .paper: "Paper"
        case .artwork: "From cover art"
        case .custom: "Your own"
        }
    }

    /// The fixed colours. Nil for `standard`, which uses the system's, and
    /// for `artwork` and `custom`, whose colours come from elsewhere.
    var palette: MusaPalette? {
        switch self {
        case .standard, .artwork, .custom: nil
        case .graphite: MusaPalette(darkPage: 0x17181B, darkCard: 0x26282D, lightPage: 0xECEDEF, lightCard: 0xFAFAFB)
        case .midnight: MusaPalette(darkPage: 0x0B1026, darkCard: 0x182040, lightPage: 0xE8EDFA, lightCard: 0xFAFBFF)
        case .ocean: MusaPalette(darkPage: 0x061A20, darkCard: 0x102D36, lightPage: 0xE3F2F4, lightCard: 0xF7FDFD)
        case .forest: MusaPalette(darkPage: 0x0B1A12, darkCard: 0x172C20, lightPage: 0xE7F2E9, lightCard: 0xF8FCF8)
        case .plum: MusaPalette(darkPage: 0x1C0E22, darkCard: 0x2F1B38, lightPage: 0xF5EAF6, lightCard: 0xFDF8FD)
        case .ember: MusaPalette(darkPage: 0x1F100A, darkCard: 0x351E15, lightPage: 0xFAEDE4, lightCard: 0xFFF9F5)
        case .paper: MusaPalette(darkPage: 0x1C1813, darkCard: 0x2D2720, lightPage: 0xF4ECDC, lightCard: 0xFCF7EC)
        }
    }
}

// MARK: - Text and covers

/// The typeface of Musa's text.
enum AppFont: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard, rounded, serif, monospaced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: "Standard"
        case .rounded: "Rounded"
        case .serif: "Serif"
        case .monospaced: "Typewriter"
        }
    }

    /// Nil leaves every text in the design it asks for.
    var design: Font.Design? {
        switch self {
        case .standard: nil
        case .rounded: .rounded
        case .serif: .serif
        case .monospaced: .monospaced
        }
    }
}

/// How round the corners of covers are. Artists' pictures stay circles.
enum CoverCorners: String, CaseIterable, Identifiable, Codable, Sendable {
    case square, standard, round

    var id: String { rawValue }

    var title: String {
        switch self {
        case .square: "Square"
        case .standard: "Rounded"
        case .round: "Very round"
        }
    }

    /// The corner radius of a cover with this side length. Nil is a cover as
    /// wide as the screen.
    func radius(size: CGFloat?) -> CGFloat {
        let isLarge = (size ?? 200) > 100
        return switch self {
        case .square: 0
        case .standard: isLarge ? 12 : 6
        case .round: isLarge ? 28 : 14
        }
    }

    /// The corner radius of Home's tiles, which hold a cover and a name.
    var tileRadius: CGFloat {
        switch self {
        case .square: 0
        case .standard: 8
        case .round: 18
        }
    }
}

/// How tall track rows are.
enum TrackRowSize: String, CaseIterable, Identifiable, Sendable {
    case compact, standard, large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: "Compact"
        case .standard: "Standard"
        case .large: "Large"
        }
    }

    var coverSize: CGFloat {
        switch self {
        case .compact: 40
        case .standard: 48
        case .large: 58
        }
    }

    var verticalPadding: CGFloat {
        switch self {
        case .compact: 0
        case .standard: 4
        case .large: 7
        }
    }
}

// MARK: - Now Playing

/// What's behind Now Playing. It's always dark, since its text is white.
enum NowPlayingBackdrop: String, CaseIterable, Identifiable, Sendable {
    case blur, cover, page, black

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blur: "Blurred cover"
        case .cover: "Cover colour"
        case .page: "Page colour"
        case .black: "Black"
        }
    }
}

/// How big the lyrics in Now Playing are.
enum LyricsTextSize: String, CaseIterable, Identifiable, Sendable {
    case small, standard, large, huge

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: "Small"
        case .standard: "Standard"
        case .large: "Large"
        case .huge: "Very large"
        }
    }

    var points: CGFloat {
        switch self {
        case .small: 20
        case .standard: 26
        case .large: 32
        case .huge: 38
        }
    }
}

// MARK: - Home

/// The parts of Home, in their default order.
enum HomeSection: String, CaseIterable, Identifiable, Sendable {
    case recent, mixes, madeForYou, likedAlbums, artists

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recent: "Recently played"
        case .mixes: "Your mixes"
        case .madeForYou: "Made for you"
        case .likedAlbums: "Recently liked albums"
        case .artists: "Your artists"
        }
    }

    /// Every section once, in the saved order. A section that the saved
    /// order doesn't know, such as one added in an update, goes last.
    static func order(from saved: [String]?) -> [HomeSection] {
        var order: [HomeSection] = []
        for section in (saved ?? []).compactMap(HomeSection.init) where !order.contains(section) {
            order.append(section)
        }
        return order + allCases.filter { !order.contains($0) }
    }
}

// MARK: - Themes

/// The settings that make up a theme.
struct ThemeValues: Codable, Hashable {
    var accent: AccentTheme = .violet
    /// Set only when `accent` is `.custom`.
    var customAccent: RGBColor?
    var page: PageTheme = .standard
    /// Set only when `page` is `.custom`.
    var customPage: RGBColor?
    var mode: AppearanceMode = .dark
    var font: AppFont = .standard
    var corners: CoverCorners = .standard
}

/// A named set of colours, font and corners. Musa has some, and the user
/// can save their own.
struct MusaTheme: Codable, Hashable, Identifiable {
    let id: String
    var name: String
    var values: ThemeValues

    static let builtIn: [MusaTheme] = [
        MusaTheme(id: "musa", name: "Musa", values: ThemeValues()),
        MusaTheme(id: "cover", name: "Cover art", values: ThemeValues(accent: .artwork, page: .artwork)),
        MusaTheme(id: "midnight", name: "Midnight", values: ThemeValues(accent: .blue, page: .midnight)),
        MusaTheme(id: "ocean", name: "Ocean", values: ThemeValues(accent: .teal, page: .ocean, font: .rounded)),
        MusaTheme(id: "forest", name: "Forest", values: ThemeValues(accent: .green, page: .forest)),
        MusaTheme(id: "plum", name: "Plum", values: ThemeValues(accent: .pink, page: .plum, font: .rounded, corners: .round)),
        MusaTheme(id: "ember", name: "Ember", values: ThemeValues(accent: .orange, page: .ember)),
        MusaTheme(id: "graphite", name: "Graphite", values: ThemeValues(accent: .mono, page: .graphite)),
        MusaTheme(
            id: "paper", name: "Paper",
            values: ThemeValues(accent: .custom, customAccent: RGBColor(0x9A4A24), page: .paper, mode: .light, font: .serif, corners: .square)
        ),
        MusaTheme(id: "terminal", name: "Terminal", values: ThemeValues(accent: .green, font: .monospaced, corners: .square)),
    ]
}
