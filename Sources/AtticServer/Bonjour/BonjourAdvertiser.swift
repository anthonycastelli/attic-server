import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import Vapor

/// Answers Multicast DNS questions about `_attic._tcp` and nothing else, so the apps find
/// the server whatever it's called. The machine's own responder (avahi on a NAS,
/// mDNSResponder on a Mac) keeps port 5353 and goes on announcing the host name; this
/// only adds the service, sharing the port through SO_REUSEADDR and SO_REUSEPORT.
///
/// So it never takes a unicast packet meant for that responder, the listening socket is
/// bound to the group address, and each interface's sending socket is connected to it
/// (a connected socket only receives from the address it's connected to).
actor BonjourAdvertiser {
    static let group = try! SocketAddress(ipAddress: "224.0.0.251", port: 5353)

    struct Interface: Equatable, Sendable {
        var name: String
        var address: [UInt8]
        var netmask: [UInt8]

        func contains(_ ip: [UInt8]) -> Bool {
            ip.count == 4 && (0 ..< 4).allSatisfy { ip[$0] & self.netmask[$0] == self.address[$0] & self.netmask[$0] }
        }
    }

    struct Sender: Sendable {
        var interface: Interface
        var channel: any Channel
    }

    /// What the query handler reads on the event loop.
    final class Shared: Sendable {
        let state = NIOLockedValueBox<(service: BonjourService?, senders: [Sender])>((nil, []))
    }

    private let eventLoopGroup: any EventLoopGroup
    private let logger: Logger
    private let shared = Shared()
    private var listener: (any Channel)?
    private var interfaces: [Interface] = []
    private var service: BonjourService?

    init(eventLoopGroup: any EventLoopGroup, logger: Logger) {
        self.eventLoopGroup = eventLoopGroup
        self.logger = logger
    }

    /// Starts, changes or (with nil) stops the advertisement. Cheap to call when nothing changed.
    func advertise(_ service: BonjourService?) async {
        let interfaces = service == nil ? [] : Self.lanInterfaces()
        guard service != self.service || interfaces != self.interfaces else { return }
        if let old = self.service { await self.goodbye(old) }
        await self.close()
        self.service = service
        guard let service, !interfaces.isEmpty else { return }
        do {
            try await self.open(interfaces)
        } catch {
            self.logger.warning("Not announcing Attic on the network: \(error)")
            await self.close()
            return
        }
        self.shared.state.withLockedValue { $0.service = service }
        self.logger.info("Announcing \(service.instance) as _attic._tcp on \(interfaces.map(\.name).joined(separator: ", "))")
        // RFC 6762 §8.3: at least two announcements, a second apart.
        await self.announce(service)
        try? await Task.sleep(for: .seconds(1))
        if self.service == service { await self.announce(service) }
    }

    func stop() async {
        await self.advertise(nil)
    }

    private func announce(_ service: BonjourService) async {
        for sender in self.shared.state.withLockedValue(\.senders) {
            try? await sender.channel.writeAndFlush(ByteBuffer(bytes: service.announcement(address: sender.interface.address)))
        }
    }

    /// Tells caches to drop the old records before they're replaced or withdrawn.
    private func goodbye(_ service: BonjourService) async {
        for sender in self.shared.state.withLockedValue(\.senders) {
            try? await sender.channel.writeAndFlush(ByteBuffer(bytes: service.announcement(address: sender.interface.address, goodbye: true)))
        }
    }

    private func open(_ interfaces: [Interface]) async throws {
        let shared = self.shared
        let listener = try await DatagramBootstrap(group: self.eventLoopGroup)
            .channelOption(.socketOption(.so_reuseaddr), value: 1)
            .channelOption(.socketOption(.so_reuseport), value: 1)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(QueryHandler(shared: shared))
                }
            }
            .bind(to: Self.group)
            .get()
        self.listener = listener
        self.interfaces = interfaces
        guard let multicast = listener as? any MulticastChannel else { throw BonjourError.noMulticast }
        var senders: [Sender] = []
        for interface in interfaces {
            let address = try SocketAddress(packedIPAddress: ByteBuffer(bytes: interface.address), port: 5353)
            guard let device = try System.enumerateDevices().first(where: { $0.name == interface.name && $0.address?.ipAddress == address.ipAddress })
            else { continue }
            do {
                try await multicast.joinGroup(Self.group, device: device).get()
                // The wildcard address: macOS won't let a second user bind the interface's
                // own address beside mDNSResponder. The interface comes from IP_MULTICAST_IF.
                let channel = try await DatagramBootstrap(group: self.eventLoopGroup)
                    .channelOption(.socketOption(.so_reuseaddr), value: 1)
                    .channelOption(.socketOption(.so_reuseport), value: 1)
                    .bind(to: SocketAddress(ipAddress: "0.0.0.0", port: 5353))
                    .get()
                guard case let .v4(v4) = address, let options = channel as? any SocketOptionProvider else {
                    try? await channel.close()
                    continue
                }
                try await options.setIPMulticastIF(v4.address.sin_addr).get()
                // The future-returning overload, which both platforms have (Linux has no async one here).
                try await (channel.setOption(.ipOption(.ip_multicast_ttl), value: 255) as EventLoopFuture<Void>).get()
                try await (channel.setOption(.ipOption(.ip_multicast_loop), value: 1) as EventLoopFuture<Void>).get()
                // Connected, it sends to the group and receives nothing.
                try await channel.connect(to: Self.group).get()
                senders.append(Sender(interface: interface, channel: channel))
            } catch {
                self.logger.debug("Not announcing on \(interface.name): \(error)")
            }
        }
        guard !senders.isEmpty else { throw BonjourError.noInterfaces }
        self.shared.state.withLockedValue { $0.senders = senders }
    }

    private func close() async {
        let senders = self.shared.state.withLockedValue { state in
            defer { state = (nil, []) }
            return state.senders
        }
        for sender in senders { try? await sender.channel.close() }
        try? await self.listener?.close()
        self.listener = nil
        self.interfaces = []
    }

    /// The IPv4 interfaces on the home network: private addresses that take multicast, and
    /// not loopback, Tailscale or a point-to-point link.
    static func lanInterfaces() -> [Interface] {
        guard let devices = try? System.enumerateDevices() else { return [] }
        var result: [Interface] = []
        for device in devices where device.multicastSupported && device.pointToPointDestinationAddress == nil {
            guard case let .v4(address)? = device.address, case let .v4(mask)? = device.netmask,
                  let ip = device.address?.ipAddress, Web.isPrivateAddress(ip),
                  !ip.hasPrefix("127."), !Self.isTailscale(ip)
            else { continue }
            let interface = Interface(name: device.name, address: Self.bytes(address.address.sin_addr), netmask: Self.bytes(mask.address.sin_addr))
            if !result.contains(where: { $0.address == interface.address }) { result.append(interface) }
        }
        return result
    }

    static func isTailscale(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64 ... 127).contains(parts[1])
    }

    static func bytes(_ address: in_addr) -> [UInt8] {
        withUnsafeBytes(of: address.s_addr) { Array($0) }
    }

    enum BonjourError: Error {
        case noMulticast
        case noInterfaces
    }
}

