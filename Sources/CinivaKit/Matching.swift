import Foundation

/// A file on disk and what the library matched it to (`GET /api/files`).
public struct LibraryFile: Decodable, Identifiable, Hashable, Sendable {
    public let id: Int
    public let path: String
    public let size: Int64
    public let duration: Double?
    /// pending, unmatched, movie, episode or extra.
    public let kind: String
    public let guess: FileGuess?
    public let matchNote: String?
    public let manual: Bool
    public let movie: MatchedMovie?
    public let episodes: [MatchedEpisode]

    public var fileName: String { (path as NSString).lastPathComponent }
    public var folder: String { (path as NSString).deletingLastPathComponent }
    public var needsMatch: Bool { kind == "unmatched" || kind == "pending" }

    /// What the file is matched to, or nil when it isn't.
    public var matchLabel: String? {
        if let m = movie { return "Movie · \(m.title)\(m.year.map { " (\($0))" } ?? "")" }
        guard let first = episodes.first else { return nil }
        let codes = episodes.map { String(format: "S%02dE%02d", $0.season, $0.episode) }.joined(separator: ", ")
        let title = episodes.count == 1 ? first.title.map { " — \($0)" } ?? "" : ""
        return "\(first.show) · \(codes)\(title)"
    }

    /// The scanner's reading of the file name.
    public var guessLabel: String {
        guard let g = guess else { return "" }
        switch g.kind {
        case "movie": return "Movie · \(g.title ?? "")\(g.year.map { " (\($0))" } ?? "")"
        case "dated_episode": return "Show · \(g.show ?? "") · \(g.date ?? "")"
        default:
            let eps = g.episodes?.map { "E\($0)" }.joined(separator: "-") ?? ""
            return "Show · \(g.show ?? "")\(g.season.map { " · S\($0)" } ?? "")\(eps.isEmpty ? "" : " \(eps)")"
        }
    }
}

public struct FileGuess: Decodable, Hashable, Sendable {
    public let kind: String
    public let title: String?
    public let show: String?
    public let year: Int?
    public let season: Int?
    public let episodes: [Int]?
    public let date: String?
}

public struct MatchedMovie: Decodable, Hashable, Sendable {
    public let id: Int
    public let tmdbId: Int
    public let title: String
    public let year: Int?
    public let posterPath: String?
}

public struct MatchedEpisode: Decodable, Hashable, Sendable {
    public let showId: Int
    public let tmdbId: Int
    public let show: String
    public let year: Int?
    public let season: Int
    public let episode: Int
    public let title: String?
    public let posterPath: String?
}

/// A TMDB search result (`GET /api/tmdb/search`).
public struct TmdbHit: Decodable, Identifiable, Hashable, Sendable {
    public let id: Int
    public let title: String
    public let originalTitle: String?
    public let year: Int?
    public let posterPath: String?
    public let overview: String?
}

public enum MatchKind: String, Sendable, CaseIterable {
    case movie
    case tv
}

extension CinivaClient {
    public func libraryFiles() async throws -> [LibraryFile] { try await get("/files") }

    public func tmdbSearch(_ query: String, kind: MatchKind, year: Int?) async throws -> [TmdbHit] {
        var q = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "kind", value: kind.rawValue)]
        if let year { q.append(URLQueryItem(name: "year", value: String(year))) }
        return try await get("/tmdb/search", query: q)
    }

    /// Match a file by hand; remembered across rescans. False when TMDB has no such movie or episode.
    public func match(fileId: Int, kind: MatchKind, tmdbId: Int, season: Int? = nil, episode: Int? = nil) async throws -> Bool {
        var body: [String: JSONValue] = ["kind": .string(kind.rawValue), "tmdb_id": .number(Double(tmdbId))]
        if kind == .tv {
            body["season"] = .number(Double(season ?? 1))
            body["episode"] = .number(Double(episode ?? 1))
        }
        let data = try await send("POST", "/files/\(fileId)/match", body: .object(body))
        struct Result: Decodable { let matched: Bool }
        return (try? JSONDecoder().decode(Result.self, from: data))?.matched ?? false
    }
}
