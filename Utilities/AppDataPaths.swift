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
        database = support
            .appendingPathComponent(debug ? "Rabbit Dev" : "Rabbit", isDirectory: true)
            .appendingPathComponent(debug ? "rabbit-debug.db" : "rabbit.db")
    }
}