/// Reads questions arriving at the group address and answers the ones about Attic on the
/// interface they came in on.
private final class QueryHandler: ChannelInboundHandler, Sendable {
    typealias InboundIn = AddressedEnvelope<ByteBuffer>

    let shared: BonjourAdvertiser.Shared

    init(shared: BonjourAdvertiser.Shared) {
        self.shared = shared
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let envelope = self.unwrapInboundIn(data)
        // One-shot ("legacy unicast") resolvers ask from another port and want a unicast
        // reply, which a socket bound to the group can't send; they're rare enough to skip.
        guard envelope.remoteAddress.port == 5353,
              let bytes = envelope.data.getBytes(at: envelope.data.readerIndex, length: envelope.data.readableBytes),
              let query = DNSMessage.parse(bytes), !query.isResponse
        else { return }
        let (service, senders) = self.shared.state.withLockedValue { ($0.service, $0.senders) }
        guard let service else { return }
        var source: [UInt8] = []
        if case let .v4(address) = envelope.remoteAddress { source = BonjourAdvertiser.bytes(address.address.sin_addr) }
        let local = senders.filter { $0.interface.contains(source) }
        for sender in local.isEmpty ? senders : local {
            guard let response = service.response(to: query, address: sender.interface.address) else { continue }
            sender.channel.writeAndFlush(ByteBuffer(bytes: response), promise: nil)
        }
    }
}

extension Application {
    private struct BonjourKey: StorageKey {
        typealias Value = BonjourAdvertiser
    }

    var bonjour: BonjourAdvertiser {
        if let advertiser = self.storage[BonjourKey.self] { return advertiser }
        let advertiser = BonjourAdvertiser(eventLoopGroup: self.eventLoopGroup, logger: self.logger)
        self.storage[BonjourKey.self] = advertiser
        return advertiser
    }

    /// The service to announce now, or nil before the wizard has set up HTTPS.
    func bonjourService() async throws -> BonjourService? {
        let settings = try await self.settings.current()
        guard settings.setupComplete || settings.setupStepsDone.contains("home-network") else { return nil }
        let host = SetupLifecycle.localName()
        let label = host.split(separator: ".").first.map(String.init) ?? host
        // The dev server has no Caddy: it serves plain HTTP on its own port.
        let port = self.attic.isDevelopment ? self.attic.httpPort : (self.attic.httpsPort ?? settings.httpsPort)
        var txt = ["id=\(self.identity.serverID.uuidString)", "name=\(settings.name)"]
        // The address the owner chose for home, which the apps try first.
        if let lanURL = settings.lanURL { txt.append("url=\(lanURL)") }
        return BonjourService(
            instance: "\(settings.name) (\(label))",
            host: host,
            port: UInt16(clamping: port),
            txt: txt,
            answersForHost: SetupLifecycle.localNameIsFallback,
        )
    }

    /// Brings the announcement in line with the settings.
    func syncBonjour() async {
        guard self.attic.runsServer, !self.attic.isTesting else { return }
        let service = try? await self.bonjourService()
        await self.bonjour.advertise(service)
    }
}

/// Announces the server once it's up, and keeps the announcement current: the server's
/// name, its port and the network's addresses can all change while it runs.
struct BonjourLifecycle: LifecycleHandler {
    private let task = NIOLockedValueBox<Task<Void, Never>?>(nil)

    func didBootAsync(_ application: Application) async throws {
        guard !application.attic.isTesting else { return }
        self.task.withLockedValue {
            $0 = Task {
                while !Task.isCancelled {
                    await application.syncBonjour()
                    try? await Task.sleep(for: .seconds(30))
                }
            }
        }
    }

    func shutdownAsync(_ application: Application) async {
        self.task.withLockedValue { $0?.cancel() }
        await application.bonjour.stop()
    }
}
