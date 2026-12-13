import Crypto
import Foundation
import Vapor

/// The one-time token printed in the container log while the server is in setup mode.
/// Whoever can read the log owns the server; nobody else on the network can start setup.
actor SetupToken {
    private(set) var token: String?
    private(set) var expiresAt = Date.distantPast
    static let lifetime: TimeInterval = 24 * 3600

    /// `ATTC-7K4Q-92XF-M3LD`: no 0/O or 1/I to misread.
    static func generate() -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let groups = (0 ..< 3).map { _ in String((0 ..< 4).map { _ in letters.randomElement()! }) }
        return "ATTC-" + groups.joined(separator: "-")
    }

    @discardableResult
    func issue(now: Date = Date()) -> String {
        if let token, self.expiresAt > now { return token }
        let token = Self.generate()
        self.token = token
        self.expiresAt = now.addingTimeInterval(Self.lifetime)
        return token
    }

    func verify(_ candidate: String, now: Date = Date()) -> Bool {
        guard let token, self.expiresAt > now else { return false }
        let normalized = candidate.uppercased().replacingOccurrences(of: " ", with: "")
        return RandomToken.constantTimeEquals(normalized, token)
    }

    func clear() {
        self.token = nil
        self.handoffs = [:]
    }

    /// One-time tickets that carry an unlocked wizard from the plain-HTTP address to the
    /// HTTPS one, a different origin that the setup cookie doesn't reach.
    private var handoffs: [String: Date] = [:]
    static let handoffLifetime: TimeInterval = 15 * 60

    func issueHandoff(now: Date = Date()) -> String {
        self.handoffs = self.handoffs.filter { $0.value > now }
        let ticket = RandomToken.make()
        self.handoffs[ticket] = now.addingTimeInterval(Self.handoffLifetime)
        return ticket
    }

    func takeHandoff(_ ticket: String, now: Date = Date()) -> Bool {
        guard let expires = self.handoffs.removeValue(forKey: ticket) else { return false }
        return expires > now
    }
}

extension Application {
    private struct SetupTokenKey: StorageKey {
        typealias Value = SetupToken
    }

    var setupToken: SetupToken {
        if let token = self.storage[SetupTokenKey.self] { return token }
        let token = SetupToken()
        self.storage[SetupTokenKey.self] = token
        return token
    }

    /// Setup mode: the wizard hasn't finished and there's no owner yet to sign in.
    func isInSetupMode() async throws -> Bool {
        !(try await self.settings.current().setupComplete)
    }
}

/// Prints the setup token when the server starts in setup mode.
struct SetupLifecycle: LifecycleHandler {
    func didBootAsync(_ app: Application) async throws {
        guard !app.attic.isTesting else { return }
        let settings = try await app.settings.current()
        guard !settings.setupComplete else {
            if let lan = settings.lanURL { app.logger.notice("Attic \(app.attic.version) is running at \(lan)") }
            return
        }
        let token = await app.setupToken.issue()
        // In a container the interfaces are Docker's own, so the address would be one no
        // one else can reach: name the host instead.
        let host = Self.isInContainer ? "<this computer's address>" : (Self.lanAddress() ?? "attic.local")
        // Once HTTPS is set up the wizard carries on there; before that, plain HTTP is all
        // there is.
        let https = settings.setupStepsDone.contains("home-network") ? settings.lanURL : nil
        let address = https.map { $0 + "/setup" } ?? "http://\(host):\(app.attic.httpPort)/setup"
        for line in [
            "Attic \(app.attic.version) is running in setup mode",
            "Continue at \(address)" + (https == nil && Self.isInContainer ? ", using the port you published for 8080" : ""),
            "Setup token: \(token)",
            "The token expires in 24 hours",
        ] {
            app.logger.notice("\(line)")
        }
    }

    static var isInContainer: Bool {
        FileManager.default.fileExists(atPath: "/.dockerenv")
            || FileManager.default.fileExists(atPath: "/run/.containerenv")
    }

    /// The machine's own Bonjour name, like intersect.local. With host networking a container
    /// shares the host's name, which DSM, macOS and most Linux systems already announce.
    /// Falls back to attic.local when the name looks like a container id or isn't set.
    static func localName() -> String {
        self.hostLabel().map { $0 + ".local" } ?? "attic.local"
    }

    /// True when the machine's name is unusable and the server goes by attic.local, which
    /// nothing else announces: then the server's own responder answers for it.
    static var localNameIsFallback: Bool {
        self.hostLabel() == nil
    }

    private static func hostLabel() -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count) == 0 else { return nil }
        let full = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let label = (full.split(separator: ".").first.map(String.init) ?? "").lowercased()
        let isContainerID = label.count == 12 && label.allSatisfy(\.isHexDigit)
        guard !label.isEmpty, label != "localhost", !isContainerID,
              label.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        return label
    }

    /// The first private IPv4 address, for the log line.
    static func lanAddress() -> String? {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return nil }
        defer { freeifaddrs(addresses) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = pointer.pointee.ifa_addr, Int32(address.pointee.sa_family) == AF_INET else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if Web.isPrivateAddress(ip), !ip.hasPrefix("127.") { return ip }
        }
        return nil
    }
}
