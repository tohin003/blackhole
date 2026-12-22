import Foundation
import Observation

/// The control connection to the Mac hub: requests with replies, and events the hub pushes. It tries each of the
/// Mac's addresses (MagicDNS name, then the tailnet IP) and remembers which one answered. A connection that goes
/// silent is dropped (`ControlWatch`).
@Observable
final class HubClient {
    enum State: Equatable {
        case idle
        case connecting
        case connected(host: String)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var latency: Duration?
    @ObservationIgnored var onEvent: ((String, JSONValue) -> Void)?
    @ObservationIgnored var onDisconnect: (() -> Void)?

    @ObservationIgnored private var session = URLSession(configuration: .default)
    @ObservationIgnored private var task: URLSessionWebSocketTask?
    @ObservationIgnored private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    @ObservationIgnored private var nextId = 1
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var watch = ControlWatch(at: .now)
    /// Requests waiting for an answer that may be large.
    @ObservationIgnored private var largeReplies: Set<Int> = []

    var isConnected: Bool {
        if case .connected = state { true } else { false }
    }

    var connectedHost: String? {
        if case .connected(let host) = state { host } else { nil }
    }

    /// Connects and says hello. Returns the hub's greeting.
    func connect(_ settings: HubSettings, device: String) async throws -> HelloResult {
        disconnect()
        generation += 1
        let attempt = generation
        state = .connecting
        var lastError: Error = WireError.failed("No address for the Mac is set.")
        for host in settings.hosts {
            guard attempt == generation else { throw CancellationError() }
            do {
                let hello = try await open(host: host, settings: settings, device: device, attempt: attempt)
                state = .connected(host: host)
                Task { await keepWatch(attempt: attempt) }
                return hello
            } catch {
                lastError = error
                task?.cancel(with: .goingAway, reason: nil)
                task = nil
            }
        }
        state = .failed(Self.describe(lastError))
        throw lastError
    }

    private func open(host: String, settings: HubSettings, device: String, attempt: Int) async throws -> HelloResult {
        guard let url = URL(string: "ws://\(host.contains(":") ? "[\(host)]" : host):\(settings.port)/") else {
            throw WireError.badRequest("Bad address \(host)")
        }
        var urlRequest = URLRequest(url: url, timeoutInterval: 6)
        if !settings.token.isEmpty {
            urlRequest.setValue("Bearer \(settings.token)", forHTTPHeaderField: WireProtocol.authorizationHeader)
        }
        let task = session.webSocketTask(with: urlRequest)
        task.maximumMessageSize = 48 * 1024 * 1024
        self.task = task
        watch = ControlWatch(at: .now)
        task.resume()
        Task { await receiveLoop(task, attempt: attempt) }
        let hello: HelloResult = try await request(Method.hello,
                                                   HelloParams(channel: "control", device: device,
                                                               token: settings.token.isEmpty ? nil : settings.token,
                                                               appExpires: SigningInfo.expiration, platform: "iOS"),
                                                   timeout: .seconds(6))
        return hello
    }

    func disconnect() {
        generation += 1
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        failAll(WireError.unanswered("Disconnected."))
        if state != .idle { state = .idle }
    }

    // MARK: Requests

    func request<P: Encodable, R: Decodable>(_ method: String, _ params: P, timeout: Duration = .seconds(25)) async throws -> R {
        let value = try await raw(method, params: try JSONValue(encoding: params), timeout: timeout)
        do {
            return try value.decode(R.self)
        } catch {
            throw WireError.unanswered("The Mac's reply to \(method) wasn't understood: \(error.localizedDescription)")
        }
    }

    func send<P: Encodable>(_ method: String, _ params: P) async throws {
        let _: OKResult = try await request(method, params)
    }

    func raw(_ method: String, params: JSONValue?, timeout: Duration) async throws -> JSONValue {
        guard let task, isConnected || method == Method.hello else { throw WireError.failed("Not connected to this Mac.") }
        let id = nextId
        nextId += 1
        let frame = ClientFrame(id: id, method: method, params: params)
        let data = try WireCoding.encoder.encode(frame)
        // The Mac's clipboard can be large, and nothing shows of a message until all of it is here.
        let reply = method == Method.macClipboardGet ? ControlWatch.largeReply : 0
        let limit = ControlWatch.limit(timeout, bytes: data.count + reply)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            if reply > 0 { largeReplies.insert(id) }
            watch.sending(data.count)
            task.send(.string(String(decoding: data, as: UTF8.self))) { [weak self] error in
                guard let error else { return }
                Task { @MainActor in self?.resolve(id, .failure(error)) }
            }
            Task { [weak self] in
                try? await Task.sleep(for: limit)
                self?.resolve(id, .failure(WireError.unanswered("The Mac didn't answer in time.")))
            }
        }
    }

    private func resolve(_ id: Int, _ result: Result<JSONValue, Error>) {
        largeReplies.remove(id)
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(with: result)
    }

    private func failAll(_ error: Error) {
        let waiting = pending
        pending.removeAll()
        largeReplies.removeAll()
        for continuation in waiting.values { continuation.resume(throwing: error) }
    }

    // MARK: Receiving

