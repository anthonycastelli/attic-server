import AtticServer
import Logging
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
let app = try await Application.make(env)
do {
    try await configure(app, config: config)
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
