//
// DatabaseManager class extension
//
// This extension contains methods for track processing as found from folders added.
//

import Foundation
import GRDB

extension DatabaseManager {
    func processBatch(
        _ batch: [(url: URL, folderId: Int64)],
        hardRefresh: Bool = false,
        existingFullTracksByPath: [String: FullTrack] = [:],
        modificationDates: [URL: Date] = [:],
        scanState: ScanState? = nil,
        folderName: String? = nil,
        totalFilesInFolder: Int? = nil,
        globalScanState: GlobalScanState? = nil
    ) async throws {
        let chunkSize = 100  // DB-write batch + progress cadence
        // Bound concurrent parses to the available cores.
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let maxConcurrent = max(4, cores)

        Logger.info("Processing batch of \(batch.count) files in chunks of \(chunkSize), up to \(maxConcurrent) concurrent")

        let chunks = batch.chunked(into: chunkSize)

        for chunk in chunks {
            let results = try await withThrowingTaskGroup(of: (URL, TrackProcessResult).self) { group in
                var chunkResults: [(URL, TrackProcessResult)] = []
                chunkResults.reserveCapacity(chunk.count)

                var iterator = chunk.makeIterator()

                func addTask(for item: (url: URL, folderId: Int64)) {
                    group.addTask { [weak self] in
                        guard let self = self else { return (item.url, .skipped) }
                        return await self.processFile(
                            item.url,
                            folderId: item.folderId,
                            hardRefresh: hardRefresh,
                            existingFullTracksByPath: existingFullTracksByPath,
                            modificationDates: modificationDates
                        )
                    }
                }

                // Keep at most `maxConcurrent` parses in flight: prime, then refill
                // on each completion.
                for _ in 0..<maxConcurrent {
                    guard let item = iterator.next() else { break }
                    addTask(for: item)
                }
                while let result = try await group.next() {
                    chunkResults.append(result)
                    if let item = iterator.next() {
                        addTask(for: item)
                    }
                }
                return chunkResults
            }
            
            var additions: [(FullTrack, TrackMetadata)] = []
            var updates: [(FullTrack, TrackMetadata)] = []
            for (url, trackResult) in results {
                switch trackResult {
                case let .new(track, metadata):
                    additions.append((track, metadata))
                case let .update(track, metadata):
                    updates.append((track, metadata))
                case .skipped:
                    continue
                case .failed(let error):
                    await scanState?.addFailedFiles([(url: url, error: error)])
                }
            }

            let newTracksCount = try await saveScannedTracks(additions + updates, scanState: scanState)
            let chunkProcessed = results.count

            if let scanState = scanState, let folderName = folderName {
                await scanState.incrementProcessed(by: chunkProcessed)
                
                if let globalState = globalScanState {
                    await globalState.incrementProcessed(by: chunkProcessed)
                    await globalState.incrementTracksAdded(by: newTracksCount)
                    let progress = await globalState.getProgress()
                    
                    if progress.total > 0 {
                        updateScanStatus("Processing: \(progress.processed)/\(progress.total) files")
                    } else {
                        updateScanStatus("Processing: \(progress.processed) files")
                    }

                    await MainActor.run {
                        // Update NotificationManager with progress
                        let detail = self.scanProgressDetail(progress)
                        NotificationManager.shared.updateActivityProgress(
                            current: progress.processed,
                            total: progress.total > 0 ? progress.total : progress.processed,
                            detail: detail
                        )
                        
                        // Check threshold during initial scan
                        if progress.isInitial {
                            NotificationCenter.default.post(name: .checkInitialScanThreshold, object: nil)
                        }
                    }
                } else if let totalFiles = totalFilesInFolder {
                    // Single folder progress
                    let currentProcessed = await scanState.getProcessedCount()
                    
                    await MainActor.run {
                        self.scanStatusMessage = "Processing: \(currentProcessed)/\(totalFiles) files in \(folderName)"
                    }
                }
            }
        }
        
        Logger.info("Batch processing complete")
    }

    // MARK: - Track Processing

