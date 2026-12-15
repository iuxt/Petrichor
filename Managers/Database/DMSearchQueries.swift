//
// DatabaseManager class extension
//
// This extension contains all search-related query methods using FTS5.
//

import Foundation
import GRDB

extension DatabaseManager {
    /// Search tracks using FTS5 with language-aware query strategy
    func searchTracksUsingFTS(_ searchText: String) -> [Track] {
        guard !searchTokens(searchText).isEmpty else { return [] }
        if needsLikeFallback(searchText) {
            return searchTracksUsingLike(searchText, excludingTrackIds: [], limit: nil)
        }

        do {
            return try dbQueue.read { db in
                let ftsQuery = buildFTS5Query(searchText)
                let duplicateClause = UserDefaults.standard.bool(forKey: "hideDuplicateTracks") ? " AND t.is_duplicate = 0" : ""

                return try Track.fetchAll(
                    db,
                    sql: """
                        SELECT t.*
                        FROM tracks t
                        JOIN tracks_fts fts ON t.id = fts.track_id
                        WHERE tracks_fts MATCH ?
                        \(duplicateClause)
                        ORDER BY rank
                        """,
                    arguments: [ftsQuery]
                )
            }
        } catch {
            Logger.error("FTS search failed: \(error)")
            return []
        }
    }

    /// Search tracks for playlist addition with exclusions
    /// - Parameter limit: Cap on the number of results. Defaults to 200 to keep the
    ///   picker responsive on very large libraries; pass `nil` for an unbounded query.
    func searchTracksForPlaylist(_ searchText: String, excludingTrackIds: Set<Int64> = [], limit: Int? = 200) -> [Track] {
        guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        if needsLikeFallback(searchText) {
            return searchTracksUsingLike(searchText, excludingTrackIds: excludingTrackIds, limit: limit)
        }

        do {
            return try dbQueue.read { db in
                let prefixQuery = buildFTS5Query(searchText)

                // Respect the "hide duplicate songs" setting so playlist search results
                // match what the rest of the library shows.
                let duplicateClause = UserDefaults.standard.bool(forKey: "hideDuplicateTracks") ? " AND t.is_duplicate = 0" : ""

                // Build the WHERE clause based on exclusions
                let whereClause: String
                let arguments: StatementArguments

                if excludingTrackIds.isEmpty {
                    whereClause = "WHERE tracks_fts MATCH ?\(duplicateClause)"
                    arguments = [prefixQuery]
                } else {
                    let excludedIds = Array(excludingTrackIds)
                    let placeholders = databaseQuestionMarks(count: excludedIds.count)
                    whereClause = "WHERE tracks_fts MATCH ? AND t.id NOT IN (\(placeholders))\(duplicateClause)"

                    var args: [DatabaseValueConvertible] = [prefixQuery]
                    args.append(contentsOf: excludedIds)
                    arguments = StatementArguments(args)
                }

                let limitClause = limit.map { "LIMIT \($0)" } ?? ""

                return try Track.fetchAll(
                    db,
                    sql: """
                    SELECT t.*
                    FROM tracks t
                    JOIN tracks_fts fts ON t.id = fts.track_id
                    \(whereClause)
                    ORDER BY rank
                    \(limitClause)
                    """,
                    arguments: arguments
                )
            }
        } catch {
            Logger.error("FTS playlist search failed: \(error)")
            return []
        }
    }

    /// trigram tokenizer requires ≥3 characters per token to generate any 3-gram.
    /// Shorter tokens (e.g. "97", "林") can't be matched via FTS and must use LIKE.
    private func needsLikeFallback(_ searchText: String) -> Bool {
        searchTokens(searchText).contains { $0.unicodeScalars.count < 3 }
    }

