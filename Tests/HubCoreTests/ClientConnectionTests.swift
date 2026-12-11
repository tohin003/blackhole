import Foundation
import Network
import Testing

/// A phone's connection on a real loopback socket, with the hub's own listener settings: what it reads before hello,
/// and how it notices a phone that went quiet while holding keys.
@MainActor
@Suite("A phone's connection")
struct ClientConnectionTests {
    /// The hub's listener on 127.0.0.1, on a port of its own; each connection becomes a `ClientConnection`.
    @MainActor
    final class Hub {
        let listener: NWListener
        private(set) var clients: [ClientConnection] = []
        var frames: [ClientFrame] = []

        init(silenceLimit: Duration = .seconds(4)) throws {
            listener = try NWListener(using: HubServer.parameters(host: "127.0.0.1", port: .any))
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated {
                    let client = ClientConnection(connection: connection, remote: "127.0.0.1", local: "127.0.0.1",
                                                  silenceLimit: silenceLimit)
                    client.onFrame = { _, frame in self?.frames.append(frame) }
                    self?.clients.append(client)
                    client.start()
                }
            }
            listener.start(queue: .main)
        }

        func port() async throws -> NWEndpoint.Port {
            // On a port of its own, it says 0 until it is ready.
            try await ClientConnectionTests.until { (self.listener.port?.rawValue ?? 0) != 0 }
            return try #require(listener.port)
        }

        func client() async throws -> ClientConnection {
            try await ClientConnectionTests.until { !self.clients.isEmpty }
            return clients[0]
        }

