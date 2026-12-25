import CryptoKit
import Foundation

final class PlaylistFileStore {
    struct LoadResult {
        let playlists: [Playlist]
        let missingEntries: [URL: [String]]
    }

    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    /// Legacy M3Us use their path as identity. Remember a moved root without
    /// modifying playlist files as a side effect of a library scan.
    static func rememberRelocatedPlaylists(from oldRoot: URL, to newRoot: URL) {
        var identities = UserDefaults.standard.dictionary(forKey: "relocatedPlaylistIDs") as? [String: String] ?? [:]
        for file in M3UPlaylistCodec.playlistFiles(in: newRoot) {
            let oldFile = M3UPlaylistCodec.playlistDirectory(in: oldRoot).appendingPathComponent(file.lastPathComponent)
            identities[file.standardizedFileURL.path] = identities[oldFile.standardizedFileURL.path]
                ?? UUID.stablePlaylistID(for: oldFile.standardizedFileURL.path).uuidString
        }
        UserDefaults.standard.set(identities, forKey: "relocatedPlaylistIDs")
    }

    func loadPlaylists(from folders: [Folder], databaseManager: DatabaseManager) async -> LoadResult {
        var playlists: [Playlist] = []
        var missingEntries: [URL: [String]] = [:]
        var usedNames = Set<String>()
        var persistedIndices: [Int] = []

        for folder in folders {
            for fileURL in M3UPlaylistCodec.playlistFiles(in: folder.url, fileManager: fileManager) {
                do {
                    try Task.checkCancellation()
                    let content = try M3UPlaylistCodec.readText(from: fileURL)
                    let entries = M3UPlaylistCodec.parseTrackEntries(from: content)
                    let matched = await match(
                        entries: entries,
                        musicFolder: folder.url,
                        fileURL: fileURL,
                        databaseManager: databaseManager
                    )
                    try Task.checkCancellation()
                    let baseName = fileURL.deletingPathExtension().lastPathComponent
                    let displayName = uniqueName(baseName, usedNames: &usedNames)
                    var playlist = Playlist(
                        name: displayName,
                        tracks: matched.tracks,
                        fileBacking: PlaylistFileBacking(musicFolderURL: folder.url, fileURL: fileURL,
                                                         entries: matched.entries, sourceContent: content)
                    )
                    playlist.trackCount = matched.tracks.count
                    playlist.dateModified = modificationDate(for: fileURL) ?? Date()
                    playlist = playlist.withStableFileBackedID(for: fileURL)
                    if let storedID = Self.persistedID(in: content) {
                        persistedIndices.append(playlists.count)
                        playlist.id = storedID
                    }
                    playlists.append(playlist)

                    let missing = matched.entries.filter { $0.rowID == nil }.map(\.path)
                    if !missing.isEmpty { missingEntries[fileURL] = missing }
                } catch is CancellationError {
                    return LoadResult(playlists: [], missingEntries: [:])
                } catch {
                    Logger.error("Failed to read playlist file \(fileURL.path): \(error)")
                }
            }
        }

        // A renamed file owns its persisted ID even if a legacy file reappears at its old path.
        let persisted = Set(persistedIndices)
        var usedIDs = Set<UUID>()
        for index in persistedIndices + playlists.indices.filter({ !persisted.contains($0) }) {
            guard !usedIDs.insert(playlists[index].id).inserted, let backing = playlists[index].fileBacking else { continue }
            let path = backing.fileURL.standardizedFileURL.path
            var candidate = UUID.stablePlaylistID(for: path)
            var suffix = 0
            while !usedIDs.insert(candidate).inserted {
                suffix += 1
                candidate = UUID.stablePlaylistID(for: "\(path)#\(suffix)")
            }
            playlists[index].id = candidate
        }
        return LoadResult(playlists: playlists, missingEntries: missingEntries)
    }

    func createPlaylist(named name: String, tracks: [Track], in defaultFolder: Folder) throws -> Playlist {
        try withSecurityScope(for: defaultFolder.url) {
            let directory = M3UPlaylistCodec.playlistDirectory(in: defaultFolder.url)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

            let fileURL = uniqueFileURL(for: name, in: directory)
            var playlist = Playlist(
                name: fileURL.deletingPathExtension().lastPathComponent,
                tracks: tracks,
                fileBacking: PlaylistFileBacking(musicFolderURL: defaultFolder.url, fileURL: fileURL)
            )
            playlist.trackCount = tracks.count
            return try write(tracks: tracks, for: playlist)
        }
    }