    private func receiveLoop(_ task: URLSessionWebSocketTask, attempt: Int) async {
        while attempt == generation {
            do {
                let message = try await task.receive()
                if attempt == generation { watch.received(at: .now) }
                let data: Data
                switch message {
                case .string(let text): data = Data(text.utf8)
                case .data(let bytes): data = bytes
                @unknown default: continue
                }
                guard let frame = try? WireCoding.decoder.decode(ServerFrame.self, from: data) else { continue }
                if let id = frame.id {
                    if let error = frame.error {
                        resolve(id, .failure(error))
                    } else {
                        resolve(id, .success(frame.result ?? .null))
                    }
                } else if let event = frame.event {
                    onEvent?(event, frame.data ?? .null)
                }
            } catch {
                guard attempt == generation else { return }
                lost(error)
                return
            }
        }
    }

    /// The open connection failed or went silent: every request on it fails, and nothing is sent again.
    private func lost(_ error: Error) {
        failAll(error)
        if case .connected = state {
            state = .failed(Self.describe(error))
            onDisconnect?()
        }
    }

    /// Pings while connected, for the latency and as a sign of life, and drops a connection gone silent.
    private func keepWatch(attempt: Int) async {
        ping(attempt: attempt)
        while attempt == generation, isConnected {
            try? await Task.sleep(for: ControlWatch.tick)
            guard attempt == generation, isConnected else { return }
            switch watch.check(at: .now, expecting: largeReplies.isEmpty ? 0 : ControlWatch.largeReply) {
            case .wait:
                break
            case .ping:
                ping(attempt: attempt)
            case .dead:
                // Past this connection, so its receiving loop and pongs are ignored.
                generation += 1
                task?.cancel(with: .goingAway, reason: nil)
                task = nil
                lost(WireError.unanswered("The Mac stopped answering."))
            }
        }
    }

    private func ping(attempt: Int) {
        let start = ContinuousClock.now, mark = watch.sent
        task?.sendPing { [weak self] error in
            guard error == nil else { return }
            Task { @MainActor in
                guard let self, attempt == self.generation else { return }
                let now = ContinuousClock.now
                self.watch.pong(after: mark, at: now)
                self.latency = now - start
            }
        }
    }

    static func describe(_ error: Error) -> String {
        if let wire = error as? WireError {
            return wire.code == WireError.unauthorized.code
                ? "This Mac doesn't link devices by itself. Open the pairing link from Blackhole's menu on the Mac."
                : wire.message
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorBadServerResponse: return "Your Mac refused the pairing token."
            case NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorNetworkConnectionLost:
                return "Can't reach it. Check that Tailscale is on here and on the Mac, and that the Mac is awake."
            case NSURLErrorNotConnectedToInternet: return "This iPhone is offline."
            default: break
            }
        }
        return error.localizedDescription
    }
}

nonisolated extension WireError {
    /// Made here, never sent by a Mac: the request went out and no answer came that can be read, so it may have been
    /// carried out.
    static func unanswered(_ message: String) -> WireError { WireError(code: "unanswered", message: message) }

    /// The Mac said no, or the request never went out: nothing was done. Any other error leaves that open.
    static func isRefusal(_ error: Error) -> Bool { (error as? WireError).map { $0.code != unanswered("").code } ?? false }
}

/// Whether a control connection is still alive, decided from the instants and byte counts handed to it. A path can die
/// with no error: then only the silence shows it.
nonisolated struct ControlWatch {
    typealias Instant = ContinuousClock.Instant
    enum Verdict: Equatable { case wait, ping, dead }

    static let tick: Duration = .seconds(1)
    static let pingEvery: Duration = .seconds(5)
    static let silence: Duration = .seconds(12)
    /// What an answer that may be large is allowed for.
    static let largeReply = 1 << 20

    /// How long `bytes` take on the slowest link allowed for, 25 KB/s.
    static func transferTime(_ bytes: Int) -> Duration { .seconds(Double(bytes) / 25_000) }
    /// A request's time limit: `timeout`, plus what its size needs.
    static func limit(_ timeout: Duration, bytes: Int) -> Duration { timeout + transferTime(bytes) }

    /// Bytes sent, and how many of them a pong has shown to have arrived.
    private(set) var sent = 0
    private var arrived = 0
    private var heard, checked, pinged: Instant

    init(at now: Instant) {
        (heard, checked, pinged) = (now, now, now)
    }

    mutating func sending(_ bytes: Int) { sent += bytes }
    /// Anything from the Mac is life.
    mutating func received(at now: Instant) { heard = now }

    /// The pong to a ping sent after `mark` bytes: they are all there, being ahead of it.
    mutating func pong(after mark: Int, at now: Instant) {
        arrived = max(arrived, mark)
        heard = now
    }

    /// Called every `tick`. `expecting`: the size of an answer still on its way.
    mutating func check(at now: Instant, expecting: Int = 0) -> Verdict {
        // A call this late means the app was suspended: that time isn't silence, so a fresh ping and a fresh wait.
        let resumed = now - checked > .seconds(3)
        checked = now
        if resumed {
            heard = now
        } else if now - heard > Self.silence + Self.transferTime(sent - arrived + expecting) {
            return .dead
        }
        guard resumed || now - pinged >= Self.pingEvery else { return .wait }
        pinged = now
        return .ping
    }
}
