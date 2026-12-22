import SwiftUI
import UIKit

/// Settings, Appearance: themes, colours, text, covers, and links to the
/// choices for Now Playing, Home and the app icon.
struct AppearanceSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var scheme
    @State private var savesTheme = false
    @State private var themeName = ""
    /// The first theme in view. Kept here because the rows are made anew when
    /// a page colour is turned on or off, which scrolled the themes back.
    @State private var firstTheme: String?

    var body: some View {
        @Bindable var settings = settings
        MusaForm {
            themeSection
            accentSection
            pageSection

            Section {
                Picker("Font", selection: $settings.font) {
                    ForEach(AppFont.allCases) { Text($0.title).tag($0) }
                }
                Picker("Cover corners", selection: $settings.coverCorners) {
                    ForEach(CoverCorners.allCases) { Text($0.title).tag($0) }
                }
                Picker("Track rows", selection: $settings.trackRowSize) {
                    ForEach(TrackRowSize.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Text and covers")
            } footer: {
                Text("iOS draws the small titles at the top of some pages in its own font.")
            }

            Section {
                NavigationLink("Now Playing") { NowPlayingSettingsView() }
                NavigationLink("Home") { HomeSettingsView() }
                NavigationLink("App icon") { AppIconSettingsView() }
            }

            Section {
                Toggle("Spin the mini player cover", isOn: $settings.spinsMiniCover)
                Toggle("Names under the tabs", isOn: $settings.showsTabNames)
                Picker("Haptics when changing tabs", selection: $settings.tabHaptics) {
                    ForEach(TabHaptics.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Mini player and tabs")
            } footer: {
                Text("The mini player's cover can turn like a CD while music plays. Haptics: Once taps when the tab changes. Twice taps when your finger reaches the other tab or swipes onto the other page, and again when the page settles.")
            }
        }
        .navigationTitle("Appearance")
        .alert("Save as a theme", isPresented: $savesTheme) {
            TextField("Name", text: $themeName)
            Button("Save") {
                let name = themeName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { withAnimation { settings.saveTheme(named: name) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Keeps the colours, mode, font and cover corners you use now. A theme of yours with the same name is replaced.")
        }
    }

    // MARK: - Sections

    private var themeSection: some View {
        let current = settings.currentTheme
        return Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(MusaTheme.builtIn) { theme in
                        themeButton(theme, isSelected: current?.id == theme.id)
                    }
                    ForEach(settings.savedThemes) { theme in
                        themeButton(theme, isSelected: current?.id == theme.id)
                            .contextMenu {
                                Button("Delete theme", systemImage: "trash", role: .destructive) {
                                    withAnimation { settings.deleteTheme(id: theme.id) }
                                }
                            }
                            .accessibilityAction(named: "Delete theme") { settings.deleteTheme(id: theme.id) }
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, 12)
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollPosition(id: $firstTheme, anchor: .leading)
            .listRowInsets(EdgeInsets())
            if current == nil {
                Button("Save as a theme") {
                    themeName = ""
                    savesTheme = true
                }
            }
        } header: {
            Text("Theme")
        } footer: {
            Text("A theme sets the colours, the mode, the font and the cover corners. Change any of them below and save the result as your own theme. Touch and hold your own theme to delete it.")
        }
    }

    /// The phone's own mode, for themes that follow it. The page's
    /// `colorScheme` is Musa's, which a dark theme has changed.
    private var phoneScheme: ColorScheme {
        UIScreen.main.traitCollection.userInterfaceStyle == .dark ? .dark : .light
    }

    private func themeButton(_ theme: MusaTheme, isSelected: Bool) -> some View {
        Button {
            withAnimation { settings.themeValues = theme.values }
        } label: {
            ThemeCard(theme: theme, scheme: theme.values.mode.colorScheme ?? phoneScheme, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var accentSection: some View {
        Section {
            SwatchGrid(items: AccentTheme.allCases, selection: settings.theme, title: \.title) { theme in
                accentSwatch(theme)
            } select: { theme in
                withAnimation { settings.theme = theme }
            }
            if settings.theme == .custom {
                ColorPicker("Your accent colour", selection: colorBinding(\.customAccent), supportsOpacity: false)
            }
        } header: {
            Text("Accent colour")
        } footer: {
            Text("The colour of buttons, the playing track and artist names. \"From cover art\" takes it from the track that plays.")
        }
    }

    private func accentSwatch(_ theme: AccentTheme) -> Swatch {
        switch theme {
        case .artwork: Swatch(fill: AnyShapeStyle(Swatch.rainbow), symbol: "photo")
        case .custom: Swatch(fill: AnyShapeStyle(settings.customAccent.color), symbol: "eyedropper")
        default: Swatch(fill: AnyShapeStyle(theme.color ?? AccentTheme.fallback))
        }
    }

    private var pageSection: some View {
        @Bindable var settings = settings
        return Section {
            SwatchGrid(items: PageTheme.allCases, selection: settings.pageTheme, title: \.title) { page in
                pageSwatch(page)
            } select: { page in
                withAnimation { settings.pageTheme = page }
            }
            if settings.pageTheme == .custom {
                ColorPicker("Your page colour", selection: colorBinding(\.customPage), supportsOpacity: false)
            }
            Picker("Mode", selection: $settings.appearance) {
                ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Cover colours behind pages", isOn: $settings.tintsFromArtwork)
        } header: {
            Text("Page colour")
        } footer: {
            Text("Musa darkens your own colour and the cover's colour in dark mode and lightens them in light mode, so text stays easy to read. With cover colours on, album, playlist and artist pages and the Home tiles take their colour from their own cover.")
        }
    }

    private func pageSwatch(_ page: PageTheme) -> Swatch {
        switch page {
        case .artwork:
            Swatch(fill: AnyShapeStyle(Swatch.rainbow), symbol: "photo")
        case .custom:
            Swatch(fill: AnyShapeStyle(MusaPalette(seed: settings.customPage).page(scheme)), symbol: "eyedropper", symbolColor: .primary)
        default:
            Swatch(fill: AnyShapeStyle((page.palette ?? .system).page(scheme)))
        }
    }

    private func colorBinding(_ keyPath: ReferenceWritableKeyPath<AppSettings, RGBColor>) -> Binding<Color> {
        let settings = settings
        return Binding(
            get: { settings[keyPath: keyPath].color },
            set: { settings[keyPath: keyPath] = RGBColor(UIColor($0)) }
        )
    }
}

// MARK: - Swatches and theme cards

/// A round sample of a colour.
private struct Swatch: View {
    let fill: AnyShapeStyle
    var symbol: String?
    var symbolColor: Color = .white

    static let rainbow = AngularGradient(
        colors: [.purple, .blue, .teal, .green, .orange, .pink, .purple], center: .center
    )

    var body: some View {
        Circle()
            .fill(fill)
            // Keeps a page colour visible on a card of about the same colour.
            .overlay { Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1) }
            .overlay {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(symbolColor)
                }
            }
    }
}

/// Swatches with their names. A ring marks the chosen one.
private struct SwatchGrid<Item: Identifiable & Equatable>: View {
    let items: [Item]
    let selection: Item
    let title: KeyPath<Item, String>
    let swatch: (Item) -> Swatch
    let select: (Item) -> Void

    private let columns = [GridItem(.adaptive(minimum: 64), spacing: 16, alignment: .top)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(items) { item in
                button(item, isSelected: item == selection)
            }
        }
        .padding(.vertical, 8)
    }

    private func button(_ item: Item, isSelected: Bool) -> some View {
        Button {
            select(item)
        } label: {
            VStack(spacing: 6) {
                swatch(item)
                    .frame(width: 44, height: 44)
                    .overlay {
                        if isSelected {
                            Circle().strokeBorder(.primary, lineWidth: 3).padding(-5)
                        }
                    }
                    .padding(5)
                Text(item[keyPath: title])
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item[keyPath: title])
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A small drawing of a page in a theme's colours, font and corners.
private struct ThemeCard: View {
    let theme: MusaTheme
    /// The theme's own mode, or the phone's when it follows the system.
    let scheme: ColorScheme
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 8) {
            page
                .frame(width: 96, height: 128)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay {
                    RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.2), lineWidth: 1)
                }
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 20).strokeBorder(.primary, lineWidth: 3).padding(-5)
                    }
                }
                .padding(5)
            Text(theme.name)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: 106)
        }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Aa")
                .font(.system(size: 22, weight: .bold, design: theme.values.font.design ?? .default))
                .foregroundStyle(text)
            row(accent, titleWidth: 38)
            row(AnyShapeStyle(text.opacity(0.35)), titleWidth: 30)
            Spacer(minLength: 0)
            Capsule().fill(accent).frame(height: 12)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(background)
    }

    /// A track row: a cover and a title. The first one is the playing track.
    private func row(_ title: AnyShapeStyle, titleWidth: CGFloat) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: theme.values.corners.radius(size: 48) / 2)
                .fill(palette.card(scheme))
                .frame(width: 22, height: 22)
            Capsule().fill(title).frame(width: titleWidth, height: 6)
        }
    }

    private var text: Color { scheme == .dark ? .white : .black }

    private var palette: MusaPalette {
        if let own = theme.values.customPage { return MusaPalette(seed: own) }
        return theme.values.page.palette ?? .system
    }

    private var accent: AnyShapeStyle {
        if let own = theme.values.customAccent { return AnyShapeStyle(own.color) }
        switch theme.values.accent {
        case .artwork: return AnyShapeStyle(Self.coverColors)
        // Monochrome is black or white, by this card's mode, not the app's.
        case .mono: return AnyShapeStyle(text)
        default: return AnyShapeStyle(theme.values.accent.color ?? AccentTheme.fallback)
        }
    }

    private var background: AnyShapeStyle {
        guard theme.values.page == .artwork else { return AnyShapeStyle(palette.page(scheme)) }
        let colors = [RGBColor(0x6A2C91), RGBColor(0x1D5FC4)].map { MusaPalette(seed: $0).card(scheme) }
        return AnyShapeStyle(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    private static let coverColors = LinearGradient(colors: [.pink, .orange, .teal], startPoint: .leading, endPoint: .trailing)
}

// MARK: - Now Playing

private struct NowPlayingSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        MusaForm {
            Section {
                Picker("Background", selection: $settings.nowPlayingBackdrop) {
                    ForEach(NowPlayingBackdrop.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Time bar in the accent colour", isOn: $settings.tintsScrubber)
                Toggle("Format, tempo and key", isOn: $settings.showsTrackBadges)
            } footer: {
                Text("Now Playing is always dark. The page colour is its dark version, and black for the standard page colour.")
            }

            Section {
                Picker("Text size", selection: $settings.lyricsTextSize) {
                    ForEach(LyricsTextSize.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Centre the lines", isOn: $settings.centersLyrics)
                Text("This is a line of lyrics")
                    .font(.system(size: settings.lyricsTextSize.points, weight: .bold))
                    .multilineTextAlignment(settings.centersLyrics ? .center : .leading)
                    .frame(maxWidth: .infinity, alignment: settings.centersLyrics ? .center : .leading)
                    .accessibilityHidden(true)
            } header: {
                Text("Lyrics")
            } footer: {
                Text("Lyrics on the lock screen have their own settings, under Lock screen.")
            }
        }
        .navigationTitle("Now Playing")
    }
}

// MARK: - Home

/// Which parts of Home show, and in what order.
private struct HomeSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        MusaForm {
            Section {
                ForEach(settings.homeSections) { section in
                    Toggle(section.title, isOn: isShown(section))
                }
                .onMove { settings.homeSections.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                Text("Sections")
            } footer: {
                Text("Tap Edit and drag the handles to change the order. A section without anything in it doesn't show.")
            }

            Section {
                Toggle("Your name in the greeting", isOn: $settings.greetsByName)
            }
        }
        .navigationTitle("Home")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
        }
    }

    private func isShown(_ section: HomeSection) -> Binding<Bool> {
        let settings = settings
        return Binding(
            get: { !settings.hiddenHomeSections.contains(section) },
            set: { shows in
                if shows {
                    settings.hiddenHomeSections.remove(section)
                } else {
                    settings.hiddenHomeSections.insert(section)
                }
            }
        )
    }
}

// MARK: - App icon

/// The icons in the asset catalog. scripts/make_icons.py draws all but the
/// first, and has the same colours.
enum AppIconChoice: String, CaseIterable, Identifiable {
    case violet, blue, teal, green, orange, red, pink, black, light

    var id: String { rawValue }

    var title: String { self == .violet ? "Musa violet" : rawValue.capitalized }

    /// The icon's name in the asset catalog. Nil is the main icon.
    var assetName: String? { self == .violet ? nil : "AppIcon" + rawValue.capitalized }

    /// The background's top, its bottom, and the bars.
    var colors: (top: RGBColor, bottom: RGBColor, bars: RGBColor) {
        switch self {
        case .violet: (RGBColor(0x1C1846), RGBColor(0x61219F), RGBColor(0xF5F0FF))
        case .blue: (RGBColor(0x0B1A3A), RGBColor(0x1D5FC4), RGBColor(0xF0F5FF))
        case .teal: (RGBColor(0x06262C), RGBColor(0x12858A), RGBColor(0xEDFCFC))
        case .green: (RGBColor(0x0A2415), RGBColor(0x1E8A45), RGBColor(0xEFFCF2))
        case .orange: (RGBColor(0x3A1408), RGBColor(0xD9701C), RGBColor(0xFFF6EC))
        case .red: (RGBColor(0x330A10), RGBColor(0xC22D3A), RGBColor(0xFFF0F0))
        case .pink: (RGBColor(0x33102B), RGBColor(0xD0478F), RGBColor(0xFFF0F8))
        case .black: (RGBColor(0x000000), RGBColor(0x1C1C1E), RGBColor(0xF2F2F7))
        case .light: (RGBColor(0xFFFFFF), RGBColor(0xE6DEFA), RGBColor(0x5E209B))
        }
    }
}

private struct AppIconSettingsView: View {
    @State private var current: AppIconChoice = .violet
    @State private var error: String?

    private let columns = [GridItem(.adaptive(minimum: 84), spacing: 16)]

    var body: some View {
        MusaForm {
            Section {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(AppIconChoice.allCases) { icon in
                        button(icon)
                    }
                }
                .padding(.vertical, 8)
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            } footer: {
                Text("iOS shows a message each time the icon changes.")
            }
        }
        .navigationTitle("App icon")
        .onAppear {
            let name = UIApplication.shared.alternateIconName
            current = AppIconChoice.allCases.first { $0.assetName == name } ?? .violet
        }
    }

    private func button(_ icon: AppIconChoice) -> some View {
        Button {
            Task { await choose(icon) }
        } label: {
            VStack(spacing: 8) {
                AppIconPreview(icon: icon)
                    .frame(width: 64, height: 64)
                    .overlay {
                        if current == icon {
                            RoundedRectangle(cornerRadius: 19).strokeBorder(.primary, lineWidth: 3).padding(-5)
                        }
                    }
                    .padding(5)
                Text(icon.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(icon.title)
        .accessibilityAddTraits(current == icon ? .isSelected : [])
    }

    private func choose(_ icon: AppIconChoice) async {
        guard icon != current else { return }
        do {
            try await UIApplication.shared.setAlternateIconName(icon.assetName)
            current = icon
            error = nil
        } catch {
            self.error = "iOS didn't change the icon: \(error.localizedDescription)"
        }
    }
}

/// The icon drawn small. An app can't load its own icons from the asset catalog.
private struct AppIconPreview: View {
    let icon: AppIconChoice

    /// The bars' heights, as parts of the icon's side.
    private let bars: [CGFloat] = [0.165, 0.302, 0.438, 0.247, 0.356, 0.192]

    var body: some View {
        let colors = icon.colors
        GeometryReader { proxy in
            let side = proxy.size.width
            HStack(spacing: side * 0.038) {
                ForEach(bars.indices, id: \.self) { index in
                    Capsule()
                        .fill(colors.bars.color)
                        .frame(width: side * 0.091, height: side * bars[index])
                }
            }
            .frame(width: side, height: side)
        }
        .background(LinearGradient(colors: [colors.top.color, colors.bottom.color], startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}
