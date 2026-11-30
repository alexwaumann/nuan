import Foundation
import Logging
import NuanServer
import Vapor

/// `swift run nuan-server` serves on 127.0.0.1:8080 (`serve --hostname 0.0.0.0 --port 8080` to
/// change it). Other commands: devices, set-plan, grant-voice, revoke-voice, usage,
/// generate-samples, migrate. Reads `.env` from the working directory (run it from `server/`).
@main
enum Entry {
    static func main() async throws {
        var env = try Environment.detect()
        try LoggingSystem.bootstrap(from: &env)
        let app = try await Application.make(env)
        do {
            try await configure(app, ServerSetup.fromEnvironment())
            try await app.execute()
        } catch {
            // Vapor has already logged command errors; print configuration problems, exit non-zero.
            if let e = error as? ConfigurationError { FileHandle.standardError.write(Data("\(e)\n".utf8)) }
            try? await app.asyncShutdown()
            exit(1)
        }
        try await app.asyncShutdown()
    }
}
