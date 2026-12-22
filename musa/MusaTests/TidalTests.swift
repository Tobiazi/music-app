import XCTest
@testable import Musa

/// Tidal's answers read into Musa's models: order, missing and null parts,
/// durations, dates, lyrics and the play report's fields. Nothing here uses
/// the network or the Keychain.
final class TidalTests: XCTestCase {
    private func document(_ json: String) throws -> JSONAPIDocument {
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
        return JSONAPIDocument(try XCTUnwrap(object as? [String: Any]))
    }

    // MARK: - JSON:API

    func testListsFollowTheRelationshipOrderNotIncluded() throws {
        let page = try document("""
        {"data":[{"id":"2","type":"tracks"},{"id":"9","type":"videos"},{"id":"1","type":"tracks"},{"id":"2","type":"tracks"},{"id":"404","type":"tracks"}],
         "included":[{"id":"1","type":"tracks","attributes":{"title":"One"}},
                     {"id":"2","type":"tracks","attributes":{"title":"Two"}},
                     {"id":"9","type":"videos","attributes":{"title":"Video"}}],
         "links":{"self":"/x"}}
        """)
        let tracks = page.primaryResources(ofType: "tracks").compactMap { page.track($0.resource) }
        // The video and the track without details are left out. A track in the list twice stays twice.
        XCTAssertEqual(tracks.map(\.title), ["Two", "One", "Two"])
        XCTAssertNil(page.nextCursor)
    }