    func rename(_ playlist: Playlist, to newName: String) throws -> Playlist {
        guard let backing = playlist.fileBacking else { throw PlaylistFileStoreError.missingBackingFile }

        return try withSecurityScope(for: backing.musicFolderURL) {
            let original = try checkedContent(for: backing)
            let target = uniqueFileURL(
                for: newName,
                in: backing.fileURL.deletingLastPathComponent(),
                excluding: backing.fileURL
            )

            // An M3U comment keeps identity portable across renames and restarts.
            // Preserve all original entries, including currently unresolved ones.
            let content = Self.content(original, preservingID: playlist.id)
            try content.write(to: backing.fileURL, atomically: true, encoding: .utf8)
            if target.standardizedFileURL != backing.fileURL.standardizedFileURL {
                try fileManager.moveItem(at: backing.fileURL, to: target)
            }

            var updated = playlist
            updated.name = target.deletingPathExtension().lastPathComponent
            updated.dateModified = Date()
            updated.fileBacking = PlaylistFileBacking(musicFolderURL: backing.musicFolderURL, fileURL: target,
                                                      entries: backing.entries, sourceContent: content)
            return updated
        }
    }

    func delete(_ playlist: Playlist) throws {
        guard let backing = playlist.fileBacking else { throw PlaylistFileStoreError.missingBackingFile }

        try withSecurityScope(for: backing.musicFolderURL) {
            try moveItemToTrash(backing.fileURL)
        }
    }

    private func moveItemToTrash(_ url: URL) throws {
        var resultingURL: NSURL?

        do {
            try fileManager.trashItem(at: url, resultingItemURL: &resultingURL)
        } catch {
            Logger.warning("System Trash failed for playlist \(url.path), falling back to user Trash: \(error)")
            try moveItemToLocalTrashFallback(url)
            return
        }

        if let resultingURL {
            Logger.info("Moved playlist to Trash: \(url.path) -> \(resultingURL.path ?? "")")
        } else {
            Logger.warning("System Trash returned no destination for playlist \(url.path), falling back to user Trash")
            try moveItemToLocalTrashFallback(url)
        }
    }

    private func moveItemToLocalTrashFallback(_ url: URL) throws {
        let trashDirectory = try fileManager.url(
            for: .trashDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let appTrashDirectory = trashDirectory.appendingPathComponent(TrackTrashFallback.appTrashFolderName, isDirectory: true)
        try fileManager.createDirectory(at: appTrashDirectory, withIntermediateDirectories: true)

        let destination = TrackTrashFallback.fallbackURL(for: url, trashDirectory: trashDirectory, fileManager: fileManager)
        try fileManager.moveItem(at: url, to: destination)
        Logger.info("Moved playlist to local Trash fallback: \(url.path) -> \(destination.path)")
    }

    func write(tracks: [Track], for playlist: Playlist) throws -> Playlist {
        guard let backing = playlist.fileBacking else { throw PlaylistFileStoreError.missingBackingFile }
        var rowIDs = Set<UUID>()
        let rows = tracks.map { rowIDs.insert($0.id).inserted ? $0 : $0.withRowID(UUID()) }
        let ordered = rows.map { track in
            M3UPlaylistCodec.Entry(path: M3UPlaylistCodec.relativeOrAbsolutePath(
                for: track.playlistURL, musicFolder: backing.musicFolderURL, playlistFileURL: backing.fileURL
            ), rowID: track.id)
        }
        let entries = M3UPlaylistCodec.editedEntries(original: backing.entries, ordered: ordered)
        let content = Self.content(entries.map(\.path).joined(separator: "\r\n"), preservingID: playlist.id)
        try withSecurityScope(for: backing.musicFolderURL) {
            if backing.sourceContent != nil { _ = try checkedContent(for: backing) }
            try content.write(to: backing.fileURL, atomically: true, encoding: .utf8)
        }

        var updated = playlist
        updated.tracks = rows
        updated.trackCount = tracks.count
        updated.dateModified = Date()
        updated.fileBacking?.entries = entries
        updated.fileBacking?.sourceContent = content
        return updated
    }

    private func checkedContent(for backing: PlaylistFileBacking) throws -> String {
        let content = try M3UPlaylistCodec.readText(from: backing.fileURL)
        if let expected = backing.sourceContent, content != expected {
            throw PlaylistFileStoreError.fileChanged
        }
        return content
    }

    private static let identityPrefix = "#RABBIT-ID:"

    private static let identityPrefixes = [identityPrefix, "#PETRICHOR-ID:"]

    private static func persistedID(in content: String) -> UUID? {
        content.components(separatedBy: .newlines).lazy.compactMap { line -> UUID? in
            guard let prefix = identityPrefixes.first(where: { line.hasPrefix($0) }) else { return nil }
            return UUID(uuidString: String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces))
        }.first
    }

