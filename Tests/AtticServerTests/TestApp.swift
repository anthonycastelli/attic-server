import Foundation
@testable import AtticServer
import VaporTesting

/// A server with an in-memory database and a throwaway data folder.
func withTestApp(databaseOnDisk: Bool = false, _ body: (Application) async throws -> Void) async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("attic-test-\(UUID().uuidString)").path
    let app = try await Application.make(.testing)
    var config = AtticConfig(
        dataPath: root + "/data",
        systemPath: root + "/system",
        isTesting: true,
        watcherEnabled: false,
        helpersEnabled: false,
    )
    config.testDatabaseOnDisk = databaseOnDisk
    try config.createDirectories()
    do {
        try await configure(app, config: config)
        try await body(app)
    } catch {
        try await app.asyncShutdown()
        try? FileManager.default.removeItem(atPath: root)
        throw error
    }
    try await app.asyncShutdown()
    try? FileManager.default.removeItem(atPath: root)
}
