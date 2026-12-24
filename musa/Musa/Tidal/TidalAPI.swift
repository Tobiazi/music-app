import Foundation

/// Stream quality. Each level asks Tidal for every format up to that level,
/// and Tidal answers with the best one the track has.
enum StreamQuality: String, CaseIterable, Identifiable, Codable {
    case high
    case lossless
    case hiRes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .high: "AAC 320"
        case .lossless: "Lossless"
        case .hiRes: "Hi-res"
        }
    }

    var formats: [String] {
        switch self {
        case .high: ["HEAACV1", "AACLC"]
        case .lossless: ["HEAACV1", "AACLC", "FLAC"]
        case .hiRes: ["HEAACV1", "AACLC", "FLAC", "FLAC_HIRES"]
        }
    }
}

/// ReplayGain values from the manifest, in decibels, and the loudest sample
/// as a fraction of full scale. Tidal gives them for the track and its album.
struct Loudness: Codable, Hashable {
    var trackGain: Double?
    var trackPeak: Double?
    var albumGain: Double?
    var albumPeak: Double?

    init(trackGain: Double? = nil, trackPeak: Double? = nil, albumGain: Double? = nil, albumPeak: Double? = nil) {
        self.trackGain = trackGain
        self.trackPeak = trackPeak
        self.albumGain = albumGain
        self.albumPeak = albumPeak
    }

    init(manifest attributes: [String: Any]) {
        let track = attributes["trackAudioNormalizationData"] as? [String: Any]
        let album = attributes["albumAudioNormalizationData"] as? [String: Any]
        trackGain = (track?["replayGain"] as? NSNumber)?.doubleValue
        trackPeak = (track?["peakAmplitude"] as? NSNumber)?.doubleValue
        albumGain = (album?["replayGain"] as? NSNumber)?.doubleValue
        albumPeak = (album?["peakAmplitude"] as? NSNumber)?.doubleValue
    }

    /// The player volume, 0 to 1, that brings the track to the ReplayGain
    /// level. AVPlayer can't play louder than 1, so quiet tracks stay as they
    /// are. The peak keeps a loud track from clipping. Nil without values.
    func volume(useAlbum: Bool) -> Float? {
        let gain = useAlbum ? (albumGain ?? trackGain) : (trackGain ?? albumGain)
        let peak = useAlbum ? (albumPeak ?? trackPeak) : (trackPeak ?? albumPeak)
        guard let gain, gain.isFinite else { return nil }
        var linear = pow(10, gain / 20)
        if let peak, peak > 0 { linear = min(linear, 1 / peak) }
        return Float(min(max(linear, 0.05), 1))
    }
}

/// One playable stream from trackManifests. Tidal signs the playlist and
/// segment URLs with tokens that expire one hour after the fetch.
struct StreamInfo {
    let trackID: String
    let url: URL
    let requestedQuality: StreamQuality
    let formats: [String]
    let presentation: String
    let previewReason: String?
    let hasDRM: Bool
    let fetchedAt: Date
    var loudness = Loudness()

    /// Short label for the format badge.
    var formatLabel: String {
        if formats.contains("FLAC_HIRES") { return "Hi-res FLAC" }
        if formats.contains("FLAC") { return "FLAC" }
        if formats.contains("AACLC") { return "AAC 320" }
        if formats.contains("HEAACV1") { return "HE-AAC 96" }
        return formats.first ?? "Unknown"
    }

    /// The quality name that Tidal's own player reports, mapped from the formats
    /// the same way as the SDK's PlaybackInfoFetcher.
    var tidalQuality: String {
        if formats.contains("FLAC_HIRES") { return "HI_RES_LOSSLESS" }
        if formats.contains("FLAC") { return "LOSSLESS" }
        if formats.contains("AACLC") { return "HIGH" }
        if formats.contains("HEAACV1") { return "LOW" }
        return "HIGH"
    }

    /// A downloaded file never expires, so its age is always 0.
    var age: TimeInterval { url.isFileURL ? 0 : Date().timeIntervalSince(fetchedAt) }

    var isDownloaded: Bool { url.isFileURL }
}

/// Calls to openapi.tidal.com/v2, the API that Tidal's own SDKs use.
enum TidalAPI {
    static let base = URL(string: "https://openapi.tidal.com/v2")!

