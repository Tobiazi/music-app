import Foundation

/// Stream quality. Each level asks Tidal for every format up to that level,
/// and Tidal answers with the best one the track has.
enum StreamQuality: String, CaseIterable, Identifiable {
    case high = "AAC 320"
    case lossless = "Lossless"
    case hiRes = "Hi-res"

    var id: String { rawValue }

    var formats: [String] {
        switch self {
        case .high: ["HEAACV1", "AACLC"]
        case .lossless: ["HEAACV1", "AACLC", "FLAC"]
        case .hiRes: ["HEAACV1", "AACLC", "FLAC", "FLAC_HIRES"]
        }
    }
}

struct TrackInfo {
    let id: String
    let title: String
    let version: String?
    let artists: [String]
    let album: String?
    let coverURL: URL?
    let duration: Double
    let isrc: String?

    var displayTitle: String {
        guard let version, !version.isEmpty else { return title }
        return "\(title) (\(version))"
    }
}

struct StreamInfo {
    let url: URL
    let formats: [String]
    let presentation: String
    let previewReason: String?
    let hasDRM: Bool
}

/// Calls to openapi.tidal.com/v2, the API that Tidal's own SDKs use.
enum TidalAPI {
    private static let base = URL(string: "https://openapi.tidal.com/v2")!

    static func track(id: String, token: String, countryCode: String) async throws -> TrackInfo {
        let json = try await get("tracks/\(id)", token: token, query: [
            ("countryCode", countryCode),
            ("include", "artists,albums,albums.coverArt"),
        ])
        guard let data = json["data"] as? [String: Any],
              let attributes = data["attributes"] as? [String: Any],
              let title = attributes["title"] as? String
        else { throw TidalError.unexpected("Unexpected track response.") }

        let included = (json["included"] as? [[String: Any]]) ?? []
        func resource(_ type: String, _ id: String) -> [String: Any]? {
            included.first { $0["type"] as? String == type && $0["id"] as? String == id }
        }
        func relatedIDs(_ object: [String: Any], _ name: String) -> [String] {
            let relationships = object["relationships"] as? [String: Any]
            let related = relationships?[name] as? [String: Any]
            return ((related?["data"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
        }

        // The relationship lists artists in credit order. The included list has no order.
        let artists = relatedIDs(data, "artists").compactMap { artistID in
            (resource("artists", artistID)?["attributes"] as? [String: Any])?["name"] as? String
        }
        var albumTitle: String?
        var coverURL: URL?
        if let albumID = relatedIDs(data, "albums").first, let album = resource("albums", albumID) {
            albumTitle = (album["attributes"] as? [String: Any])?["title"] as? String
            if let artworkID = relatedIDs(album, "coverArt").first,
               let artwork = resource("artworks", artworkID),
               let files = (artwork["attributes"] as? [String: Any])?["files"] as? [[String: Any]] {
                coverURL = pickImage(files, width: 640)
            }
        }

        return TrackInfo(
            id: id,
            title: title,
            version: attributes["version"] as? String,
            artists: artists,
            album: albumTitle,
            coverURL: coverURL,
            duration: parseISODuration(attributes["duration"] as? String),
            isrc: attributes["isrc"] as? String
        )
    }

    /// Asks for an HLS playlist with HTTPS URLs, which AVPlayer opens directly.
    static func stream(id: String, quality: StreamQuality, token: String) async throws -> StreamInfo {
        var query: [(String, String)] = [
            ("manifestType", "HLS"),
            ("uriScheme", "HTTPS"),
            ("usage", "PLAYBACK"),
            ("adaptive", "false"),
        ]
        query += quality.formats.map { ("formats", $0) }
        let json = try await get("trackManifests/\(id)", token: token, query: query)
        guard let attributes = (json["data"] as? [String: Any])?["attributes"] as? [String: Any],
              let uri = attributes["uri"] as? String,
              let url = URL(string: uri)
        else { throw TidalError.unexpected("The manifest response has no playlist URL.") }

        return StreamInfo(
            url: url,
            formats: (attributes["formats"] as? [String]) ?? [],
            presentation: (attributes["trackPresentation"] as? String) ?? "unknown",
            previewReason: attributes["previewReason"] as? String,
            hasDRM: attributes["drmData"] != nil && !(attributes["drmData"] is NSNull)
        )
    }

    private static func get(_ path: String, token: String, query: [(String, String)]) async throws -> [String: Any] {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.api+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw TidalError.http(status, String(decoding: data, as: UTF8.self)) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TidalError.unexpected("Tidal returned something other than a JSON object.")
        }
        return json
    }

    /// Picks the image file whose width is closest to the wanted width.
    private static func pickImage(_ files: [[String: Any]], width: Int) -> URL? {
        let candidates: [(width: Int, url: URL)] = files.compactMap { file in
            guard let href = file["href"] as? String, let url = URL(string: href) else { return nil }
            let fileWidth = ((file["meta"] as? [String: Any])?["width"] as? Int) ?? 0
            return (fileWidth, url)
        }
        return candidates.min { abs($0.width - width) < abs($1.width - width) }?.url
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