    /// LIKE-based substring fallback used when FTS can't handle the query (tokens < 3 chars).
    /// Like FTS, every token must match at least one indexed column. This keeps
    /// title + artist searches consistent as the user types short tokens.
    private func searchTracksUsingLike(_ searchText: String, excludingTrackIds: Set<Int64>, limit: Int?) -> [Track] {
        let tokens = searchTokens(searchText)
        guard !tokens.isEmpty else { return [] }
        // Keep short-only searches and the historical mixed-query order. Use
        // trigram postings to narrow candidates before applying short literals.
        let longTokens = tokens.filter { $0.unicodeScalars.count >= 3 }
        let shortTokens = tokens.filter { $0.unicodeScalars.count < 3 }
        let match = longTokens.map(quotedFTSToken).joined(separator: " AND ")
        let join = match.isEmpty ? "" : "JOIN tracks_fts ON tracks_fts.rowid = t.id"
        let prefix = match.isEmpty ? "" : "tracks_fts MATCH ? AND "
        let patterns = shortTokens.map { token in
            let escaped = token
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            return "%\(escaped)%"
        }

        let searchableColumns = [
            "title", "filename_stem", "artist", "album",
            "album_artist", "composer", "genre", "year"
        ]
        let orClause = searchableColumns
            .map { "\(Self.searchableTrackColumnSQL($0, prefix: "t.")) LIKE ? ESCAPE '\\'" }
            .joined(separator: " OR ")
        let matchClause = Array(repeating: "(\(orClause))", count: shortTokens.count).joined(separator: " AND ")

        let duplicateClause = UserDefaults.standard.bool(forKey: "hideDuplicateTracks") ? " AND t.is_duplicate = 0" : ""

        let excludeClause: String
        let excludeArgs: [Int64]
        if excludingTrackIds.isEmpty {
            excludeClause = ""
            excludeArgs = []
        } else {
            let excludedIds = Array(excludingTrackIds)
            let placeholders = databaseQuestionMarks(count: excludedIds.count)
            excludeClause = " AND t.id NOT IN (\(placeholders))"
            excludeArgs = excludedIds
        }

        let limitClause = limit.map { " LIMIT \($0)" } ?? ""

        do {
            return try dbQueue.read { db in
                var args: [DatabaseValueConvertible] = patterns.flatMap { pattern in
                    Array(repeating: pattern, count: searchableColumns.count)
                }
                if !match.isEmpty { args.insert(match, at: 0) }
                args.append(contentsOf: excludeArgs)

                return try Track.fetchAll(
                    db,
                    sql: """
                    SELECT t.* FROM tracks t \(join)
                    WHERE \(prefix)\(matchClause)\(duplicateClause)\(excludeClause) ORDER BY t.id\(limitClause)
                    """,
                    arguments: StatementArguments(args)
                )
            }
        } catch {
            Logger.error("LIKE search failed: \(error)")
            return []
        }
    }

    // MARK: - Helper Methods

    /// Treat missing-metadata sentinels as empty search text. In particular, "know"
    /// must not match every track whose composer or genre is stored as "Unknown …".
    /// Share this expression between FTS indexing and the short-token LIKE fallback.
    static func searchableTrackColumnSQL(_ column: String, prefix: String = "") -> String {
        let value = "\(prefix)\(column)"
        switch column {
        case "artist": return "NULLIF(\(value), 'Unknown Artist')"
        case "album": return "NULLIF(\(value), 'Unknown Album')"
        case "album_artist": return "NULLIF(NULLIF(\(value), 'Unknown Album Artist'), 'Unknown Artist')"
        case "composer": return "NULLIF(\(value), 'Unknown Composer')"
        case "genre": return "NULLIF(\(value), 'Unknown Genre')"
        case "year": return "NULLIF(\(value), 'Unknown Year')"
        default: return value
        }
    }

    /// Builds an FTS5 query expression for the trigram tokenizer. Each whitespace-split
    /// token is wrapped as a phrase (so any FTS5 special chars inside are literalized)
    /// and AND'ed together. trigram handles substring matching for tokens ≥3 chars;
    /// shorter tokens are routed to LIKE by callers before this is reached.
    private func buildFTS5Query(_ searchText: String) -> String {
        searchTokens(searchText)
            .map { quotedFTSToken($0) }
            .joined(separator: " AND ")
    }

    private func searchTokens(_ searchText: String) -> [String] {
        searchText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private func quotedFTSToken(_ token: String) -> String {
        let escaped = token.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
    
    /// Generate SQL placeholders for IN clause
    func databaseQuestionMarks(count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }
}
