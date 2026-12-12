import Foundation
import NIOCore
import NIOPosix

/// Which port Attic serves HTTPS on at home: 443, unless the NAS's own web interface
/// already has it (Synology DSM does), then 8443. Found by the wizard, so nobody has to set it.
enum HTTPSPort {
    struct Suggestion: Encodable, Sendable, Equatable {
        var port: Int
        var reason: Reason
    }

    enum Reason: String, Encodable, Sendable {
        /// 443 was free.
        case free
        /// Something on the NAS already answers on 443.
        case taken
        /// Chosen earlier in the wizard.
        case chosen
        /// Set by `ATTIC_HTTPS_PORT`, as with Docker port mapping.
        case fixed
    }

    static let preferred = 443
    static let fallback = 8443

    static func suggestion(
        config: AtticConfig, settings: ServerSettings, isInUse: (Int) async -> Bool,
    ) async -> Suggestion {
        if let fixed = config.httpsPort { return Suggestion(port: fixed, reason: .fixed) }
        if settings.setupStepsDone.contains("home-network") {
            return Suggestion(port: settings.httpsPort, reason: .chosen)
        }
        return await isInUse(self.preferred)
            ? Suggestion(port: self.fallback, reason: .taken)
            : Suggestion(port: self.preferred, reason: .free)
    }

    /// Whether something answers on `port` on this machine. With host networking that's the
    /// NAS itself.
    static func isListening(port: Int, on eventLoop: any EventLoop) async -> Bool {
        let bootstrap = ClientBootstrap(group: eventLoop).connectTimeout(.milliseconds(500))
        guard let channel = try? await bootstrap.connect(host: "127.0.0.1", port: port).get() else { return false }
        try? await channel.close()
        return true
    }
}