    func testCursorFromMetaAndFromTheNextLink() throws {
        XCTAssertEqual(try document(#"{"data":[],"links":{"next":"/a?page[cursor]=x","meta":{"nextCursor":"m"}}}"#).nextCursor, "m")
        XCTAssertEqual(try document(#"{"data":[],"links":{"next":"/a/b?countryCode=FI&page%5Bcursor%5D=q%2B1%3D"}}"#).nextCursor, "q+1=")
        XCTAssertNil(try document(#"{"data":[],"links":{"next":null,"meta":null}}"#).nextCursor)
        XCTAssertNil(try document(#"{"data":[]}"#).nextCursor)
    }

    func testMissingAndNullParts() throws {
        for json in ["{}", #"{"data":null}"#, #"{"data":[]}"#, #"{"data":null,"included":null,"links":null}"#] {
            XCTAssertTrue(try document(json).primary.isEmpty, json)
        }
        let page = try document("""
        {"data":{"id":"1","type":"tracks","attributes":{"title":"T","version":null,"isrc":null,"duration":null},
                 "relationships":{"artists":{"data":null},"albums":{}}}}
        """)
        let track = try XCTUnwrap(page.primary.first.flatMap { page.track($0) })
        XCTAssertEqual(track.displayTitle, "T")
        XCTAssertTrue(track.artists.isEmpty)
        XCTAssertNil(track.album)
        XCTAssertEqual(track.duration, 0)
        XCTAssertTrue(track.isStreamable)
        // The same id with another type is another resource.
        XCTAssertNil(page.album(page.primary[0]))
    }

    func testToOneRelationshipAndArtistOrder() throws {
        let page = try document("""
        {"data":{"id":"1","type":"tracks","attributes":{"title":"T"},"relationships":{
            "artists":{"data":[{"id":"b","type":"artists"},{"id":"a","type":"artists"}]},
            "lyrics":{"data":{"id":"l","type":"lyrics"}}}},
         "included":[{"id":"a","type":"artists","attributes":{"name":"A"}},
                     {"id":"b","type":"artists","attributes":{"name":"B"}},
                     {"id":"l","type":"lyrics","attributes":{"text":"words"}}]}
        """)
        XCTAssertEqual(page.track(page.primary[0])?.artistNames, "B, A")
        XCTAssertEqual(page.related(page.primary[0], "lyrics").count, 1)
    }

    func testVideoCoverIsNotTheStillCover() throws {
        let page = try document("""
        {"data":{"id":"1","type":"albums","attributes":{"title":"A","copyright":{"text":""}},"relationships":{
            "coverArt":{"data":[{"id":"v","type":"artworks"},{"id":"i","type":"artworks"}]}}},
         "included":[{"id":"v","type":"artworks","attributes":{"mediaType":"VIDEO","files":[{"href":"https://x/v.mp4","meta":{"width":1280}}]}},
                     {"id":"i","type":"artworks","attributes":{"mediaType":"IMAGE","files":[
                        {"href":"https://x/640","meta":{"width":640}},{"href":"https://x/80","meta":{"width":80}},{"href":"https://x/320","meta":{"width":320}}]}}]}
        """)
        let album = try XCTUnwrap(page.album(page.primary[0]))
        XCTAssertNil(album.copyright)
        XCTAssertEqual(album.cover?.url(width: 160)?.absoluteString, "https://x/320")
        XCTAssertEqual(album.cover?.url(width: 320)?.absoluteString, "https://x/320")
        XCTAssertEqual(album.cover?.url(width: 5000)?.absoluteString, "https://x/640")
        XCTAssertEqual(page.videoArtwork(of: page.primary[0], "coverArt")?.url(width: 1080)?.absoluteString, "https://x/v.mp4")
        XCTAssertNil(Artwork(files: []).url(width: 100))
    }

    /// NumberOfItems counts videos, which Musa doesn't list.
    func testTrackCountLeavesOutVideos() throws {
        let page = try document("""
        {"data":[{"id":"1","type":"albums","attributes":{"title":"A","numberOfItems":13,"numberOfTrackItems":12,"numberOfVideoItems":1}},
                 {"id":"2","type":"playlists","attributes":{"name":"P","numberOfItems":5,"numberOfTrackItems":3,"numberOfVideoItems":2}}]}
        """)
        XCTAssertEqual(page.album(page.primary[0])?.numberOfItems, 12)
        XCTAssertEqual(page.playlist(page.primary[1])?.numberOfItems, 3)
    }

    // MARK: - Durations and dates

    func testDurations() {
        let expected: [String: Double] = [
            "PT6M10S": 370, "PT1H2M3.5S": 3723.5, "PT30H": 108_000, "PT0S": 0, "PT45S": 45,
            "P30M5S": 1805, "": 0, "T": 0, "garbage": 0,
        ]
        for (text, seconds) in expected {
            XCTAssertEqual(TidalAPI.parseISODuration(text), seconds, accuracy: 0.0001, text)
        }
        XCTAssertEqual(TidalAPI.parseISODuration(nil), 0)
    }

    func testSubscriptionDates() throws {
        let expected = Date(timeIntervalSince1970: 1_765_353_600)
        for text in ["2025-12-10T08:00:00.000+0000", "2025-12-10T08:00:00+0000", "2025-12-10T10:00:00.000+0200", "2025-12-10T08:00:00Z"] {
            let date = try XCTUnwrap(TidalSubscription.date(text), text)
            XCTAssertEqual(date.timeIntervalSince(expected), 0, accuracy: 0.001, text)
        }
        XCTAssertNil(TidalSubscription.date("soon"))
        XCTAssertNil(TidalSubscription.date(nil))
        XCTAssertNil(TidalSubscription.date(5))
        XCTAssertEqual(TidalSubscription.readable("HI_RES_LOSSLESS"), "Hi res lossless")
        XCTAssertNil(TidalSubscription.readable(""))
    }

    // MARK: - Track details

    func testKeyNames() {
        func name(_ key: String?, _ scale: String?) -> String? {
            TrackDetails(id: "1", status: .complete, key: key, keyScale: scale).keyName
        }
        XCTAssertEqual(name("FSharp", "MINOR"), "F♯ minor")
        XCTAssertEqual(name("Eb", "MAJOR"), "E♭ major")
        XCTAssertEqual(name("B", nil), "B")
        XCTAssertNil(name(nil, "MINOR"))
    }

    /// Tidal's API lists UNKNOWN as a key and as a scale, and scales with underscores.
    func testUnknownKeyAndLongScaleNames() {
        XCTAssertNil(TrackDetails(id: "1", status: .complete, key: "UNKNOWN", keyScale: "UNKNOWN").keyName)
        XCTAssertEqual(TrackDetails(id: "1", status: .complete, key: "G", keyScale: "UNKNOWN").keyName, "G")
        XCTAssertEqual(TrackDetails(id: "1", status: .complete, key: "C", keyScale: "HARMONIC_MINOR").keyName, "C harmonic minor")
    }

    func testTempoAndStatusCoding() throws {
        XCTAssertEqual(TrackDetails(id: "1", status: .complete, bpm: 115.6).tempoText, "116 BPM")
        XCTAssertNil(TrackDetails(id: "1", status: .complete, bpm: 0).tempoText)
        let details = TrackDetails(id: "1", status: .notFound)
        let data = try JSONEncoder().encode(details)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["detailsStatus"] as? String, "not_found")
        XCTAssertEqual(try JSONDecoder().decode(TrackDetails.self, from: data), details)
    }

    // MARK: - Music videos and biographies

    func testVideoTitlesMatchTheTrack() {
        XCTAssertEqual(MusicVideo.normalized("Get Lucky (feat. Pharrell)"), MusicVideo.normalized("get lucky"))
        XCTAssertEqual(MusicVideo.normalized("Song (with Someone)"), MusicVideo.normalized("Song"))
        XCTAssertNotEqual(MusicVideo.normalized("Song - Live"), MusicVideo.normalized("Song"))
    }

    /// "(with" also cuts "(without ...)", so two different songs match.
    func testWithoutIsNotAGuestArtist() {
        XCTAssertNotEqual(MusicVideo.normalized("Stay (Without You)"), MusicVideo.normalized("Stay"))
    }

    func testBiographyMarkup() {
        let text = "[wimpLink artistId=\"1\"]Daft Punk[/wimpLink] &amp; friends<br/><br /><BR><br>End <i>now</i> "
        XCTAssertEqual(TidalCatalog.plainBiography(text), "Daft Punk & friends\n\nEnd now")
        XCTAssertEqual(TidalCatalog.plainBiography("<br/>"), "")
    }

    // MARK: - Lyrics

    func testLyricTagsAndCurrentLine() {
        let lyrics = Lyrics(lrc: "[offset:+500]\n[00:10.00][Chorus] la\n[00:10.00]second\n[bad\n[1:2:3]no", text: nil, provider: nil)
        XCTAssertEqual(lyrics.lines.map(\.text), ["[Chorus] la", "second"])
        XCTAssertNil(lyrics.lineIndex(at: 9.99))
        XCTAssertEqual(lyrics.lineIndex(at: 10), 1)
        let empty = Lyrics(lrc: nil, text: "words", provider: nil)
        XCTAssertFalse(empty.isSynced)
        XCTAssertNil(empty.lineIndex(at: 3))
    }

    // MARK: - Streams

    func testLoudness() throws {
        XCTAssertNil(Loudness().volume(useAlbum: true))
        XCTAssertEqual(try XCTUnwrap(Loudness(trackGain: -6).volume(useAlbum: false)), 0.5012, accuracy: 0.001)
        // Without an album value, the track's is used.
        XCTAssertEqual(try XCTUnwrap(Loudness(trackGain: -6).volume(useAlbum: true)), 0.5012, accuracy: 0.001)
        XCTAssertEqual(Loudness(trackGain: 9, trackPeak: 0).volume(useAlbum: false), 1)
        XCTAssertEqual(Loudness(trackGain: 0, trackPeak: 2).volume(useAlbum: false), 0.5)
        XCTAssertEqual(try XCTUnwrap(Loudness(trackGain: -90).volume(useAlbum: false)), 0.05, accuracy: 0.0001)
        XCTAssertNil(Loudness(trackGain: .nan).volume(useAlbum: false))
        let parsed = Loudness(manifest: ["trackAudioNormalizationData": ["replayGain": -7.5, "peakAmplitude": 1], "albumAudioNormalizationData": NSNull()])
        XCTAssertEqual(parsed, Loudness(trackGain: -7.5, trackPeak: 1))
    }

    func testStreamQualityNamesAndAge() throws {
        func stream(_ formats: [String], _ url: String) throws -> StreamInfo {
            StreamInfo(
                trackID: "1", url: try XCTUnwrap(URL(string: url)), requestedQuality: .hiRes, formats: formats,
                presentation: "FULL", previewReason: nil, hasDRM: false, fetchedAt: Date(timeIntervalSinceNow: -100)
            )
        }
        XCTAssertEqual(try stream(["AACLC", "FLAC_HIRES", "FLAC"], "https://x/a").tidalQuality, "HI_RES_LOSSLESS")
        XCTAssertEqual(try stream(["FLAC"], "https://x/a").tidalQuality, "LOSSLESS")
        XCTAssertEqual(try stream(["HEAACV1"], "https://x/a").tidalQuality, "LOW")
        XCTAssertEqual(try stream([], "https://x/a").formatLabel, "Unknown")
        XCTAssertGreaterThan(try stream([], "https://x/a").age, 99)
        XCTAssertEqual(try stream([], "file:///a.mp4").age, 0)
    }

    // MARK: - Login and reports

    func testLoginLinkGetsAScheme() throws {
        for link in ["link.tidal.com/ABCDE", "https://link.tidal.com/ABCDE"] {
            let json = #"{"deviceCode":"d","userCode":"ABCDE","verificationUriComplete":"\#(link)","expiresIn":300,"interval":2}"#
            let login = try JSONDecoder().decode(DeviceAuthorization.self, from: Data(json.utf8))
            XCTAssertEqual(login.loginURL?.absoluteString, "https://link.tidal.com/ABCDE")
        }
    }

    /// The field names of PlayLogEvent in Tidal's iOS SDK. Empty optionals are left out, as there.
    func testPlayReportFields() throws {
        let payload = PlayLogPayload(
            playbackSessionId: "s", startTimestamp: 1_765_353_600_000, startAssetPosition: 0, isPostPaywall: true,
            productType: "TRACK", requestedProductId: "1", actualProductId: "1", actualAssetPresentation: "FULL",
            actualAudioMode: "STEREO", actualQuality: "LOSSLESS", sourceType: nil, sourceId: nil,
            actions: [PlayLogAction(actionType: PlayLogAction.Kind.stop.rawValue, assetPosition: 3.5, timestamp: 2)],
            endTimestamp: 1_765_353_700_000, endAssetPosition: 100
        )
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), [
            "playbackSessionId", "startTimestamp", "startAssetPosition", "isPostPaywall", "productType",
            "requestedProductId", "actualProductId", "actualAssetPresentation", "actualAudioMode", "actualQuality",
            "actions", "endTimestamp", "endAssetPosition",
        ])
        XCTAssertEqual((object["startTimestamp"] as? NSNumber)?.uint64Value, 1_765_353_600_000)
        XCTAssertEqual((object["actions"] as? [[String: Any]])?.first?["actionType"] as? String, "PLAYBACK_STOP")
    }

    /// The values Tidal's API accepts for `sort`. They're also saved in UserDefaults.
    func testSortValues() {
        XCTAssertEqual(TrackSort.allCases.map(\.rawValue), ["-addedAt", "title", "artists.name", "albums.title", "duration"])
        XCTAssertEqual(AlbumSort.allCases.map(\.rawValue), ["-addedAt", "title", "artists.name", "-releaseDate"])
        XCTAssertEqual(ArtistSort.allCases.map(\.rawValue), ["-addedAt", "name"])
        XCTAssertEqual(PlaylistSort.allCases.map(\.rawValue), ["-addedAt", "-lastModifiedAt", "name"])
    }
}