    /// Keep successful files in the chunk, but never commit a partial track or its relationships.
    private func saveScannedTracks(_ tracks: [(FullTrack, TrackMetadata)], scanState: ScanState?) async throws -> Int {
        guard !tracks.isEmpty else { return 0 }
        let (added, failures) = try await dbQueue.write { db in
            var cache = ScanLookupCache()
            var keys = try self.duplicateKeys(for: tracks.compactMap { $0.0.trackId }, in: db)
            var added = 0
            var failures: [(url: URL, error: Error)] = []

            for (track, metadata) in tracks {
                try db.inSavepoint {
                    do {
                        if track.trackId == nil {
                            try self.processNewTrack(track, metadata: metadata, in: db, cache: cache)
                            added += 1
                        } else {
                            try self.processUpdatedTrack(track, in: db, cache: cache)
                        }
                        keys.insert(track.duplicateKey)
                        return .commit
                    } catch {
                        // A rolled-back insert can leave invalid IDs in the lookup cache.
                        // Only completed tracks have registered albums for the final rebuild.
                        let affected = cache.affectedAlbumIDs
                        cache = ScanLookupCache()
                        cache.affectedAlbumIDs = affected
                        failures.append((track.url, error))
                        Logger.error("Failed to save track \(track.title): \(error)")
                        return .rollback
                    }
                }
            }
            try self.refreshDuplicateGroups(keys: keys, in: db, returningTracks: false)
            try self.refreshScannedAlbumMetadata(in: db, cache: cache)
            return (added, failures)
        }
        if !failures.isEmpty { await scanState?.addFailedFiles(failures) }
        return added
    }

