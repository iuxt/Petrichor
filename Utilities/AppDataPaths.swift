import Foundation

struct AppDataPaths {
    static let current = AppDataPaths(
        support: URL.applicationSupportDirectory,
        bundleID: Bundle.main.bundleIdentifier ?? About.bundleIdentifier
    )

    let database: URL
    var directory: URL { database.deletingLastPathComponent() }

    init(support: URL, bundleID: String) {
        let debug = bundleID.hasSuffix(".debug")
        let preferred = support
            .appendingPathComponent(debug ? "Rabbit Dev" : "Rabbit", isDirectory: true)
            .appendingPathComponent(debug ? "rabbit-debug.db" : "rabbit.db")
        // A migrated Petrichor library keeps its original directory and SQLite sidecars.
        let legacy = support
            .appendingPathComponent(debug ? "org.Petrichor.debug" : "org.Petrichor", isDirectory: true)
            .appendingPathComponent(debug ? "petrichor-debug.db" : "petrichor.db")
        let files = FileManager.default
        database = !files.fileExists(atPath: preferred.path) && files.fileExists(atPath: legacy.path)
            ? legacy : preferred
    }
}
