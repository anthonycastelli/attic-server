import AtticServer
import Logging
import Vapor

// `attic serve` (the default) runs the server. `--dev` runs it with fakes and seeded data.
var arguments = CommandLine.arguments
let isDevelopment = arguments.contains("--dev")
arguments.removeAll { $0 == "--dev" }

var env = try Environment.detect(arguments: arguments)
try LoggingSystem.bootstrap(from: &env)
let app = try await Application.make(env)
do {
    try await configure(app, config: .fromEnvironment(isDevelopment: isDevelopment))
    try await app.execute()
} catch {
    app.logger.report(error: error)
    try? await app.asyncShutdown()
    throw error
}
try await app.asyncShutdown()
