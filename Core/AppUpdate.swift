import Foundation

struct AppUpdate: Sendable {
    let version: String
    let notes: String
    let releaseURL: URL
    let downloadURL: URL?
    let appcastURL: URL?

    private struct Release: Decodable {
        let tagName: String
        let htmlUrl: URL
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let state: String
            let browserDownloadUrl: URL
        }
    }

    static func check(currentVersion: String, session: URLSession = .shared) async throws -> AppUpdate? {
        let endpoint = URL(string: "https://api.github.com/repos/iuxt/Rabbit/releases/latest")!
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Rabbit", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try availableUpdate(from: data, currentVersion: currentVersion)
    }

    static func availableUpdate(from data: Data, currentVersion: String) throws -> AppUpdate? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let release = try decoder.decode(Release.self, from: data)
        let version = release.tagName
        let releases = "https://github.com/iuxt/Rabbit/releases"
        guard !release.draft, !release.prerelease,
              release.htmlUrl.absoluteString == "\(releases)/tag/\(version)" else {
            throw URLError(.badServerResponse)
        }

        let current = try components(currentVersion)
        let latest = try components(version)
        guard current.lexicographicallyPrecedes(latest) else { return nil }

        func assetURL(_ name: String) -> URL? {
            release.assets.first {
                $0.state == "uploaded" && $0.name == name &&
                $0.browserDownloadUrl.absoluteString == "\(releases)/download/\(version)/\(name)"
            }?.browserDownloadUrl
        }
        let appcast = assetURL("appcast.xml")
        let standard = assetURL("Rabbit-\(version)-Universal.dmg")
        let local = assetURL("Rabbit-\(version)-Universal-local.dmg")
        // The CI appcast encloses the local DMG. Preserve the manual download preference otherwise.
        let installer = appcast != nil ? (local ?? standard) : (standard ?? local)
        return AppUpdate(
            version: version,
            notes: changelog(from: release.body ?? ""),
            releaseURL: release.htmlUrl,
            downloadURL: installer,
            appcastURL: appcast
        )
    }

    // Match the three decimal components accepted by scripts/version.py.
    private static func components(_ version: String) throws -> [Int] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw URLError(.cannotParseResponse) }
        return try parts.map { part in
            guard let value = Int(part), (0...65534).contains(value), String(value) == part else {
                throw URLError(.cannotParseResponse)
            }
            return value
        }
    }

    private static func changelog(from body: String) -> String {
        let lines = body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let changes: ArraySlice<Substring>
        if let heading = lines.firstIndex(of: "## 更新日志") {
            changes = lines[(heading + 1)...].prefix { !$0.hasPrefix("## ") }
        } else {
            // Older automated releases contain only installation instructions and checksums.
            guard !lines.contains("## 安装与首次打开") else { return "" }
            changes = lines[...]
        }
        return changes
            .map { $0.hasPrefix("- ") ? "• " + $0.dropFirst(2) : String($0) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
