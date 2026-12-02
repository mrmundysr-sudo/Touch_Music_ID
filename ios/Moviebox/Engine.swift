import Foundation

enum AppError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

actor Engine {
    static let shared = Engine()
    private let queue = DispatchQueue(label: "moviebox.engine", qos: .userInitiated)
    func call<T: Decodable>(_ request: [String: Any], as: T.Type = T.self) async throws -> T {
        let bytes = try JSONSerialization.data(withJSONObject: request)
        let input = String(decoding: bytes, as: UTF8.self)
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let result = input.withCString { moviebox_call($0) }
                guard let result else { continuation.resume(throwing: AppError.message("The engine did not respond.")); return }
                defer { moviebox_free(result) }
                continuation.resume(returning: Data(String(cString: result).utf8))
            }
        }
        try Task.checkCancellation()
        let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let message = envelope?["error"] as? String { throw AppError.message(message) }
        guard let value = envelope?["data"] else { throw AppError.message("The engine returned an empty response.") }
        let decoded = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        return try JSONDecoder().decode(T.self, from: decoded)
    }
}

struct MediaID: Codable, Hashable { var provider: String; var value: String }
struct CatalogItem: Codable, Identifiable, Hashable {
    var mediaID: MediaID
    var title: String
    var mediaType: String
    var year: String?
    var poster: String?
    var id: String { mediaID.provider + ":" + mediaID.value }
    enum CodingKeys: String, CodingKey { case id, provider, title, media_type, stype, year, release_year, poster_url, cover_url }
    init(mediaID: MediaID, title: String, mediaType: String, year: String? = nil, poster: String? = nil) {
        self.mediaID = mediaID; self.title = title; self.mediaType = mediaType; self.year = year; self.poster = poster
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let nested = try? c.decode(MediaID.self, forKey: .id) { mediaID = nested }
        else { mediaID = MediaID(provider: try c.decodeIfPresent(String.self, forKey: .provider) ?? "moviebox", value: try c.decode(String.self, forKey: .id)) }
        title = try c.decode(String.self, forKey: .title)
        mediaType = try c.decodeIfPresent(String.self, forKey: .media_type) ?? ((try c.decodeIfPresent(Int.self, forKey: .stype)) == 2 ? "series" : "movie")
        year = try c.decodeIfPresent(String.self, forKey: .year) ?? c.decodeIfPresent(String.self, forKey: .release_year)
        poster = try c.decodeIfPresent(String.self, forKey: .poster_url) ?? c.decodeIfPresent(String.self, forKey: .cover_url)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mediaID, forKey: .id); try c.encode(title, forKey: .title)
        try c.encode(mediaType, forKey: .media_type); try c.encodeIfPresent(year, forKey: .year); try c.encodeIfPresent(poster, forKey: .poster_url)
    }
}
struct Episode: Codable, Identifiable, Hashable { var season: Int; var number: Int; var title: String?; var overview: String?; var id: String { "\(season):\(number)" } }
struct Season: Codable, Identifiable { var number: Int; var episodes: [Episode]; var id: Int { number } }
struct Dub: Codable, Identifiable { var subject_id: String; var language: String; var label: String; var id: String { subject_id } }
struct MediaDetails: Codable {
    var id: MediaID; var title: String; var media_type: String; var year: String?; var description: String?
    var imdb_rating: String?; var director: String?; var stars: String?; var duration: String?; var poster_url: String?
    var genres: [String]; var seasons: [Season]; var dubs: [Dub]
    var catalog: CatalogItem { CatalogItem(mediaID: id, title: title, mediaType: media_type, year: year, poster: poster_url) }
}
struct SourceMirror: Codable { var label: String; var resolver_url: String; var headers: [[String]]; var direct_file: Bool }
struct Release: Codable, Identifiable {
    var provider: String; var filename: String; var quality: String?; var codec: String?; var language: String?; var size_bytes: UInt64?
    var season: Int?; var episode: Int?; var mirrors: [SourceMirror]; var resource_id: String?
    var id: String { filename + (mirrors.first?.resolver_url ?? "") }
    var label: String { [quality, language, codec].compactMap { $0 }.joined(separator: " · ") }
    var object: [String: Any] { (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any]) ?? [:] }
}
struct Subtitle: Codable, Identifiable { var name: String; var url: String; var id: String { url } }
struct PlaybackSource: Codable, Hashable {
    var url: String; var headers: [[String]] = []; var subtitle: String?; var live: Bool = false
    enum CodingKeys: String, CodingKey { case url, headers, subtitle, live }
    init(url: String, headers: [[String]] = [], subtitle: String? = nil, live: Bool = false) { self.url = url; self.headers = headers; self.subtitle = subtitle; self.live = live }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url); headers = try c.decodeIfPresent([[String]].self, forKey: .headers) ?? []
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle); live = try c.decodeIfPresent(Bool.self, forKey: .live) ?? false
    }
    var headerMap: [String: String] { headers.reduce(into: [:]) { if $1.count == 2 { $0[$1[0]] = $1[1] } } }
}
struct PlayRequest: Identifiable { let id = UUID(); var source: PlaybackSource; var title: String; var key: String }

enum CatalogFilter {
    static func hides(_ title: String) -> Bool {
        title.range(of: #"(?i)(\[\s*hindi\s*\]|\(\s*hindi\s*\)|hindi[\s-]+dubbed)"#, options: .regularExpression) != nil
    }
}

enum Providers {
    static let all = [("MovieBox", "moviebox"), ("4KHDHub", "fourkhdhub"), ("Dramachi", "dramachi"), ("CircleFTP · BDIX", "bdix_circleftp"), ("DhakaFlix · BDIX", "bdix_dhakaflix")]
}