    private static func content(_ content: String, preservingID id: UUID) -> String {
        if persistedID(in: content) == id { return content }
        let lines = content.components(separatedBy: .newlines).filter { line in
            !line.isEmpty && !identityPrefixes.contains(where: { line.hasPrefix($0) })
        }
        return (["#EXTM3U", identityPrefix + id.uuidString] + lines.filter { $0 != "#EXTM3U" })
            .joined(separator: "\r\n") + "\r\n"
    }

    /// Run `body` while holding a security-scoped resource reference on `folderURL`.
    ///
    /// Playlist files live inside a user-chosen music folder whose access is granted
    /// via a security-scoped bookmark. The app-wide `LibraryManager` retains these
    /// scopes for the app's lifetime, but this store must not *depend* on that: it
    /// takes its own (balanced) reference so writes remain correct even if the
    /// library's retention strategy changes, and stops it in the matching `defer`.
    private func withSecurityScope<T>(for folderURL: URL, _ body: () throws -> T) rethrows -> T {
        let didStart = folderURL.startAccessingSecurityScopedResource()
        defer {
            if didStart {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }
        return try body()
    }

    private func match(
        entries: [String],
        musicFolder: URL,
        fileURL: URL,
        databaseManager: DatabaseManager
    ) async -> (tracks: [Track], entries: [M3UPlaylistCodec.Entry]) {
        var candidates: [[String]] = []
        for entry in entries {
            if Task.isCancelled { return ([], []) }
            candidates.append(M3UPlaylistCodec.pathVariations(for: entry, musicFolder: musicFolder, playlistFileURL: fileURL))
        }
        let matches = await databaseManager.matchPlaylistPaths(candidates)
        var tracks: [Track] = []
        var orderedEntries: [M3UPlaylistCodec.Entry] = []
        for (index, entry) in entries.enumerated() {
            let matched = matches[index]
            if let matched { tracks.append(matched) }
            orderedEntries.append(.init(path: entry, rowID: matched?.id))
        }
        return (tracks, orderedEntries)
    }

    private func modificationDate(for url: URL) -> Date? {
        (try? fileManager.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    private func uniqueName(_ name: String, usedNames: inout Set<String>) -> String {
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled" : name
        var candidate = base
        var suffix = 2

        while usedNames.contains(candidate.lowercased()) {
            candidate = "\(base) \(suffix)"
            suffix += 1
        }

        usedNames.insert(candidate.lowercased())
        return candidate
    }

    private func uniqueFileURL(for name: String, in directory: URL, excluding currentURL: URL? = nil) -> URL {
        let sanitized = FilesystemUtils.sanitizeFilename(name)
        let base = sanitized.hasPrefix(".") ? "_" + sanitized : sanitized
        var candidate = directory.appendingPathComponent(base).appendingPathExtension("m3u")
        var suffix = 2

        while fileManager.fileExists(atPath: candidate.path) && candidate != currentURL {
            candidate = directory.appendingPathComponent("\(base) \(suffix)").appendingPathExtension("m3u")
            suffix += 1
        }

        return candidate
    }
}

enum PlaylistFileStoreError: LocalizedError {
    case missingBackingFile
    case missingDefaultMusicFolder
    case fileChanged

    var errorDescription: String? {
        switch self {
        case .missingBackingFile:
            return String(appLocalized: "The playlist file could not be found.")
        case .missingDefaultMusicFolder:
            return String(appLocalized: "Add a music folder before creating playlists.")
        case .fileChanged:
            return String(appLocalized: "The playlist file changed outside the app. Reload it before editing again.")
        }
    }
}

extension Playlist {
    func withStableFileBackedID(for fileURL: URL) -> Playlist {
        var copy = self
        let path = fileURL.standardizedFileURL.path
        let identities = UserDefaults.standard.dictionary(forKey: "relocatedPlaylistIDs") as? [String: String] ?? [:]
        copy.id = identities[path].flatMap(UUID.init(uuidString:)) ?? UUID.stablePlaylistID(for: path)
        return copy
    }
}

extension UUID {
    fileprivate static func stablePlaylistID(for value: String) -> UUID {
        let digest = SHA256.hash(data: Data(value.utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80

        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
