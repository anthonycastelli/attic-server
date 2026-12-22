import AtticServer
import Logging
import NIOCore
import Vapor

// `attic serve` (the default) runs the server. `--dev` runs it with fakes and seeded data.
var arguments = CommandLine.arguments
let isDevelopment = arguments.contains("--dev")
arguments.removeAll { $0 == "--dev" }

// Anything but `serve` (or no command) is a one-off like `attic doctor`.
let command = arguments.dropFirst().first { !$0.hasPrefix("-") }
var config = AtticConfig.fromEnvironment(isDevelopment: isDevelopment)
config.runsServer = command == nil || command == "serve"

var env = try Environment.detect(arguments: arguments)
try LoggingSystem.bootstrap(from: &env)
// SQLite waits for its write lock on a thread, and the writer needs a thread to finish. By
// default there's one per CPU core, so enough waiters could keep the writer from ever letting
// go. This has room for every connection (two per core), and some for files and passwords.
NIOSingletons.blockingPoolThreadCountSuggestion = System.coreCount * 2 + 8
let app = try await Application.make(env)
do {
    do {
        try await configure(app, config: config)
    } catch where command == "restore" {
        guard try RestoreCommand.restoreWithoutIndex(arguments: arguments, config: config, reason: error) else { throw error }
        throw ExitCode(0)
    }
    try await app.execute()
} catch let exit as ExitCode {
    try? await app.asyncShutdown()
    Foundation.exit(exit.code)
} catch {
    app.logger.report(error: error)
    try? await app.asyncShutdown()
    throw error
}
try await app.asyncShutdown()
