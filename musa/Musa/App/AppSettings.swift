import Foundation
import Observation

/// The per-artist reporting setting. An artist set to always or never ignores the overall switch.
enum ArtistReportSetting: String, Codable, CaseIterable, Identifiable {
    case followOverall
    case always
    case never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .followOverall: "Same as in Settings"
        case .always: "Always report"
        case .never: "Never report"
        }
    }
}

/// Where play reports go. The SDK's player uses the first one unless a
/// feature flag switches it to the second.
enum ReportEndpoint: String, Codable, CaseIterable, Identifiable {
    case legacy
    case eventProducer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .legacy: "et.tidal.com/api/events"
        case .eventProducer: "ec.tidal.com/api/event-batch"
        }
    }
}

/// How the lock screen shows the line being sung.
enum LockScreenLyricsStyle: String, CaseIterable, Identifiable {
    case off
    /// The line replaces the artist names under the title.
    case line
    /// The line is drawn in a `LyricArtworkStyle` as the lock screen's
    /// artwork, on one colour from the cover.
    case artwork

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .line: "In place of the artist"
        case .artwork: "As the cover"
        }
    }
}

/// How much of the song one lyric clip on the lock screen holds. Each new
/// clip stands still for a moment while the lock screen loads it, so a
/// longer clip stands still less often.
enum LockScreenClipLength: String, CaseIterable, Identifiable {
    case quarter, half, minute, song

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quarter: "15 seconds"
        case .half: "30 seconds"
        case .minute: "1 minute"
        case .song: "Whole song"
        }
    }

    /// How many 15 second parts one clip joins at most.
    var parts: Int {
        switch self {
        case .quarter: 1
        case .half: 2
        case .minute: 4
        case .song: 1000
        }
    }
}

/// How still lyric pictures change from one line to the next.
enum StillAnimation: String, CaseIterable, Identifiable {
    /// The new picture at once.
    case none
    /// A few pictures between the old and new line, sent quickly one after
    /// another, so iOS's own short cross-fade blends them.
    case burst

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "One picture"
        case .burst: "In-between pictures"
        }
    }
}

/// The haptic tap when changing tabs.
enum TabHaptics: String, CaseIterable, Identifiable {
    case off
    /// One tap when the tab changes.
    case once
    /// A tap when the finger reaches the other tab or swipes onto the other
    /// page, and another when the page settles.
    case twice

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .once: "Once"
        case .twice: "Twice"
        }
    }
}

/// Evening out the loudness of tracks with Tidal's ReplayGain values.
enum VolumeLevelling: String, CaseIterable, Identifiable {
    case off
    /// The album's value while playing an album, so its quiet and loud
    /// tracks keep their difference. The track's own value otherwise.
    case automatic
    case track

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .automatic: "Automatic"
        case .track: "Every track"
        }
    }
}

/// User settings, stored in UserDefaults.
/// A saved theme, or nil for one this version can't read, so one of those
/// doesn't hide the others.
private struct ReadableTheme: Decodable {
    let theme: MusaTheme?
    init(from decoder: Decoder) throws { theme = try? MusaTheme(from: decoder) }
}

@MainActor
@Observable
final class AppSettings {
    var wifiQuality: StreamQuality {
        didSet { defaults.set(wifiQuality.rawValue, forKey: Keys.wifiQuality) }
    }

    var cellularQuality: StreamQuality {
        didSet { defaults.set(cellularQuality.rawValue, forKey: Keys.cellularQuality) }
    }

    /// The overall "Report plays to Tidal" switch.
    var reportPlays: Bool {
        didSet { defaults.set(reportPlays, forKey: Keys.reportPlays) }
    }

    var reportEndpoint: ReportEndpoint {
        didSet { defaults.set(reportEndpoint.rawValue, forKey: Keys.reportEndpoint) }
    }

    var theme: AccentTheme {
        didSet { defaults.set(theme.rawValue, forKey: Keys.theme) }
    }