    /// Process a single file
    private func processFile(
        _ fileURL: URL,
        folderId: Int64,
        hardRefresh: Bool = false,
        existingFullTracksByPath: [String: FullTrack] = [:],
        modificationDates: [URL: Date] = [:]
    ) async -> (URL, TrackProcessResult) {
        do {
            // Look up the prefetched FullTrack directly — no per-file DB read. The
            // previous code fetched a lightweight `Track` here then re-queried the
            // (serial) DB queue for its `FullTrack` on every already-known file,
            // which serialized the whole TaskGroup during incremental scans.
            // Standardize the lookup key to match how the dictionary is built (and how
            // the scan enumerates files), so symlink-resolved / un-trailing-slashed
            // paths don't cause a false miss and a duplicate insert.
            if let existingFullTrack = existingFullTracksByPath[fileURL.standardizedFileURL.path] {
                // Re-extract complete metadata on hardRefresh, or when the stored
                // duration is unusable: a zero duration means the original parse
                // failed (e.g. the file was still an undownloaded cloud-sync
                // placeholder at import time), and hydration does not change
                // mtime, so the modification-date skip below would never heal it.
                if hardRefresh || HelperUtils.needsMetadataHealing(existingFullTrack.duration) {
                    let metadata = await MetadataEngine.extractMetadata(from: fileURL)
                    guard metadata.readSucceeded else {
                        return (fileURL, .failed(DatabaseError.scanFailed("Cannot read metadata: \(fileURL.path)")))
                    }

                    var updatedTrack = existingFullTrack
                    let hasChanges = updateTrackIfNeeded(&updatedTrack, with: metadata, at: fileURL)

                    // Failed reads retain the old metadata and modification date,
                    // allowing a later scan to retry instead of caching a failure.
                    if hasChanges {
                        return (fileURL, .update(updatedTrack, metadata))
                    }
                    return (fileURL, .skipped)
                }

                // Check if file has been modified. Prefer the modification date
                // captured during enumeration (the enumerator already stated every
                // file) instead of stating the file a second time.
                let modDate: Date?
                if let cached = modificationDates[fileURL] {
                    modDate = cached
                } else if let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path) {
                    modDate = attributes[.modificationDate] as? Date
                } else {
                    modDate = nil
                }
                if let modDate, let storedModDate = existingFullTrack.dateModified {
                    let timeDifference = abs(modDate.timeIntervalSince(storedModDate))

                    if timeDifference > 1.0 {
                        // File modified, extract fresh metadata
                        let metadata = await MetadataEngine.extractMetadata(from: fileURL)
                        guard metadata.readSucceeded else {
                            return (fileURL, .failed(DatabaseError.scanFailed("Cannot read metadata: \(fileURL.path)")))
                        }

                        var updatedTrack = existingFullTrack
                        let hasChanges = updateTrackIfNeeded(&updatedTrack, with: metadata, at: fileURL)

                        if hasChanges {
                            return (fileURL, .update(updatedTrack, metadata))
                        } else {
                            return (fileURL, .skipped)
                        }
                    }
                }

                // File not modified, skip
                return (fileURL, .skipped)
            }
            
            // New track - extract metadata
            let metadata = await MetadataEngine.extractMetadata(from: fileURL)
            guard metadata.readSucceeded else {
                return (fileURL, .failed(DatabaseError.scanFailed("Cannot read metadata: \(fileURL.path)")))
            }
            
            var fullTrack = FullTrack(url: fileURL)
            fullTrack.folderId = folderId
            applyMetadataToTrack(&fullTrack, from: metadata, at: fileURL)
            
            return (fileURL, .new(fullTrack, metadata))
        } catch {
            Logger.error("Error processing file \(fileURL.lastPathComponent): \(error)")
            return (fileURL, .skipped)
        }
    }
    
    /// Process a new track with normalized data
    func processNewTrack(_ track: FullTrack, metadata: TrackMetadata, in db: Database, cache: ScanLookupCache? = nil) throws {
        var mutableTrack = track

        // Process album first (so we can link the track to it)
        try processTrackAlbum(&mutableTrack, in: db, cache: cache)

        // Insert the track
        try mutableTrack.insert(db)

        // Ensure we have a valid track ID (fallback to lastInsertedRowID if needed)
        if mutableTrack.trackId == nil {
            mutableTrack.trackId = db.lastInsertedRowID
        }

        guard let trackId = mutableTrack.trackId else {
            throw DatabaseError.invalidTrackId
        }

        Logger.info("Added new track: \(mutableTrack.title) (ID: \(trackId))")

        // Process normalized relationships
        try processTrackArtists(mutableTrack, in: db, cache: cache)
        try processTrackGenres(mutableTrack, in: db, cache: cache)

        if let albumID = mutableTrack.albumId { cache?.affectedAlbumIDs.insert(albumID) }
        
        // Log interesting metadata
        #if DEBUG
        logTrackMetadata(mutableTrack)
        #endif
    }
    
    /// Process an updated track with normalized data
    func processUpdatedTrack(
        _ track: FullTrack,
        in db: Database,
        cache: ScanLookupCache? = nil
    ) throws {
        var mutableTrack = track

        // Update album association
        mutableTrack.albumId = nil
        try processTrackAlbum(&mutableTrack, in: db, cache: cache)

        // A scan may have captured this record before playback updated its history.
        // Only write file-derived values; history and duplicate state have their
        // own writers and must retain the current database values.
        let preservedColumns: Set<String> = [
            "id", "date_added", "play_count", "last_played_date",
            "is_duplicate", "primary_track_id", "duplicate_group_id"
        ]
        let columns = try mutableTrack.databaseDictionary.keys.filter { !preservedColumns.contains($0) }
        try mutableTrack.update(db, columns: columns)

        guard let trackId = mutableTrack.trackId else {
            throw DatabaseError.invalidTrackId
        }

        Logger.info("Updated track: \(mutableTrack.title) (ID: \(trackId))")

        // Clear existing relationships
        try TrackArtist
            .filter(TrackArtist.Columns.trackId == trackId)
            .deleteAll(db)

        try TrackGenre
            .filter(TrackGenre.Columns.trackId == trackId)
            .deleteAll(db)

        // Re-process normalized relationships
        try processTrackArtists(mutableTrack, in: db, cache: cache)
        try processTrackGenres(mutableTrack, in: db, cache: cache)
        cache?.affectedAlbumIDs.formUnion([track.albumId, mutableTrack.albumId].compactMap { $0 })
        
    }
    
    // MARK: - Metadata Logging
    
    private func logTrackMetadata(_ track: FullTrack) {
        // Log interesting metadata for debugging
        if let extendedMetadata = track.extendedMetadata {
            var interestingFields: [String] = []
            
            if let isrc = extendedMetadata.isrc { interestingFields.append("ISRC: \(isrc)") }
            if let label = extendedMetadata.label { interestingFields.append("Label: \(label)") }
            if let conductor = extendedMetadata.conductor { interestingFields.append("Conductor: \(conductor)") }
            if let producer = extendedMetadata.producer { interestingFields.append("Producer: \(producer)") }
            
            if !interestingFields.isEmpty {
                Logger.info("Extended metadata: \(interestingFields.joined(separator: ", "))")
            }
        }
        
        // Log multi-artist info
        if track.artist.contains(";") || track.artist.contains(",") || track.artist.contains("&") {
            Logger.info("Multi-artist track: \(track.artist)")
        }
        
        // Log album artist if different from artist
        if let albumArtist = track.albumArtist, albumArtist != track.artist {
            Logger.info("Album artist differs: \(albumArtist)")
        }
    }
    
    /// Capture keys before overwriting metadata, including edits made since enumeration.
    func duplicateKeys(for ids: [Int64], in db: Database) throws -> Set<String> {
        var keys = Set<String>()
        for batch in ids.chunked(into: 500) {
            let existing = try Track.filter(batch.contains(Track.Columns.trackId))
                .select(Column("duplicate_key"), as: String.self).fetchSet(db)
            keys.formUnion(existing)
        }
        return keys
    }

    /// Get tracks respecting the hide duplicates setting
    func getTracksRespectingDuplicates(hideDuplicates: Bool) -> [Track] {
        do {
            return try dbQueue.read { db in
                if hideDuplicates {
                    return try Track
                        .filter(Track.Columns.isDuplicate == false)
                        .fetchAll(db)
                } else {
                    return try Track.fetchAll(db)
                }
            }
        } catch {
            Logger.error("Failed to fetch tracks: \(error)")
            return []
        }
    }
}
