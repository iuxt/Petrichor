import Foundation

enum ExternalArtworkResolver {
    private static let genericArtworkNames: [String] = uniqueLowercaseValues(
        AlbumArtFormat.knownFilenames
    )
    private static let extensionPriority: [String] = uniqueLowercaseValues(
        AlbumArtFormat.supportedExtensions
    )

    static func artworkURL(
        forAudioURL audioURL: URL,
        candidates: [URL],
        albumTitle: String? = nil
    ) -> URL? {
        sameStemArtworkURL(forAudioURL: audioURL, candidates: candidates)
            ?? albumNamedArtworkURL(forAudioURL: audioURL, albumTitle: albumTitle, candidates: candidates)
            ?? genericArtworkURL(forAudioURL: audioURL, candidates: candidates)
    }

    static func sameStemArtworkURL(forAudioURL audioURL: URL, candidates: [URL]) -> URL? {
        let supported = supportedCandidates(forAudioURL: audioURL, candidates: candidates)
        let filename = normalizedToken(audioURL.lastPathComponent)
        if let specific = preferredArtworkURL(from: supported.filter({ normalizedStem($0) == filename })) {
            return specific
        }
        let audioStem = normalizedStem(audioURL)
        let sameNameCandidates = supported
            .filter { normalizedStem($0) == audioStem }
        return preferredArtworkURL(from: sameNameCandidates)
    }

    static func albumNamedArtworkURL(
        forAudioURL audioURL: URL,
        albumTitle: String?,
        candidates: [URL]
    ) -> URL? {
        let normalizedTitle = normalizedToken(albumTitle ?? "")
        guard !normalizedTitle.isEmpty else { return nil }

        let albumNamedCandidates = supportedCandidates(forAudioURL: audioURL, candidates: candidates)
            .filter { normalizedStem($0) == normalizedTitle }
        return preferredArtworkURL(from: albumNamedCandidates)
    }

    static func genericArtworkURL(forAudioURL audioURL: URL, candidates: [URL]) -> URL? {
        let genericCandidates = supportedCandidates(forAudioURL: audioURL, candidates: candidates)
            .filter { genericArtworkNames.contains(normalizedStem($0)) }
        return preferredArtworkURL(from: genericCandidates)
    }

    private static func supportedCandidates(forAudioURL audioURL: URL, candidates: [URL]) -> [URL] {
        let directoryPath = audioURL.deletingLastPathComponent().standardizedFileURL.path
        return candidates.filter { candidate in
            AlbumArtFormat.isSupported(candidate.pathExtension)
                && candidate.deletingLastPathComponent().standardizedFileURL.path == directoryPath
        }
    }

    private static func preferredArtworkURL(from candidates: [URL]) -> URL? {
        candidates.sorted { lhs, rhs in
            let lhsNamePriority = artworkNamePriority(lhs)
            let rhsNamePriority = artworkNamePriority(rhs)
            if lhsNamePriority != rhsNamePriority {
                return lhsNamePriority < rhsNamePriority
            }

            let lhsExtensionPriority = fileExtensionPriority(lhs)
            let rhsExtensionPriority = fileExtensionPriority(rhs)
            if lhsExtensionPriority != rhsExtensionPriority {
                return lhsExtensionPriority < rhsExtensionPriority
            }

            return lhs.lastPathComponent.localizedCaseInsensitiveCompare(rhs.lastPathComponent) == .orderedAscending
        }.first
    }

    private static func artworkNamePriority(_ url: URL) -> Int {
        genericArtworkNames.firstIndex(of: normalizedStem(url)) ?? 0
    }

    private static func fileExtensionPriority(_ url: URL) -> Int {
        extensionPriority.firstIndex(of: url.pathExtension.lowercased()) ?? Int.max
    }

    private static func normalizedStem(_ url: URL) -> String {
        normalizedToken(url.deletingPathExtension().lastPathComponent)
    }

    private static func normalizedToken(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .caseInsensitive, locale: .current)
            .precomposedStringWithCanonicalMapping
    }

    private static func uniqueLowercaseValues(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []

        for value in values {
            let normalized = value.lowercased()
            guard seen.insert(normalized).inserted else { continue }
            result.append(normalized)
        }

        return result
    }
}
