import Foundation
import Network

/// The WebSocket server the iPhone connects to. It listens only on the Mac's tailnet address and on localhost
/// (plus the LAN when the config asks) and hands each connection to a `ClientConnection`; who may connect is decided
/// at its `hello` (`ConnectPolicy`).
@MainActor
final class HubServer {
    private var listeners: [String: NWListener] = [:]
    private let port: NWEndpoint.Port
    private let tailnet: TailnetGuard
    var onConnection: ((ClientConnection) -> Void)?
    private(set) var boundHosts: [String] = []

    init(port: Int, tailnet: TailnetGuard) {
        self.port = NWEndpoint.Port(rawValue: UInt16(port)) ?? 7870
        self.tailnet = tailnet
    }

    /// Binds to every address in `hosts` not yet bound, and drops listeners for addresses that went away.
    func bind(hosts: [String]) {
        for (host, listener) in listeners where !hosts.contains(host) {
            listener.cancel()
            listeners[host] = nil
            Log.info("server: stopped listening on \(host)")
        }
        for host in hosts where listeners[host] == nil {
            do {
                listeners[host] = try makeListener(host: host)
            } catch {
                Log.error("server: couldn't listen on \(host):\(port.rawValue): \(error)")
            }
        }
        boundHosts = listeners.keys.sorted()
    }

    func stop() {
        for listener in listeners.values { listener.cancel() }
        listeners.removeAll()
    }

    /// A listener's: WebSocket over TCP, on `host` only.
    static func parameters(host: String, port: NWEndpoint.Port) -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: port)
        if let tcp = parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 20
        }
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        // What the phone sends is small (taps, keys, clipboard text); a connection that hasn't said hello may send
        // far less (`ClientConnection.helloLimit`).
        websocket.maximumMessageSize = maximumMessageSize
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        return parameters
    }

    private func makeListener(host: String) throws -> NWListener {
        let listener = try NWListener(using: Self.parameters(host: host, port: port))
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: Log.info("server: listening on \(host):\(listener.port?.rawValue ?? 0)")
            case .failed(let error): Log.error("server: listener on \(host) failed: \(error)")
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                self?.accept(connection, via: host)
            }
        }
        listener.start(queue: .main)
        return listener
    }

    private func accept(_ connection: NWConnection, via host: String) {
        let remote = Self.remoteAddress(connection.endpoint)
        guard let remote, tailnet.isAllowedAddress(remote, via: host) else {
            Log.warn("server: refused \(remote ?? "an unknown address") on \(host): not from this Mac or its tailnet")
            connection.cancel()
            return
        }
        let client = ClientConnection(connection: connection, remote: remote, local: host)
        onConnection?(client)
        if !client.isClosed { client.start() }
    }

    /// The largest message the phone may send, in bytes.
    static let maximumMessageSize = 1024 * 1024

    nonisolated static func remoteAddress(_ endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let address): return "\(address)".components(separatedBy: "%").first
        case .ipv6(let address): return "\(address)".components(separatedBy: "%").first
        case .name(let name, _): return name
        @unknown default: return nil
        }
    }

    nonisolated static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}