    /// Asks for an HLS playlist with HTTPS URLs, which AVPlayer opens directly.
    /// `usage` is PLAYBACK for streaming and DOWNLOAD for saving the file.
    static func stream(id: String, quality: StreamQuality, token: String, usage: String = "PLAYBACK") async throws -> StreamInfo {
        var query: [(String, String)] = [
            ("manifestType", "HLS"),
            ("uriScheme", "HTTPS"),
            ("usage", usage),
            ("adaptive", "false"),
        ]
        query += quality.formats.map { ("formats", $0) }
        let json = try await get("trackManifests/\(id)", token: token, query: query)
        guard let attributes = (json["data"] as? [String: Any])?["attributes"] as? [String: Any],
              let uri = attributes["uri"] as? String,
              let url = URL(string: uri)
        else { throw TidalError.unexpected("The manifest response has no playlist URL.") }

        return StreamInfo(
            trackID: id,
            url: url,
            requestedQuality: quality,
            formats: (attributes["formats"] as? [String]) ?? [],
            presentation: (attributes["trackPresentation"] as? String) ?? "unknown",
            previewReason: attributes["previewReason"] as? String,
            hasDRM: attributes["drmData"] != nil && !(attributes["drmData"] is NSNull),
            fetchedAt: Date(),
            loudness: Loudness(manifest: attributes)
        )
    }

    /// Called with a token Tidal refused with 401, so the next request
    /// fetches a new one. Tidal can revoke a token before it expires.
    static var tokenRefused: (@Sendable (String) -> Void)?

    /// Sends a request, waiting and trying again up to twice when Tidal
    /// answers 429 (rate limited), for as long as Retry-After says.
    private static func perform(_ request: URLRequest, token: String) async throws -> (Data, Int) {
        var attempt = 0
        while true {
            attempt += 1
            let (data, response) = try await URLSession.uncached.loggedData(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 429, attempt < 3 {
                let asked = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 0
                try await Task.sleep(for: .seconds(min(max(asked, Double(attempt)), 30)))
                continue
            }
            if status == 401 { tokenRefused?(token) }
            return (data, status)
        }
    }

    /// A write request (POST, PATCH or DELETE) with an optional JSON:API body.
    /// Returns the response JSON, or an empty object for an empty response.
    @discardableResult
    static func send(
        _ method: String,
        _ path: String,
        token: String,
        query: [(String, String)] = [],
        body: [String: Any]? = nil
    ) async throws -> [String: Any] {
        guard var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw TidalError.unexpected("Bad path \(path)")
        }
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw TidalError.unexpected("Bad path \(path)") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.api+json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/vnd.api+json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, status) = try await perform(request, token: token)
        guard (200..<300).contains(status) else { throw TidalError.http(status, String(decoding: data, as: UTF8.self)) }
        if data.isEmpty { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// GETs a v2 path and returns the JSON object.
    static func get(_ path: String, token: String, query: [(String, String)]) async throws -> [String: Any] {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        // URLComponents leaves "+" as is, and servers read it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        // Saved track lists are in DiskCache, not URLCache.
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.api+json", forHTTPHeaderField: "Accept")

        let (data, status) = try await perform(request, token: token)
        guard status == 200 else { throw TidalError.http(status, String(decoding: data, as: UTF8.self)) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TidalError.unexpected("Tidal returned something other than a JSON object.")
        }
        return json
    }

    /// GETs a v2 path and makes something of the answer in the background,
    /// where the answer is parsed too.
    static func get<T>(
        _ path: String, token: String, query: [(String, String)], read: @Sendable (JSONAPIDocument) throws -> T
    ) async throws -> T {
        try read(JSONAPIDocument(try await get(path, token: token, query: query)))
    }

    /// GETs a path on the older api.tidal.com/v1, which still has data that
    /// v2 lacks, such as the subscription. Uses the same token.
    static func getV1(_ path: String, token: String, query: [(String, String)]) async throws -> [String: Any] {
        var components = URLComponents(string: "https://api.tidal.com/v1/\(path)")!
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, status) = try await perform(request, token: token)
        guard status == 200 else { throw TidalError.http(status, String(decoding: data, as: UTF8.self)) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TidalError.unexpected("Tidal returned something other than a JSON object.")
        }
        return json
    }

    /// Parses ISO 8601 durations such as "PT6M10S" or "PT1H2M3.5S" into seconds.
    static func parseISODuration(_ text: String?) -> Double {
        guard let text, let timePart = text.split(separator: "T").last else { return 0 }
        var total = 0.0
        var number = ""
        for character in timePart {
            if character.isNumber || character == "." {
                number.append(character)
                continue
            }
            let value = Double(number) ?? 0
            switch character {
            case "H": total += value * 3600
            case "M": total += value * 60
            case "S": total += value
            default: break
            }
            number = ""
        }
        return total
    }
}
