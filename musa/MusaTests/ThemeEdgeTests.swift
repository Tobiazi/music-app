import SwiftUI
import UIKit
import XCTest
@testable import Musa

/// Edge cases of the themes: colours, covers without colour, and settings
/// that are missing, damaged or from another version of Musa.
@MainActor
final class ThemeEdgeTests: XCTestCase {
    private let white = RGBColor(0xFFFFFF)
    private let black = RGBColor(0x000000)

    /// Every setting that Appearance and its pages save.
    private let keys = [
        "appearance.theme", "appearance.mode", "appearance.customAccent", "appearance.page", "appearance.customPage",
        "appearance.font", "appearance.coverCorners", "appearance.trackRowSize", "appearance.savedThemes",
        "appearance.showsTabNames", "appearance.tintsFromArtwork", "appearance.spinsMiniCover",
        "nowPlaying.backdrop", "nowPlaying.tintsScrubber", "nowPlaying.showsTrackBadges", "nowPlaying.lyricsTextSize",
        "nowPlaying.centersLyrics", "home.sections", "home.hiddenSections", "home.greetsByName",
    ]

    /// Runs `body` with these settings missing, and puts the old ones back.
    private func withoutSavedSettings(_ body: () throws -> Void) rethrows {
        let defaults = UserDefaults.standard
        let before = keys.map { ($0, defaults.object(forKey: $0)) }
        for key in keys { defaults.removeObject(forKey: key) }
        defer {
            for (key, value) in before {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        try body()
    }

    private func picture(_ color: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
    }

    // MARK: - Colours as numbers

    func testEveryChannelValueSurvivesHexAndUIColor() {
        for value in 0...255 {
            let color = RGBColor(red: value, green: 255 - value, blue: (value * 7) % 256)
            XCTAssertEqual(RGBColor(hex: color.hex), color)
            XCTAssertEqual(RGBColor(color.uiColor), color)
            XCTAssertEqual(RGBColor(UIColor(color.color)), color)
        }
    }

    func testHexWithOddText() {
        for text in ["#", "##123456", " #123456", "#123456 ", "-12345", "0x1234", "#12345\u{301}6", "#\u{FF11}23456", "\u{0661}23456"] {
            XCTAssertNil(RGBColor(hex: text), text)
        }
    }

    /// The colour picker gives Display P3 colours, which lie outside sRGB.
    func testColorsOutsideSRGBAreClamped() {
        XCTAssertEqual(RGBColor(UIColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)), RGBColor(0xFF0000))
        XCTAssertEqual(RGBColor(UIColor(red: 1.5, green: -0.5, blue: 0.5, alpha: 1)), RGBColor(0xFF0080))
        XCTAssertEqual(RGBColor(UIColor(white: 1, alpha: 1)), RGBColor(0xFFFFFF))
        XCTAssertEqual(RGBColor(red: -1, green: 300, blue: 5), RGBColor(red: 0, green: 255, blue: 5))
    }

    func testADamagedColorIsAnError() {
        XCTAssertThrowsError(try JSONDecoder().decode([RGBColor].self, from: Data(#"["violet"]"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode([RGBColor].self, from: Data("[1]".utf8)))
    }

    func testContrastEnds() {
        XCTAssertEqual(black.contrast(with: white), 21, accuracy: 0.001)
        XCTAssertEqual(white.contrast(with: black), 21, accuracy: 0.001)
        XCTAssertEqual(white.contrast(with: white), 1, accuracy: 0.001)
    }

    // MARK: - Pages

    func testTextIsReadableForPageColorsFromTheWholeCube() {
        for red in stride(from: 0, through: 255, by: 51) {
            for green in stride(from: 0, through: 255, by: 51) {
                for blue in stride(from: 0, through: 255, by: 51) {
                    let seed = RGBColor(red: red, green: green, blue: blue)
                    let palette = MusaPalette(seed: seed)
                    XCTAssertGreaterThan(palette.darkPage.contrast(with: white), 9, seed.hex)
                    XCTAssertGreaterThan(palette.darkCard.contrast(with: white), 9, seed.hex)
                    XCTAssertGreaterThan(palette.lightPage.contrast(with: black), 9, seed.hex)
                    XCTAssertGreaterThan(palette.lightCard.contrast(with: black), 9, seed.hex)
                    XCTAssertNotEqual(palette.darkPage, palette.darkCard, seed.hex)
                }
            }
        }
    }

    /// A white page colour gives white cards.
    func testCardsDifferFromAWhitePage() {
        let palette = MusaPalette(seed: white)
        XCTAssertNotEqual(palette.lightPage, palette.lightCard)
    }

    // MARK: - Covers

    func testAverageColorOfPlainCovers() throws {
        for value in [0x000000, 0xFFFFFF, 0x808080, 0xC22D3A] {
            let color = RGBColor(value)
            let average = RGBColor(try XCTUnwrap(ArtworkColors.averageColor(of: picture(color.uiColor))))
            XCTAssertLessThanOrEqual(abs(average.red - color.red), 2, color.hex)
            XCTAssertLessThanOrEqual(abs(average.green - color.green), 2, color.hex)
            XCTAssertLessThanOrEqual(abs(average.blue - color.blue), 2, color.hex)
        }
        XCTAssertNil(ArtworkColors.averageColor(of: Data("not a picture".utf8)))
        XCTAssertNil(ArtworkColors.averageColor(of: UIImage()))
    }

    /// Black, white and grey have hue 0, which is
    /// red, so a black and white cover gave a pink accent and red pages.
    func testACoverWithoutColorStaysWithoutColor() {
        for value in [0x000000, 0x808080, 0xFFFFFF] {
            let accent = RGBColor(RGBColor(value).uiColor.adjusted(saturation: 0.35...0.9, brightness: 0.85...1.0))
            let spread = max(accent.red, accent.green, accent.blue) - min(accent.red, accent.green, accent.blue)
            XCTAssertLessThanOrEqual(spread, 4, "\(RGBColor(value).hex) gives \(accent.hex)")
        }
    }

    /// A cover with some colour still gets a colourful accent.
    func testAMutedCoverIsMadeColorful() {
        let accent = RGBColor(RGBColor(0x607080).uiColor.adjusted(saturation: 0.35...0.9, brightness: 0.85...1.0))
        XCTAssertGreaterThan(accent.blue - accent.red, 60, accent.hex)
    }

    // MARK: - Accents

    func testFixedAccentsAreReadableInDarkMode() throws {
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        let palettes = [MusaPalette.system] + PageTheme.allCases.compactMap(\.palette)
        for accent in AccentTheme.allCases {
            guard let color = accent.color else { continue }
            let shown = RGBColor(UIColor(color).resolvedColor(with: dark))
            for palette in palettes {
                XCTAssertGreaterThan(shown.contrast(with: palette.darkPage), 3, accent.rawValue)
                XCTAssertGreaterThan(shown.contrast(with: palette.darkCard), 3, accent.rawValue)
            }
        }
    }

    // MARK: - Home

    func testHomeSectionsFromOtherVersions() {
        XCTAssertEqual(HomeSection.order(from: []), HomeSection.allCases)
        // Saved before `artists` existed: the new part goes last.
        XCTAssertEqual(HomeSection.order(from: ["likedAlbums", "mixes", "recent", "madeForYou"]), [.likedAlbums, .mixes, .recent, .madeForYou, .artists])
        XCTAssertEqual(HomeSection.order(from: ["", "Recent"]), HomeSection.allCases)
    }

    // MARK: - Settings

    func testDefaults() {
        withoutSavedSettings {
            let settings = AppSettings()
            XCTAssertEqual(settings.themeValues, ThemeValues())
            XCTAssertEqual(settings.currentTheme?.id, "musa")
            XCTAssertEqual(settings.trackRowSize, .standard)
            XCTAssertEqual(settings.nowPlayingBackdrop, .blur)
            XCTAssertEqual(settings.lyricsTextSize, .standard)
            XCTAssertEqual(settings.homeSections, HomeSection.allCases)
            XCTAssertTrue(settings.hiddenHomeSections.isEmpty)
            XCTAssertTrue(settings.savedThemes.isEmpty)
            XCTAssertTrue(settings.showsTrackBadges)
            XCTAssertTrue(settings.greetsByName)
            XCTAssertTrue(settings.tintsFromArtwork)
            XCTAssertFalse(settings.tintsScrubber)
            XCTAssertFalse(settings.centersLyrics)
            XCTAssertFalse(settings.showsTabNames)
            XCTAssertFalse(settings.spinsMiniCover)
        }
    }

    /// A value of the wrong type or one this version doesn't know gives the default.
    func testDamagedSettings() {
        withoutSavedSettings {
            for key in keys { UserDefaults.standard.set("nonsense", forKey: key) }
            var settings = AppSettings()
            XCTAssertEqual(settings.themeValues, ThemeValues())
            XCTAssertEqual(settings.homeSections, HomeSection.allCases)
            XCTAssertTrue(settings.hiddenHomeSections.isEmpty)
            XCTAssertTrue(settings.savedThemes.isEmpty)
            XCTAssertTrue(settings.showsTrackBadges)
            XCTAssertTrue(settings.greetsByName)
            for key in keys { UserDefaults.standard.set(Data([1, 2, 3]), forKey: key) }
            settings = AppSettings()
            XCTAssertEqual(settings.themeValues, ThemeValues())
            XCTAssertEqual(settings.homeSections, HomeSection.allCases)
            XCTAssertTrue(settings.savedThemes.isEmpty)
        }
    }

    func testEverySettingIsSaved() {
        withoutSavedSettings {
            let settings = AppSettings()
            settings.theme = .custom
            settings.customAccent = RGBColor(0x010203)
            settings.pageTheme = .custom
            settings.customPage = RGBColor(0xFEDCBA)
            settings.appearance = .system
            settings.font = .serif
            settings.coverCorners = .round
            settings.trackRowSize = .large
            settings.nowPlayingBackdrop = .page
            settings.tintsScrubber = true
            settings.showsTrackBadges = false
            settings.lyricsTextSize = .huge
            settings.centersLyrics = true
            settings.homeSections.move(fromOffsets: IndexSet(integer: 0), toOffset: 5)
            settings.hiddenHomeSections = [.mixes, .artists]
            settings.greetsByName = false
            settings.showsTabNames = true
            settings.tintsFromArtwork = false
            settings.spinsMiniCover = true

            let again = AppSettings()
            XCTAssertEqual(again.themeValues, settings.themeValues)
            XCTAssertEqual(again.themeValues.customAccent, RGBColor(0x010203))
            XCTAssertEqual(again.themeValues.customPage, RGBColor(0xFEDCBA))
            XCTAssertEqual(again.trackRowSize, .large)
            XCTAssertEqual(again.nowPlayingBackdrop, .page)
            XCTAssertTrue(again.tintsScrubber)
            XCTAssertFalse(again.showsTrackBadges)
            XCTAssertEqual(again.lyricsTextSize, .huge)
            XCTAssertTrue(again.centersLyrics)
            XCTAssertEqual(again.homeSections, [.mixes, .madeForYou, .likedAlbums, .artists, .recent])
            XCTAssertEqual(again.hiddenHomeSections, [.mixes, .artists])
            XCTAssertFalse(again.greetsByName)
            XCTAssertTrue(again.showsTabNames)
            XCTAssertFalse(again.tintsFromArtwork)
            XCTAssertTrue(again.spinsMiniCover)
        }
    }

    // MARK: - Saved themes

    func testReplacingAndDeletingThemes() throws {
        try withoutSavedSettings {
            let settings = AppSettings()
            settings.font = .monospaced
            settings.saveTheme(named: "Midnight")
            let first = try XCTUnwrap(settings.currentTheme)
            XCTAssertNotEqual(first.id, "midnight", "A theme named like one of Musa's is still the user's own")
            settings.trackRowSize = .large
            XCTAssertEqual(settings.currentTheme?.id, first.id, "The row size isn't part of a theme")

            settings.coverCorners = .round
            XCTAssertNil(settings.currentTheme)
            settings.saveTheme(named: "Midnight")
            XCTAssertEqual(settings.savedThemes.count, 1)
            XCTAssertEqual(settings.currentTheme?.id, first.id)

            settings.coverCorners = .square
            settings.saveTheme(named: "\u{1F3B5} e\u{301}")
            settings.coverCorners = .standard
            settings.saveTheme(named: "\u{1F3B5} \u{E9}")
            XCTAssertEqual(settings.savedThemes.count, 2, "The same name in another Unicode form")
            XCTAssertEqual(AppSettings().savedThemes, settings.savedThemes)

            let used = settings.themeValues
            settings.deleteTheme(id: "musa")
            XCTAssertEqual(settings.savedThemes.count, 2)
            for theme in settings.savedThemes { settings.deleteTheme(id: theme.id) }
            XCTAssertNil(settings.currentTheme)
            XCTAssertEqual(settings.themeValues, used, "Deleting the theme in use keeps its look")
            XCTAssertTrue(AppSettings().savedThemes.isEmpty)
        }
    }

    /// One theme with an accent this version
    /// doesn't know made every saved theme disappear.
    func testOneUnreadableThemeDoesNotHideTheOthers() throws {
        try withoutSavedSettings {
            let good = MusaTheme(id: "a", name: "Good", values: ThemeValues(accent: .teal))
            var list = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode([good, good])) as? [[String: Any]])
            var values = try XCTUnwrap(list[1]["values"] as? [String: Any])
            values["accent"] = "a colour from a newer Musa"
            list[1]["id"] = "b"
            list[1]["values"] = values
            UserDefaults.standard.set(try JSONSerialization.data(withJSONObject: list), forKey: "appearance.savedThemes")
            XCTAssertEqual(AppSettings().savedThemes, [good])
        }
    }

    // MARK: - App icon

    func testIconNames() {
        XCTAssertNil(AppIconChoice.violet.assetName)
        XCTAssertEqual(AppIconChoice.blue.assetName, "AppIconBlue")
        XCTAssertEqual(Set(AppIconChoice.allCases.map(\.assetName)).count, AppIconChoice.allCases.count)
    }
}