    var appearance: AppearanceMode {
        didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) }
    }

    /// The accent colour when `theme` is `.custom`.
    var customAccent: RGBColor {
        didSet { defaults.set(customAccent.hex, forKey: Keys.customAccent) }
    }

    /// The colour behind the pages.
    var pageTheme: PageTheme {
        didSet { defaults.set(pageTheme.rawValue, forKey: Keys.pageTheme) }
    }

    /// The page colour when `pageTheme` is `.custom`.
    var customPage: RGBColor {
        didSet { defaults.set(customPage.hex, forKey: Keys.customPage) }
    }

    var font: AppFont {
        didSet { defaults.set(font.rawValue, forKey: Keys.font) }
    }

    var coverCorners: CoverCorners {
        didSet { defaults.set(coverCorners.rawValue, forKey: Keys.coverCorners) }
    }

    var trackRowSize: TrackRowSize {
        didSet { defaults.set(trackRowSize.rawValue, forKey: Keys.trackRowSize) }
    }

    /// Themes the user saved, oldest first.
    private(set) var savedThemes: [MusaTheme] {
        didSet {
            if let data = try? JSONEncoder().encode(savedThemes) { defaults.set(data, forKey: Keys.savedThemes) }
        }
    }

    var nowPlayingBackdrop: NowPlayingBackdrop {
        didSet { defaults.set(nowPlayingBackdrop.rawValue, forKey: Keys.nowPlayingBackdrop) }
    }

    /// Now Playing's time bar in the accent colour rather than white.
    var tintsScrubber: Bool {
        didSet { defaults.set(tintsScrubber, forKey: Keys.tintsScrubber) }
    }

    /// The format, tempo and key under Now Playing's buttons.
    var showsTrackBadges: Bool {
        didSet { defaults.set(showsTrackBadges, forKey: Keys.showsTrackBadges) }
    }

    /// The size of the lyrics in Now Playing.
    var lyricsTextSize: LyricsTextSize {
        didSet { defaults.set(lyricsTextSize.rawValue, forKey: Keys.lyricsTextSize) }
    }

    var centersLyrics: Bool {
        didSet { defaults.set(centersLyrics, forKey: Keys.centersLyrics) }
    }

    /// Every part of Home in the order it shows, hidden ones too.
    var homeSections: [HomeSection] {
        didSet { defaults.set(homeSections.map(\.rawValue), forKey: Keys.homeSections) }
    }

    var hiddenHomeSections: Set<HomeSection> {
        didSet { defaults.set(hiddenHomeSections.map(\.rawValue).sorted(), forKey: Keys.hiddenHomeSections) }
    }

    /// The name from the Tidal account in Home's greeting.
    var greetsByName: Bool {
        didSet { defaults.set(greetsByName, forKey: Keys.greetsByName) }
    }

    /// Names under the tab bar's icons.
    var showsTabNames: Bool {
        didSet { defaults.set(showsTabNames, forKey: Keys.showsTabNames) }
    }

    /// Tints detail pages and Home tiles with colours from the cover art.
    var tintsFromArtwork: Bool {
        didSet { defaults.set(tintsFromArtwork, forKey: Keys.tintsFromArtwork) }
    }

    /// The mini player's round cover turns like a CD while music plays.
    var spinsMiniCover: Bool {
        didSet { defaults.set(spinsMiniCover, forKey: Keys.spinsMiniCover) }
    }

    var tabHaptics: TabHaptics {
        didSet { defaults.set(tabHaptics.rawValue, forKey: Keys.tabHaptics) }
    }

    /// The quality of downloaded tracks.
    var downloadQuality: StreamQuality {
        didSet { defaults.set(downloadQuality.rawValue, forKey: Keys.downloadQuality) }
    }

    /// Off keeps downloads waiting until the phone is on Wi-Fi.
    var downloadsOnMobileData: Bool {
        didSet { defaults.set(downloadsOnMobileData, forKey: Keys.downloadsOnMobileData) }
    }

    var lockScreenLyrics: LockScreenLyricsStyle {
        didSet { defaults.set(lockScreenLyrics.rawValue, forKey: Keys.lockScreenLyrics) }
    }

    /// What moves on the lock screen when no lyric clip shows.
    var lockScreenMotion: LockScreenMotion {
        didSet { defaults.set(lockScreenMotion.rawValue, forKey: Keys.lockScreenMotion) }
    }

    /// The line being sung in a Live Activity on the lock screen and in the
    /// Dynamic Island.
    var lyricsLiveActivity: Bool {
        didSet { defaults.set(lyricsLiveActivity, forKey: Keys.lyricsLiveActivity) }
    }

    /// How the lyric artwork looks, when `lockScreenLyrics` is `.artwork`.
    var lyricArtworkStyle: LyricArtworkStyle {
        didSet { defaults.set(lyricArtworkStyle.rawValue, forKey: Keys.lyricArtworkStyle) }
    }

    /// How big the lyric artwork's text is, 1 being each style's own size.
    var lyricTextScale: Double {
        didSet { defaults.set(lyricTextScale, forKey: Keys.lyricTextScale); NotificationCenter.default.post(name: .lyricClipSettingsChanged, object: nil) }
    }

    static let lyricTextScaleRange: ClosedRange<Double> = 0.6...1.6

    /// How one lyric line gives way to the next, on the lyric artwork and
    /// in the Live Activity.
    var lyricTransition: LyricTransition {
        didSet { defaults.set(lyricTransition.rawValue, forKey: Keys.lyricTransition); NotificationCenter.default.post(name: .lyricClipSettingsChanged, object: nil) }
    }

    /// How long a line takes to give way to the next, in seconds.
    var lyricTransitionSeconds: Double {
        didSet { defaults.set(lyricTransitionSeconds, forKey: Keys.lyricTransitionSeconds); NotificationCenter.default.post(name: .lyricClipSettingsChanged, object: nil) }
    }

    struct TransitionSpeed: Hashable {
        var title: String
        var seconds: Double
    }

    /// How many megabytes of made lock screen clips to keep, so songs
    /// played before have theirs at once.
    var lockScreenCacheMB: Int {
        didSet {
            defaults.set(lockScreenCacheMB, forKey: Keys.lockScreenCacheMB)
            Task { await LockArtStore.shared.trimNow() }
        }
    }

    static let lockScreenCacheSizes = [300, 1000, 2000, 5000]

    /// The lyric styles that downloaded songs' lyric clips are made in
    /// ahead, so they move at once, also offline. Empty makes none.
    var downloadLyricStyles: Set<LyricArtworkStyle> {
        didSet { defaults.set(downloadLyricStyles.map(\.rawValue).sorted(), forKey: Keys.downloadLyricStyles); NotificationCenter.default.post(name: .lyricClipSettingsChanged, object: nil) }
    }

    /// How much of the song one lock screen lyric clip holds.
    var lockScreenClipLength: LockScreenClipLength {
        didSet { defaults.set(lockScreenClipLength.rawValue, forKey: Keys.lockScreenClipLength) }
    }

    /// Seconds between handing the lock screen a clip and it starting to
    /// play, on top of the time Musa measures. Clips are handed over this
    /// much early.
    var lockScreenDelay: Double {
        didSet { defaults.set(lockScreenDelay, forKey: Keys.lockScreenDelay) }
    }

    var liveActivityKaraoke: LyricKaraoke {
        didSet { defaults.set(liveActivityKaraoke.rawValue, forKey: Keys.liveActivityKaraoke) }
    }

    /// A bar in the Live Activity that follows the song.
    var liveActivityProgress: Bool {
        didSet { defaults.set(liveActivityProgress, forKey: Keys.liveActivityProgress) }
    }

    static let lyricTransitionSpeeds = [
        TransitionSpeed(title: "Quick", seconds: 0.25),
        TransitionSpeed(title: "Normal", seconds: 0.4),
        TransitionSpeed(title: "Slow", seconds: 0.6),
    ]

    /// Seconds that the end of one track overlaps the start of the next. 0 is off.
    var crossfadeSeconds: Int {
        didSet { defaults.set(crossfadeSeconds, forKey: Keys.crossfadeSeconds) }
    }

    /// Crossfades between tracks of the same album too. Off keeps albums gapless.
    var crossfadeWithinAlbums: Bool {
        didSet { defaults.set(crossfadeWithinAlbums, forKey: Keys.crossfadeWithinAlbums) }
    }

    /// When the queue runs out, similar tracks keep playing.
    var autoplay: Bool {
        didSet { defaults.set(autoplay, forKey: Keys.autoplay) }
    }

    var volumeLevelling: VolumeLevelling {
        didSet { defaults.set(volumeLevelling.rawValue, forKey: Keys.volumeLevelling) }
    }

    /// Artists with an override, keyed by Tidal artist id. Artists that follow
    /// the overall switch aren't stored.
    private(set) var artistOverrides: [String: StoredOverride] {
        didSet { saveOverrides() }
    }

    struct StoredOverride: Codable, Hashable {
        var name: String
        var setting: ArtistReportSetting
    }

    @ObservationIgnored private let defaults = UserDefaults.standard

    private enum Keys {
        static let wifiQuality = "quality.wifi"
        static let cellularQuality = "quality.cellular"
        static let reportPlays = "report.enabled"
        static let reportEndpoint = "report.endpoint"
        static let artistOverrides = "report.artistOverrides"
        static let theme = "appearance.theme"
        static let appearance = "appearance.mode"
        static let customAccent = "appearance.customAccent"
        static let pageTheme = "appearance.page"
        static let customPage = "appearance.customPage"
        static let font = "appearance.font"
        static let coverCorners = "appearance.coverCorners"
        static let trackRowSize = "appearance.trackRowSize"
        static let savedThemes = "appearance.savedThemes"
        static let showsTabNames = "appearance.showsTabNames"
        static let nowPlayingBackdrop = "nowPlaying.backdrop"
        static let tintsScrubber = "nowPlaying.tintsScrubber"
        static let showsTrackBadges = "nowPlaying.showsTrackBadges"
        static let lyricsTextSize = "nowPlaying.lyricsTextSize"
        static let centersLyrics = "nowPlaying.centersLyrics"
        static let homeSections = "home.sections"
        static let hiddenHomeSections = "home.hiddenSections"
        static let greetsByName = "home.greetsByName"
        static let tintsFromArtwork = "appearance.tintsFromArtwork"
        static let lockScreenLyrics = "lyrics.lockScreenStyle"
        static let lyricArtworkStyle = "lyrics.artworkStyle"
        static let lyricTextScale = "lyrics.textScale"
        static let lyricTransition = "lyrics.transition"
        static let lyricTransitionSeconds = "lyrics.transitionSeconds"
        static let lockScreenCacheMB = LockArtStore.limitKey
        static let lockScreenDelay = "lockScreen.delay"
        static let lockScreenClipLength = "lockScreen.clipLength"
        static let downloadLyricStyles = "lockScreen.downloadStyles"
        static let liveActivityKaraoke = "liveActivity.karaoke"
        static let liveActivityProgress = "liveActivity.progress"
        static let lockScreenMotion = "lockScreen.motion"
        static let lyricsLiveActivity = "lyrics.liveActivity"
        static let downloadQuality = "downloads.quality"
        static let tabHaptics = "haptics.tabs"
        static let spinsMiniCover = "appearance.spinsMiniCover"
        static let downloadsOnMobileData = "downloads.mobileData"
        static let crossfadeSeconds = "playback.crossfadeSeconds"
        static let crossfadeWithinAlbums = "playback.crossfadeWithinAlbums"
        static let autoplay = "playback.autoplay"
        static let volumeLevelling = "playback.volumeLevelling"
    }

    init() {
        let defaults = UserDefaults.standard
        wifiQuality = defaults.string(forKey: Keys.wifiQuality).flatMap { StreamQuality(rawValue: $0) } ?? .lossless
        cellularQuality = defaults.string(forKey: Keys.cellularQuality).flatMap { StreamQuality(rawValue: $0) } ?? .high
        reportPlays = defaults.bool(forKey: Keys.reportPlays)
        reportEndpoint = defaults.string(forKey: Keys.reportEndpoint).flatMap { ReportEndpoint(rawValue: $0) } ?? .legacy
        theme = defaults.string(forKey: Keys.theme).flatMap { AccentTheme(rawValue: $0) } ?? .violet
        appearance = defaults.string(forKey: Keys.appearance).flatMap { AppearanceMode(rawValue: $0) } ?? .dark
        customAccent = defaults.string(forKey: Keys.customAccent).flatMap { RGBColor(hex: $0) } ?? RGBColor(0xA378FF)
        pageTheme = defaults.string(forKey: Keys.pageTheme).flatMap { PageTheme(rawValue: $0) } ?? .standard
        customPage = defaults.string(forKey: Keys.customPage).flatMap { RGBColor(hex: $0) } ?? RGBColor(0x1B1240)
        font = defaults.string(forKey: Keys.font).flatMap { AppFont(rawValue: $0) } ?? .standard
        coverCorners = defaults.string(forKey: Keys.coverCorners).flatMap { CoverCorners(rawValue: $0) } ?? .standard
        trackRowSize = defaults.string(forKey: Keys.trackRowSize).flatMap { TrackRowSize(rawValue: $0) } ?? .standard
        savedThemes = defaults.data(forKey: Keys.savedThemes)
            .flatMap { try? JSONDecoder().decode([ReadableTheme].self, from: $0) }?.compactMap(\.theme) ?? []
        nowPlayingBackdrop = defaults.string(forKey: Keys.nowPlayingBackdrop).flatMap { NowPlayingBackdrop(rawValue: $0) } ?? .blur
        tintsScrubber = defaults.bool(forKey: Keys.tintsScrubber)
        showsTrackBadges = defaults.object(forKey: Keys.showsTrackBadges) as? Bool ?? true
        lyricsTextSize = defaults.string(forKey: Keys.lyricsTextSize).flatMap { LyricsTextSize(rawValue: $0) } ?? .standard
        centersLyrics = defaults.bool(forKey: Keys.centersLyrics)
        homeSections = HomeSection.order(from: defaults.stringArray(forKey: Keys.homeSections))
        hiddenHomeSections = Set((defaults.stringArray(forKey: Keys.hiddenHomeSections) ?? []).compactMap { HomeSection(rawValue: $0) })
        greetsByName = defaults.object(forKey: Keys.greetsByName) as? Bool ?? true
        showsTabNames = defaults.bool(forKey: Keys.showsTabNames)
        tintsFromArtwork = defaults.object(forKey: Keys.tintsFromArtwork) as? Bool ?? true
        spinsMiniCover = defaults.bool(forKey: Keys.spinsMiniCover)
        tabHaptics = defaults.string(forKey: Keys.tabHaptics).flatMap(TabHaptics.init) ?? .once
        downloadQuality = defaults.string(forKey: Keys.downloadQuality).flatMap { StreamQuality(rawValue: $0) } ?? .lossless
        downloadsOnMobileData = defaults.bool(forKey: Keys.downloadsOnMobileData)
        // Off until chosen in Settings. The on and off switch of 0.4 is ignored.
        lockScreenLyrics = defaults.string(forKey: Keys.lockScreenLyrics).flatMap(LockScreenLyricsStyle.init) ?? .off
        lyricArtworkStyle = defaults.string(forKey: Keys.lyricArtworkStyle).flatMap(LyricArtworkStyle.init) ?? .gradient
        let storedScale = defaults.object(forKey: Keys.lyricTextScale) as? Double ?? 1
        lyricTextScale = min(max(storedScale, Self.lyricTextScaleRange.lowerBound), Self.lyricTextScaleRange.upperBound)
        lyricTransition = defaults.string(forKey: Keys.lyricTransition).flatMap(LyricTransition.init) ?? .rise
        let storedSeconds = defaults.object(forKey: Keys.lyricTransitionSeconds) as? Double ?? 0.4
        lyricTransitionSeconds = min(max(storedSeconds, 0.1), 1)
        lockScreenCacheMB = defaults.object(forKey: Keys.lockScreenCacheMB) as? Int ?? 1000
        if let stored = defaults.stringArray(forKey: Keys.downloadLyricStyles) {
            downloadLyricStyles = Set(stored.compactMap(LyricArtworkStyle.init))
        } else {
            // The style in use the first time, saved so it stays when the
            // lyrics style changes later.
            let style = defaults.string(forKey: Keys.lyricArtworkStyle).flatMap(LyricArtworkStyle.init) ?? .gradient
            downloadLyricStyles = [style]
            defaults.set([style.rawValue], forKey: Keys.downloadLyricStyles)
        }
        lockScreenClipLength = defaults.string(forKey: Keys.lockScreenClipLength).flatMap(LockScreenClipLength.init) ?? .song
        lockScreenDelay = min(max(defaults.object(forKey: Keys.lockScreenDelay) as? Double ?? 0, 0), 2)
        liveActivityKaraoke = defaults.string(forKey: Keys.liveActivityKaraoke).flatMap(LyricKaraoke.init) ?? .fill
        liveActivityProgress = defaults.object(forKey: Keys.liveActivityProgress) as? Bool ?? true
        lockScreenMotion = defaults.string(forKey: Keys.lockScreenMotion).flatMap(LockScreenMotion.init) ?? .albumCovers
        lyricsLiveActivity = defaults.bool(forKey: Keys.lyricsLiveActivity)
        crossfadeSeconds = min(max(defaults.integer(forKey: Keys.crossfadeSeconds), 0), 12)
        crossfadeWithinAlbums = defaults.bool(forKey: Keys.crossfadeWithinAlbums)
        autoplay = defaults.object(forKey: Keys.autoplay) as? Bool ?? true
        volumeLevelling = defaults.string(forKey: Keys.volumeLevelling).flatMap(VolumeLevelling.init) ?? .automatic
        if let data = defaults.data(forKey: Keys.artistOverrides),
           let stored = try? JSONDecoder().decode([String: StoredOverride].self, from: data) {
            artistOverrides = stored
        } else {
            artistOverrides = [:]
        }
    }

    func quality(cellular: Bool) -> StreamQuality {
        cellular ? cellularQuality : wifiQuality
    }

    // MARK: - Themes

    /// The settings a theme sets, as they are now.
    var themeValues: ThemeValues {
        get {
            ThemeValues(
                accent: theme,
                customAccent: theme == .custom ? customAccent : nil,
                page: pageTheme,
                customPage: pageTheme == .custom ? customPage : nil,
                mode: appearance,
                font: font,
                corners: coverCorners
            )
        }
        set {
            if let color = newValue.customAccent { customAccent = color }
            if let color = newValue.customPage { customPage = color }
            theme = newValue.accent
            pageTheme = newValue.page
            appearance = newValue.mode
            font = newValue.font
            coverCorners = newValue.corners
        }
    }

    /// The theme whose settings are all in use. Nil after changing one of them.
    var currentTheme: MusaTheme? {
        let values = themeValues
        return (MusaTheme.builtIn + savedThemes).first { $0.values == values }
    }

    /// Keeps the settings in use as a theme. A saved theme with the same
    /// name is replaced.
    func saveTheme(named name: String) {
        if let index = savedThemes.firstIndex(where: { $0.name == name }) {
            savedThemes[index].values = themeValues
        } else {
            savedThemes.append(MusaTheme(id: UUID().uuidString, name: name, values: themeValues))
        }
    }

    func deleteTheme(id: String) {
        savedThemes.removeAll { $0.id == id }
    }

    // MARK: - Reporting to Tidal

    func reportSetting(for artistID: String) -> ArtistReportSetting {
        artistOverrides[artistID]?.setting ?? .followOverall
    }

    func setReportSetting(_ setting: ArtistReportSetting, for artist: ArtistRef) {
        if setting == .followOverall {
            artistOverrides[artist.id] = nil
        } else {
            artistOverrides[artist.id] = StoredOverride(name: artist.name, setting: setting)
        }
    }

    func removeOverride(artistID: String) {
        artistOverrides[artistID] = nil
    }

    /// Decides whether a play of this track is reported to Tidal. The first
    /// listed artist's setting decides. Without an override, the overall switch decides.
    func shouldReport(_ track: Track) -> Bool {
        guard let artist = track.artists.first else { return reportPlays }
        switch reportSetting(for: artist.id) {
        case .always: return true
        case .never: return false
        case .followOverall: return reportPlays
        }
    }

    private func saveOverrides() {
        if let data = try? JSONEncoder().encode(artistOverrides) {
            defaults.set(data, forKey: Keys.artistOverrides)
        }
    }
}