        deinit { listener.cancel() }
    }

    /// Waits up to `limit` for `condition`; throws when it never holds.
    static func until(_ limit: Duration = .seconds(3), _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + limit
        while !condition() {
            guard ContinuousClock.now < end else { throw Timeout() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    struct Timeout: Error {}

    /// A client that speaks WebSocket by hand: the upgrade, then whatever bytes the test writes.
    static func raw(to port: NWEndpoint.Port) async throws -> NWConnection {
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        connection.start(queue: .main)
        let upgrade = "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
        connection.send(content: Data(upgrade.utf8), completion: .idempotent)
        @MainActor final class Answer { var came = false }
        let answer = Answer()
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
            MainActor.assumeIsolated { answer.came = true }
        }
        try await until { answer.came }
        return connection
    }

    /// A client's text frame (masked with a zero key) that says it carries `declared` bytes, with `payload` as the first.
    static func frame(_ payload: Data, declared: Int? = nil) -> Data {
        let length = declared ?? payload.count
        var frame = Data([0x81])
        switch length {
        case ..<126:
            frame.append(0x80 | UInt8(length))
        case ..<65_536:
            frame.append(0x80 | 126)
            withUnsafeBytes(of: UInt16(length).bigEndian) { frame.append(contentsOf: $0) }
        default:
            frame.append(0x80 | 127)
            withUnsafeBytes(of: UInt64(length).bigEndian) { frame.append(contentsOf: $0) }
        }
        frame.append(contentsOf: [0, 0, 0, 0])
        return frame + payload
    }

    /// `{"id":1,"method":"ping"}`, padded with spaces to `size` bytes.
    static func ping(size: Int) -> Data {
        let json = Data(#"{"id":1,"method":"ping"}"#.utf8)
        return json + Data(repeating: 0x20, count: size - json.count)
    }

    // MARK: Before hello

    @Test func aLargeMessageBeforeHelloIsRefusedBeforeItAllArrives() async throws {
        let hub = try Hub()
        let phone = try await Self.raw(to: try await hub.port())
        defer { phone.cancel() }
        // It says 600 000 bytes are coming and sends a sixth of them; the rest never comes. Read whole, the message
        // would sit in the hub until it did.
        phone.send(content: Self.frame(Data(repeating: 0x20, count: 100_000), declared: 600_000), completion: .idempotent)
        let client = try await hub.client()
        try await Self.until { client.isClosed }
        #expect(hub.frames.isEmpty)
    }

    @Test func aHelloOfTheMostAllowedStillArrives() async throws {
        let hub = try Hub()
        let phone = try await Self.raw(to: try await hub.port())
        defer { phone.cancel() }
        phone.send(content: Self.frame(Self.ping(size: ClientConnection.helloLimit)), completion: .idempotent)
        try await Self.until { hub.frames.count == 1 }
        #expect(hub.frames.first?.method == Method.ping)
        #expect(try await hub.client().isClosed == false)

        // One byte more is refused.
        let second = try await Self.raw(to: try await hub.port())
        defer { second.cancel() }
        second.send(content: Self.frame(Self.ping(size: ClientConnection.helloLimit + 1)), completion: .idempotent)
        try await Self.until { hub.clients.count == 2 && hub.clients[1].isClosed }
        #expect(hub.frames.count == 1)
    }

    @Test func afterHelloALargeMessageArrivesWhole() async throws {
        let hub = try Hub()
        let phone = try await Self.raw(to: try await hub.port())
        defer { phone.cancel() }
        let client = try await hub.client()
        client.identify(channel: .control, device: "test")
        let text = String(repeating: "x", count: 300_000)
        let json = try WireCoding.encoder.encode(ClientFrame(id: 7, method: Method.macClipboardSet,
                                                             params: try JSONValue(encoding: ClipboardText(text: text))))
        phone.send(content: Self.frame(json), completion: .idempotent)
        try await Self.until { hub.frames.count == 1 }
        #expect(try hub.frames.first?.params?.decode(ClipboardText.self).text == text)
    }

    // MARK: Waiting for hello

    typealias Waiting = [(remote: String, opened: ContinuousClock.Instant, lan: Bool)]
    static let start = ContinuousClock.now
    static func at(_ second: Int) -> ContinuousClock.Instant { start + .seconds(second) }
    static func from(_ remote: String, _ seconds: [Int], lan: Bool = false) -> Waiting {
        seconds.map { (remote: remote, opened: at($0), lan: lan) }
    }

    @Test func aNewcomerTakesTheSlotOfTheOldestFromTheAddressHoldingTheMost() {
        // 32 wait: one address holds 8, six others hold 4 each and opened earlier.
        var waiting = Self.from("100.64.0.9", Array(10..<18))
        for address in 0..<6 { waiting += Self.from("100.64.1.\(address)", Array(0..<4)) }
        let index = ClientConnection.toClose(forNewcomerFrom: "100.64.0.2", waiting: waiting)
        #expect(index.map { waiting[$0].remote } == "100.64.0.9")
        #expect(index.map { waiting[$0].opened } == Self.at(10), "its oldest")
        // One fewer: there is room, and nobody is closed.
        #expect(ClientConnection.toClose(forNewcomerFrom: "100.64.0.2", waiting: Array(waiting.dropLast())) == nil)
    }

    @Test func whenSeveralAddressesHoldTheMostTheOldestOfThemGoes() {
        // Twenty addresses hold one each (the oldest of all among them); two hold six each.
        var waiting = Waiting()
        for address in 0..<20 { waiting += Self.from("100.64.2.\(address)", [address]) }
        waiting += Self.from("100.64.0.5", Array(30..<36))
        waiting += Self.from("100.64.0.6", [25, 27, 29, 31, 33, 35])
        let index = ClientConnection.toClose(forNewcomerFrom: "100.64.3.1", waiting: waiting)
        #expect(index.map { waiting[$0].remote } == "100.64.0.6")
        #expect(index.map { waiting[$0].opened } == Self.at(25))
    }

    @Test func aFloodFromTheLANNeverClosesAPhoneWaitingOnTheTailnet() {
        // The phone opened first, on the tailnet; a LAN host with 31 address aliases waits with one each: every
        // address holds one, so the phone ties for the most and is the oldest.
        var waiting = Self.from("100.64.0.2", [0])
        for alias in 1...31 { waiting += Self.from("192.168.1.\(alias)", [alias], lan: true) }
        let index = ClientConnection.toClose(forNewcomerFrom: "192.168.1.40", waiting: waiting)
        #expect(index.map { waiting[$0].lan } == true, "a LAN one goes")
        #expect(index.map { waiting[$0].opened } == Self.at(1), "the oldest of them")
        // Loopback counts as the tailnet does.
        waiting[0] = (remote: "127.0.0.1", opened: Self.at(0), lan: false)
        #expect(ClientConnection.toClose(forNewcomerFrom: "192.168.1.40", waiting: waiting).map { waiting[$0].lan } == true)
    }

    @Test func aNewcomerWhoseAddressIsFullClosesItsOwnOldest() {
        // Its address holds 8, the most one may; another holds 8 that opened earlier; there is room in all.
        var waiting = Self.from("100.64.0.8", Array(0..<8))
        waiting += Self.from("100.64.0.7", Array(10..<18))
        let index = ClientConnection.toClose(forNewcomerFrom: "100.64.0.7", waiting: waiting)
        #expect(index.map { waiting[$0].remote } == "100.64.0.7")
        #expect(index.map { waiting[$0].opened } == Self.at(10))
        // Below its limit, with room in all: nobody.
        #expect(ClientConnection.toClose(forNewcomerFrom: "100.64.0.7", waiting: Array(waiting.dropLast())) == nil)
    }

    // MARK: Going quiet

    @Test func aPhoneThatStopsAnsweringWhileHoldingKeysIsClosed() async throws {
        let hub = try Hub(silenceLimit: .milliseconds(400))
        // Speaks WebSocket but never answers a ping, as a phone that left the Wi-Fi or was suspended.
        let phone = try await Self.raw(to: try await hub.port())
        defer { phone.cancel() }
        let client = try await hub.client()
        client.identify(channel: .control, device: "test")
        client.watchForSilence(true)
        try await Self.until(.seconds(2)) { client.isClosed }
    }

    @Test func aPhoneThatAnswersPingsStaysWhileItHoldsKeys() async throws {
        let hub = try Hub(silenceLimit: .milliseconds(400))
        // The iPhone app's own kind of client, which answers pings by itself.
        let url = try #require(URL(string: "ws://127.0.0.1:\(try await hub.port().rawValue)/"))
        let phone = URLSession.shared.webSocketTask(with: url)
        phone.resume()
        defer { phone.cancel() }
        // Always reading, as the app's receive loop does.
        let reading = Task { while (try? await phone.receive()) != nil {} }
        defer { reading.cancel() }
        let client = try await hub.client()
        client.identify(channel: .control, device: "test")
        client.watchForSilence(true)
        try await Task.sleep(for: .milliseconds(1_500))
        #expect(!client.isClosed, "pinged about every 100 ms, it answered each time")
    }
}
