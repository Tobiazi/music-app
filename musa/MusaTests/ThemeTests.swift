import SwiftUI
import XCTest
@testable import Musa

/// Themes: colours that survive saving, text that can be read on every page
/// colour, and settings from an older or newer Musa.
final class ThemeTests: XCTestCase {
    func testColorsAsHex() {
        XCTAssertEqual(RGBColor(0x9A4A24).hex, "#9A4A24")
        XCTAssertEqual(RGBColor(hex: "#9a4a24"), RGBColor(0x9A4A24))
        XCTAssertEqual(RGBColor(hex: "00000A"), RGBColor(red: 0, green: 0, blue: 10))
        for text in ["", "#FFF", "#GGGGGG", "+12345", "#1234567"] {
            XCTAssertNil(RGBColor(hex: text), text)
        }
    }

    /// A colour from the colour picker has to be the same after a restart,
    /// or a saved theme no longer counts as the one in use.
    func testColorSurvivesUIColor() {
        for value in [0x000000, 0xFFFFFF, 0x9A4A24, 0x010203, 0xA378FF] {
            XCTAssertEqual(RGBColor(RGBColor(value).uiColor), RGBColor(value))
        }
    }

    func testTextIsReadableOnEveryPageColor() {
        let seeds = [0x000000, 0xFFFFFF, 0xFF0000, 0x00FF00, 0x0000FF, 0xFFFF00, 0x00FFFF, 0x808080, 0x1B1240]
        let palettes = PageTheme.allCases.compactMap(\.palette) + seeds.map { MusaPalette(seed: RGBColor($0)) }
        let white = RGBColor(0xFFFFFF), black = RGBColor(0x000000)
        for palette in palettes {
            XCTAssertGreaterThan(palette.darkPage.contrast(with: white), 7, palette.darkPage.hex)
            XCTAssertGreaterThan(palette.darkCard.contrast(with: white), 7, palette.darkCard.hex)
            XCTAssertGreaterThan(palette.lightPage.contrast(with: black), 7, palette.lightPage.hex)
            XCTAssertGreaterThan(palette.lightCard.contrast(with: black), 7, palette.lightCard.hex)
        }
    }

    func testBuiltInThemesDiffer() {
        let themes = MusaTheme.builtIn
        XCTAssertEqual(Set(themes.map(\.id)).count, themes.count)
        XCTAssertEqual(Set(themes.map(\.values)).count, themes.count)
        for theme in themes {
            XCTAssertEqual(theme.values.customAccent != nil, theme.values.accent == .custom, theme.name)
            XCTAssertEqual(theme.values.customPage != nil, theme.values.page == .custom, theme.name)
        }
    }

    func testThemesSurviveSaving() throws {
        let themes = MusaTheme.builtIn
        let data = try JSONEncoder().encode(themes)
        XCTAssertEqual(try JSONDecoder().decode([MusaTheme].self, from: data), themes)
    }

    func testHomeSectionOrder() {
        XCTAssertEqual(HomeSection.order(from: nil), HomeSection.allCases)
        XCTAssertEqual(
            HomeSection.order(from: ["artists", "gone", "recent", "artists"]),
            [.artists, .recent, .mixes, .madeForYou, .likedAlbums]
        )
    }

    /// Choosing a theme makes it the current one, and changing a colour
    /// after that doesn't.
    @MainActor
    func testChoosingAndSavingAThemeInSettings() {
        let settings = AppSettings()
        let before = settings.themeValues
        let accent = settings.customAccent, page = settings.customPage
        defer {
            settings.themeValues = before
            settings.customAccent = accent
            settings.customPage = page
        }
        for theme in MusaTheme.builtIn {
            settings.themeValues = theme.values
            XCTAssertEqual(settings.currentTheme?.id, theme.id)
        }

        settings.pageTheme = .custom
        settings.customPage = RGBColor(0x123456)
        XCTAssertNil(settings.currentTheme)
        let name = "Test \(UUID().uuidString)"
        settings.saveTheme(named: name)
        XCTAssertEqual(settings.currentTheme?.name, name)
        XCTAssertEqual(AppSettings().currentTheme?.name, name)
        settings.saveTheme(named: name)
        XCTAssertEqual(settings.savedThemes.filter { $0.name == name }.count, 1)
        if let id = settings.currentTheme?.id { settings.deleteTheme(id: id) }
        XCTAssertNil(settings.currentTheme)
    }

    /// Every alternate icon has to be in the app, or iOS refuses to switch.
    @MainActor
    func testAlternateIconsAreInTheApp() {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let alternates = icons?["CFBundleAlternateIcons"] as? [String: Any]
        let names = Set((alternates ?? [:]).keys)
        XCTAssertEqual(names, Set(AppIconChoice.allCases.compactMap(\.assetName)))
    }
}
