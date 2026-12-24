import UIKit
import XCTest
@testable import Musa

/// The upload format, the app log and its batches, the play history, the
/// recent albums, the disk cache and covers. No test needs a network, a
/// login or the Keychain.
@MainActor
final class StorageTests: XCTestCase {
    private let recentsKey = "home.recentContexts"
    private var savedRecents: Data?

    override func setUp() async throws {
        savedRecents = UserDefaults.standard.data(forKey: recentsKey)
        UserDefaults.standard.removeObject(forKey: recentsKey)
    }

    override func tearDown() async throws {
        if let savedRecents {
            UserDefaults.standard.set(savedRecents, forKey: recentsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: recentsKey)
        }
    }

    // MARK: - Helpers

    private func track(_ id: String, duration: Double = 200, album: AlbumRef? = nil) -> Track {
        Track(
            id: id, title: "Title \(id)", version: nil, artists: [ArtistRef(id: "1", name: "Artist")], album: album,
            duration: duration, isrc: nil, explicit: false, mediaTags: ["LOSSLESS"], isStreamable: true,
            trackNumber: 1, volumeNumber: 1
        )
    }

    private func stream(_ id: String) -> StreamInfo {
        StreamInfo(
            trackID: id, url: URL(fileURLWithPath: "/dev/null"), requestedQuality: .lossless, formats: ["FLAC"],
            presentation: "FULL", previewReason: nil, hasDRM: false, fetchedAt: Date()
        )
    }

    private func start(_ track: Track, context: PlayContext = .queue, playable: Bool = true, at date: Date = Date()) -> PlaybackStart {
        PlaybackStart(
            playID: UUID(), track: track, context: context, shuffle: false, repeatMode: .off,
            stream: playable ? stream(track.id) : nil, outputRoute: OutputRoute(type: "Speaker", name: "Speaker"),
            network: .wifi, startPosition: 0, startedAt: date
        )
    }

    /// Waits until the store has taken the events, which it reads in a task of its own.
    private func settle(until condition: () -> Bool) async throws {
        // Up to 5 s, as writes in the background can take long on a busy Mac.
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func upload(_ id: String = UUID().uuidString) -> PlayUpload {
        PlayUpload(
            id: id, startedAt: 1_781_500_000.25, endedAt: 1_781_500_190, msPlayed: 180_000, durationMs: 200_000,
            trackID: "11", isrc: nil, endReason: PlaybackEndReason.skippedPrevious.rawValue, source: "ios",
            device: "iPhone14,5", quality: "LOSSLESS", startPositionMs: 0, pausedMs: 10_000, shuffle: true,
            repeatMode: "one", outputRoute: "AirPods 🎧", network: "wifi", reportedToTidal: true,
            context: .init(type: "album", id: "22", name: "Ä"),
            events: [.init(t: 1.5, type: "pause"), .init(t: 2, type: "seek", to: 90)],
            track: .init(
                id: "11", title: "Title", version: nil, isrc: nil, durationMs: 200_000, explicit: false,
                trackNumber: 1, volumeNumber: nil, mediaTags: [],
                album: .init(id: "22", title: "Album", image: nil), artists: [.init(id: "1", name: "Artist")]
            )
        )
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Upload format

    func testAPlayHasTheKeysMusaStatsReads() throws {
        let json = try object(JSONEncoder().encode(["plays": [upload("ABCDEFGH-1")]]))
        let play = try XCTUnwrap((json["plays"] as? [[String: Any]])?.first)
        let keys: Set = [
            "id", "started_at", "ended_at", "ms_played", "duration_ms", "track_id", "end_reason", "source", "device",
            "quality", "start_position_ms", "paused_ms", "shuffle", "repeat_mode", "output_route", "network",
            "reported_to_tidal", "context", "events", "track",
        ]
        XCTAssertEqual(Set(play.keys), keys)
        XCTAssertEqual(play["end_reason"] as? String, "skipped_prev")
        let snapshot = try XCTUnwrap(play["track"] as? [String: Any])
        XCTAssertEqual(snapshot["duration_ms"] as? Int, 200_000)
        XCTAssertEqual(snapshot["id"] as? String, play["track_id"] as? String)
        // Not looked up: musa-stats keeps the genres it has.
        XCTAssertNil(snapshot["genres"])
        XCTAssertNil(snapshot["detailsStatus"])
    }

    func testDetailsGoIntoThePlay() throws {
        var play = upload()
        play.track.apply(TrackDetails(id: "11", status: .noGenres, bpm: 116, album: .init(id: "22", releaseDate: "2013-05-17")))
        let snapshot = try XCTUnwrap(try object(JSONEncoder().encode(play))["track"] as? [String: Any])
        XCTAssertEqual(snapshot["genres"] as? [String], [])
        XCTAssertEqual(snapshot["detailsStatus"] as? String, "no_genres")
        XCTAssertEqual(snapshot["bpm"] as? Double, 116)
        XCTAssertEqual((snapshot["album"] as? [String: Any])?["releaseDate"] as? String, "2013-05-17")
    }

    /// Plays that waited on the phone since Musa 0.4, before the details.
    func testAnOldWaitingPlayStillDecodes() throws {
        let data = try JSONEncoder().encode([upload("OLD-PLAY-1")])
        let stored = try JSONDecoder().decode([PlayUpload].self, from: data)
        XCTAssertEqual(stored.first?.id, "OLD-PLAY-1")
        XCTAssertNil(stored.first?.track.detailsStatus)
        XCTAssertNil(stored.first?.track.album?.releaseDate)
        XCTAssertEqual(stored.first?.events.last?.to, 90)
    }

    func testAnOldDownloadStillDecodes() throws {
        let item = DownloadedTrack(track: track("5"), fileName: "5.mp4", bytes: 10, formats: ["FLAC"], downloadedAt: Date(), isSingle: true)
        var json = try object(JSONEncoder().encode(item))
        json["loudness"] = nil
        let stored = try JSONDecoder().decode(DownloadedTrack.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(stored.id, "5")
        XCTAssertNil(stored.loudness)
    }

    func testAnUnreadableFileIsKept() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "pending-plays.json")
        try Data("not json".utf8).write(to: file)
        PlayRecorder.setAside(file)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(names.count, 1)
        let kept = try XCTUnwrap(names.first)
        XCTAssertTrue(kept.hasPrefix("pending-plays.bad-") && kept.hasSuffix(".json"), kept)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: kept)), Data("not json".utf8))
    }

    // MARK: - App log

    private func entries(_ ids: ClosedRange<Int>, spacing: Double = 1) -> [AppLog.Entry] {
        ids.map { AppLog.Entry(id: $0, date: Date(timeIntervalSince1970: 1_800_000_000 + Double($0) * spacing), category: .app, text: "\($0)", isError: false) }
    }

    /// Over many sends of a growing and trimmed log, every line reaches the
    /// server once and no file there gets shorter.
    func testEveryLogLineReachesTheServer() throws {
        let all = entries(1...3000, spacing: 97)
        var server: [String: [Int]] = [:]
        var batchStart = 0, batchName = "", sentThrough = 0, end = 0
        for step in 0..<2000 {
            end = min(end + step % 23, all.count)
            // Like AppLog, which keeps more lines than a batch holds.
            let log = Array(all[max(0, end - 160)..<end])
            guard let batch = LogUploader.nextBatch(log, batchStart: batchStart, batchName: batchName, sentThrough: sentThrough, size: 60) else {
                if end == all.count { break }
                continue
            }
            let ids = batch.entries.map(\.id)
            XCTAssertLessThanOrEqual(ids.count, 60)
            XCTAssertTrue(Set(server[batch.name] ?? []).isSubset(of: ids), "\(batch.name) lost lines")
            server[batch.name] = ids
            batchStart = batch.start
            batchName = batch.name
            sentThrough = try XCTUnwrap(ids.last)
        }
        XCTAssertEqual(server.values.flatMap { $0 }.sorted(), Array(1...3000))
    }

    func testAnExactlyFullBatchIsDone() throws {
        XCTAssertNil(LogUploader.nextBatch(entries(1...10), batchStart: 1, batchName: "applog-x", sentThrough: 10, size: 10))
        let next = try XCTUnwrap(LogUploader.nextBatch(entries(1...11), batchStart: 1, batchName: "applog-x", sentThrough: 10, size: 10))
        XCTAssertEqual(next.entries.map(\.id), [11])
        XCTAssertNotEqual(next.name, "applog-x")
    }

    func testLogFromManyThreadsKeepsOrder() async {
        let mark = UUID().uuidString
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<200 {
                group.addTask { AppLog.note(.app, "\(mark) \(index)\nsecond line") }
            }
        }
        let ids = AppLog.entries.map(\.id)
        XCTAssertEqual(ids, ids.sorted())
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(AppLog.entries.filter { $0.text.hasPrefix(mark) }.count, 200)
    }

    func testALogEntryIsOneLineInTheFile() throws {
        let entry = AppLog.Entry(id: 1, date: Date(timeIntervalSince1970: 1_800_000_000), category: .tidal, text: "a\nb \"c\" 🎧", isError: true)
        let data = try JSONEncoder().encode(entry)
        XCTAssertFalse(data.contains(0x0A))
        XCTAssertEqual(try JSONDecoder().decode(AppLog.Entry.self, from: data), entry)
        XCTAssertTrue(entry.line.contains("[Tidal reports] ERROR a"))
    }

    // MARK: - Play history

    func testHistoryIsNewestFirstAndSkipsFailedTracks() async throws {
        let hub = PlaybackEventHub()
        let history = PlayHistory(events: hub)
        let (a, b, c) = (UUID().uuidString, UUID().uuidString, UUID().uuidString)
        hub.send(.started(start(track(a))))
        hub.send(.started(start(track(b), playable: false)))
        hub.send(.started(start(track(c))))
        try await settle { history.items.first?.track.id == c }
        XCTAssertEqual(history.items.prefix(2).map(\.track.id), [c, a])
        XCTAssertLessThanOrEqual(history.items.count, 500)
    }

    func testAReplayAMomentLaterCountsOnce() async throws {
        let hub = PlaybackEventHub()
        let history = PlayHistory(events: hub)
        let id = UUID().uuidString, other = UUID().uuidString, now = Date()
        hub.send(.started(start(track(id), at: now)))
        hub.send(.started(start(track(id), at: now.addingTimeInterval(10))))
        hub.send(.started(start(track(other), at: now.addingTimeInterval(20))))
        try await settle { history.items.first?.track.id == other }
        XCTAssertEqual(history.items.filter { $0.track.id == id }.count, 1)
    }

    /// PlayHistory's comment says that repeat once
    /// counts once, but the 30 seconds run from the start of the first play,
    /// so the second play of any track longer than that gets its own row.
    func testRepeatOnceCountsOnceInTheHistory() async throws {
        let hub = PlaybackEventHub()
        let history = PlayHistory(events: hub)
        let id = UUID().uuidString, other = UUID().uuidString, now = Date()
        hub.send(.started(start(track(id, duration: 200), at: now)))
        hub.send(.started(start(track(id, duration: 200), at: now.addingTimeInterval(200))))
        hub.send(.started(start(track(other), at: now.addingTimeInterval(400))))
        try await settle { history.items.first?.track.id == other }
        XCTAssertEqual(history.items.filter { $0.track.id == id }.count, 1)
    }

    /// A history file of its own with one play, saved the way every version does.
    private func savedHistory(_ id: String, at date: Date) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        try JSONEncoder().encode([PlayedTrack(id: UUID(), track: track(id), context: .queue, playedAt: date)]).write(to: file)
        return file
    }

    /// The play starts before the saved plays are read, and must wait for them.
    func testAReplayRightAfterLaunchFindsTheSavedPlay() async throws {
        let now = Date()
        let file = try savedHistory("a", at: now.addingTimeInterval(-20))
        defer { try? FileManager.default.removeItem(at: file) }
        let hub = PlaybackEventHub()
        let history = PlayHistory(events: hub, file: file)
        XCTAssertFalse(history.isLoaded)
        hub.send(.started(start(track("a"), at: now)))
        hub.send(.started(start(track("b"), at: now.addingTimeInterval(200))))
        try await settle { history.items.first?.track.id == "b" }
        XCTAssertEqual(history.items.map(\.track.id), ["b", "a"])
        XCTAssertTrue(history.isLoaded)
    }

    func testClearingWhileTheHistoryLoadsLeavesItEmpty() async throws {
        let file = try savedHistory("a", at: Date())
        defer { try? FileManager.default.removeItem(at: file) }
        let history = PlayHistory(events: PlaybackEventHub(), file: file)
        history.clear()
        try await settle { history.isLoaded }
        XCTAssertTrue(history.isLoaded)
        XCTAssertTrue(history.items.isEmpty)
        func isEmptyOnDisk() -> Bool {
            (try? JSONDecoder().decode([PlayedTrack].self, from: Data(contentsOf: file)))?.isEmpty == true
        }
        try await settle { isEmptyOnDisk() }
        XCTAssertTrue(isEmptyOnDisk())
    }

    func testAnEmptyHistoryLoads() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        let history = PlayHistory(events: PlaybackEventHub(), file: file)
        try await settle { history.isLoaded }
        XCTAssertTrue(history.isLoaded)
        XCTAssertTrue(history.items.isEmpty)
    }

    // MARK: - Reports to Tidal

    private func logEntry(_ title: String) -> TidalPlayReporter.LogEntry {
        TidalPlayReporter.LogEntry(id: UUID(), date: Date(timeIntervalSince1970: 1_800_000_000), trackTitle: title, artistName: "Artist", outcome: "Sent")
    }

    func testTheOldReportLogMovesToItsFile() throws {
        let suite = "musa.test.\(UUID().uuidString)"
        let old = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer {
            old.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file)
        }
        XCTAssertEqual(TidalPlayReporter.readLog(file, old: old)?.count, 0)
        old.set(try JSONEncoder().encode([logEntry("a"), logEntry("b")]), forKey: "report.log")
        XCTAssertEqual(TidalPlayReporter.readLog(file, old: old)?.map(\.trackTitle), ["a", "b"])
        XCTAssertNil(old.data(forKey: "report.log"))
        // From the file from now on.
        XCTAssertEqual(TidalPlayReporter.readLog(file, old: old)?.map(\.trackTitle), ["a", "b"])
    }

    func testAReportMadeWhileTheLogLoadsComesFirst() async throws {
        let settings = AppSettings()
        let reported = settings.reportPlays
        // Nothing is sent, but the log says so.
        settings.reportPlays = false
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        try JSONEncoder().encode([logEntry("old")]).write(to: file)
        defer {
            settings.reportPlays = reported
            try? FileManager.default.removeItem(at: file)
        }
        let hub = PlaybackEventHub()
        let reporter = TidalPlayReporter(auth: TidalAuth(), settings: settings, events: hub, logFile: file)
        let play = start(track("new"))
        hub.send(.started(play))
        hub.send(.ended(PlaybackEnd(
            playID: play.playID, track: play.track, reason: .finished, endPosition: 200, listenedSeconds: 200, pausedSeconds: 0,
            firstAudioAt: play.startedAt, endedAt: Date(), errorMessage: nil
        )))
        try await settle { reporter.log.count == 2 }
        XCTAssertEqual(reporter.log.map(\.trackTitle), ["Title new", "old"])
        func onDisk() -> [String] {
            ((try? JSONDecoder().decode([TidalPlayReporter.LogEntry].self, from: Data(contentsOf: file))) ?? []).map(\.trackTitle)
        }
        try await settle { onDisk().count == 2 }
        XCTAssertEqual(onDisk(), ["Title new", "old"])
        reporter.clearLog()
        try await settle { onDisk().isEmpty }
        XCTAssertEqual(onDisk(), [])
    }

    /// Reports that waited when Musa was updated are still sent.
    func testReportsSavedByAnOlderVersionStillWait() throws {
        let key = "report.pending"
        let defaults = UserDefaults.standard
        let before = defaults.data(forKey: key)
        defer { defaults.set(before, forKey: key) }
        let saved = """
        [{"id":"11111111-1111-1111-1111-111111111111","eventUUID":"22222222-2222-2222-2222-222222222222","createdAt":800000000.5,
          "trackTitle":"Title","artistName":"Artist","userID":1,
          "payload":{"playbackSessionId":"P","startTimestamp":1,"startAssetPosition":0,"isPostPaywall":true,"productType":"TRACK",
                     "requestedProductId":"5","actualProductId":"5","actualAssetPresentation":"FULL","actualAudioMode":"STEREO",
                     "actualQuality":"LOSSLESS","actions":[{"actionType":"PLAYBACK_STOP","assetPosition":3.5,"timestamp":2}],
                     "endTimestamp":3,"endAssetPosition":180}}]
        """
        defaults.set(Data(saved.utf8), forKey: key)
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        let reporter = TidalPlayReporter(auth: TidalAuth(), settings: AppSettings(), events: PlaybackEventHub(), logFile: file)
        XCTAssertEqual(reporter.pendingCount, 1)
    }

    // MARK: - The position in the current track

    func testTheOldPositionMovesToItsOwnFile() throws {
        let names = (0..<2).map { _ in "musa.test.\(UUID().uuidString)" }
        let old = try XCTUnwrap(UserDefaults(suiteName: names[0]))
        let new = try XCTUnwrap(UserDefaults(suiteName: names[1]))
        defer {
            old.removePersistentDomain(forName: names[0])
            new.removePersistentDomain(forName: names[1])
        }
        let entry = UUID(), other = UUID()
        old.set(61.5, forKey: "player.position")
        old.set(entry.uuidString, forKey: "player.positionEntry")
        var saved = SavedPosition(defaults: new)
        XCTAssertEqual(saved.seconds(in: entry), 0)
        saved.moveOld(from: old)
        XCTAssertEqual(saved.seconds(in: entry), 61.5)
        XCTAssertEqual(saved.seconds(in: other), 0)
        XCTAssertNil(old.string(forKey: "player.positionEntry"))

        saved.save(12, entry: other)
        saved.save(17, entry: other)
        XCTAssertEqual(SavedPosition(defaults: new).seconds(in: other), 17)
        XCTAssertEqual(saved.seconds(in: entry), 0)
        // An old value that turns up later, as after going back a version,
        // doesn't replace the new one.
        old.set(entry.uuidString, forKey: "player.positionEntry")
        saved.moveOld(from: old)
        XCTAssertEqual(saved.seconds(in: other), 17)
        saved.clear()
        XCTAssertEqual(saved.seconds(in: other), 0)
    }

    // MARK: - Recent albums and playlists

    func testRecentsKeepOneOfEachAndItsCover() async throws {
        let hub = PlaybackEventHub()
        let recents = RecentContexts(events: hub)
        let cover = Artwork(files: [ImageFile(width: 320, url: URL(fileURLWithPath: "/cover.jpg"))])
        hub.send(.started(start(track("1"), context: PlayContext(kind: .album, id: "a", name: "A", cover: cover))))
        hub.send(.started(start(track("2"), context: PlayContext(kind: .playlist, id: "a", name: "P"))))
        hub.send(.started(start(track("3"), context: .search)))
        hub.send(.started(start(track("4"), context: PlayContext(kind: .album, id: "a", name: "A"))))
        try await settle { recents.items.count == 2 && recents.items.first?.kind == .album }
        XCTAssertEqual(recents.items.map(\.id), ["album/a", "playlist/a"])
        XCTAssertEqual(recents.items.first?.cover, cover)
        // The next launch reads the same list.
        let next = RecentContexts(events: PlaybackEventHub())
        XCTAssertEqual(next.items.map(\.id), ["album/a", "playlist/a"])
        XCTAssertEqual(next.items.first?.cover, cover)
    }

    func testRecentsStopAt24() async throws {
        let hub = PlaybackEventHub()
        let recents = RecentContexts(events: hub)
        for index in 0..<40 {
            hub.send(.started(start(track("1"), context: PlayContext(kind: .album, id: "\(index)", name: nil))))
        }
        try await settle { recents.items.first?.itemID == "39" }
        XCTAssertEqual(recents.items.map(\.itemID), (16..<40).reversed().map { "\($0)" })
        XCTAssertEqual(recents.items.first?.name, "Album")
    }

    // MARK: - Disk cache and covers

    func testDiskCacheSavesLoadsAndRemoves() throws {
        let key = "test/\(UUID().uuidString) ä"
        XCTAssertNil(DiskCache.load([String].self, key: key))
        DiskCache.save(["a", "ö"], key: key)
        XCTAssertEqual(DiskCache.load([String].self, key: key), ["a", "ö"])
        // Another type, as after an update that changed the format.
        XCTAssertNil(DiskCache.load([Int].self, key: key))
        DiskCache.remove(key: key)
        XCTAssertNil(DiskCache.load([String].self, key: key))
        DiskCache.remove(key: key)
    }

    func testFolderSizeCountsSubfolders() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        XCTAssertEqual(DiskCache.size(of: folder), 0)
        let inner = folder.appending(path: "inner", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(repeating: 1, count: 100_000).write(to: inner.appending(path: "a"))
        XCTAssertGreaterThanOrEqual(DiskCache.size(of: folder), 100_000)
    }

    func testCoverFilesDiffer() throws {
        let first = try XCTUnwrap(URL(string: "https://covers.invalid/a/160x160.jpg"))
        let second = try XCTUnwrap(URL(string: "https://covers.invalid/a/640x640.jpg"))
        XCTAssertEqual(ImageStore.localFile(for: first), ImageStore.localFile(for: first))
        XCTAssertNotEqual(ImageStore.localFile(for: first), ImageStore.localFile(for: second))
        XCTAssertEqual(ImageStore.localFile(for: first).lastPathComponent.count, 44)
    }
}
