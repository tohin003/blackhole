import Foundation

/// The Mac's sound for the phones that asked for it, each on a connection of its own so sound never waits behind a
/// screen frame. A phone whose sound connection set up UDP gets Opus in 10 ms frames over its session (sent ahead of
/// any picture). The rest get it over the WebSocket: AAC-ELD with each packet's capture time for phones from step 2
/// on (`ScreenAudioParams`), AAC-LC as before for older ones. One capture serves them all; it stops when the last one
/// leaves or the live screen is turned off.
@MainActor
final class AudioService {
    /// Opus over UDP: 48 kHz stereo, 10 ms frames, no magic cookie.
    static let opusFormat = MacAudioFormat(codec: TransportAudioFormat.opus.codec, sampleRate: Double(OpusFormat.sampleRate),
                                           channels: OpusFormat.channels, framesPerPacket: OpusFormat.frameSamples,
                                           magicCookie: Data())

    private var streamer: AudioStreamer?
    private var starting: Task<AudioStreamer, Error>?
    /// AAC over the WebSocket, each with the codec it takes and whether it takes capture times.
    private var listeners: [UUID: (client: ClientConnection, codec: String, timed: Bool)] = [:]
    private var sequence: UInt32 = 0
    /// Opus over UDP.
    private var opusListeners: [UUID: ClientConnection] = [:]
    private let outputs = AudioOutputs()
    /// The capture when it stopped by itself while phones still listen: whether it starts again by itself.
    private var recovery: CaptureRecovery<String>!
    private static let key = "sound"

    init(atTheMac: StopAtTheMac) {
        recovery = CaptureRecovery(atTheMac: atTheMac,
                                   tell: { _, paused in Log.info(paused.map { "sound: paused (\($0))" } ?? "sound: back") },
                                   drop: { [weak self] _ in self?.drop() },
                                   halt: { [weak self] in self?.halt() ?? [] },
                                   restart: { [weak self] _ in await self?.revive() })
    }

    /// Follows the live screen's switch: while it's off, no sound is captured either.
    var enabled = true {
        didSet { if !enabled { stopAll() } }
    }

    private var everyone: Bool { !listeners.isEmpty || !opusListeners.isEmpty }

    /// Starts sending the Mac's sound to a phone's sound connection; answers with how it's encoded: Opus when the
    /// connection's UDP session is up, else the best AAC the phone asked for (`ask`; nil from older phones: AAC-LC).
    func listen(client: ClientConnection, ask: ScreenAudioParams? = nil) async throws -> MacAudioFormat {
        guard enabled else {
            throw WireError(code: "screen_off", message: "The live screen is turned off in Blackhole.")
        }
        guard ScreenService.screenRecordingAllowed else {
            ScreenService.requestScreenRecording()
            throw WireError(code: "screen_recording",
                            message: "Allow Blackhole in System Settings › Privacy & Security › Screen & System Audio Recording, then try again.")
        }
        if let session = client.udp {
            listeners[client.id] = nil
            opusListeners[client.id] = client
            let snapshot = session.snapshot
            outputs.setOpus(client.id, session: session, path: snapshot.path, plan: snapshot.plan)
        } else {
            opusListeners[client.id] = nil
            outputs.removeOpus(client.id)
            // Until the capture says which codecs it has: the phone's first choice, else AAC-LC.
            listeners[client.id] = (client, ask?.codecs.first ?? MacAudioCodec.aacLC, ask?.timed == true)
            outputs.setCodecs(Set(listeners.values.map(\.codec)))
        }
        let streamer: AudioStreamer
        do {
            streamer = try await capture()
        } catch {
            forget(client)
            throw error
        }
        if opusListeners[client.id] != nil {
            Log.info("sound: \(client.device) gets Opus over UDP")
            return Self.opusFormat
        }
        // The phone's first choice that starts, else AAC-LC.
        var chosen: (codec: String, format: MacAudioFormat)?
        for codec in (ask?.codecs ?? []) + [MacAudioCodec.aacLC] where chosen == nil {
            if let format = await streamer.format(codec) { chosen = (codec, format) }
        }
        guard let (codec, chosenFormat) = chosen else { throw WireError.failed("The Mac's sound encoder couldn't start.") }
        var format = chosenFormat
        let timed = ask?.timed == true
        format.timed = timed ? true : nil
        if listeners[client.id] != nil { listeners[client.id] = (client, codec, timed) }
        outputs.setCodecs(Set(listeners.values.map(\.codec)))
        if ask != nil { Log.info("sound: \(client.device) gets \(codec)\(timed ? " with capture times" : "") over the WebSocket") }
        return format
    }

    /// The capture, started if it isn't running. Every caller waiting on one start gets the answer decided once it ends.
    private func capture() async throws -> AudioStreamer {
        if let streamer { return streamer }
        if let starting { return try await starting.value }
        guard recovery.mayStart else { throw WireError.stopped }
        let streamer = AudioStreamer(outputs: outputs)
        streamer.onPackets = { [weak self] packets in
            Task { @MainActor in self?.deliver(packets) }
        }
        streamer.onStop = { [weak self, weak streamer] error in
            Task { @MainActor in self?.stopped(streamer, error: error) }
        }
        let start = Task {
            do {
                try await streamer.start()
            } catch {
                if let wire = error as? WireError { throw wire }
                throw WireError.failed("The Mac's sound couldn't be captured: \(error.localizedDescription)")
            }
            // Everyone left, the live screen was turned off, or a person stopped a capture at the Mac (`halt` sees no
            // `streamer` yet) while it started. Nothing else holds a start, so it is always the current one.
            guard recovery.keeps(current: true, watched: enabled && everyone) else {
                await streamer.stop()
                throw recovery.mayStart ? WireError.failed("The Mac's sound was turned off.") : WireError.stopped
            }
            self.streamer = streamer
            recovery.started(Self.key)
            return streamer
        }
        starting = start
        defer { starting = nil }
        return try await start.value
    }

    func stopListening(client: ClientConnection) {
        guard forget(client), !everyone else { return }
        stopCapture()
    }

    /// Takes a phone off both lists; true if it was on one.
    @discardableResult
    private func forget(_ client: ClientConnection) -> Bool {
        let wasAAC = listeners.removeValue(forKey: client.id) != nil
        let wasOpus = opusListeners.removeValue(forKey: client.id) != nil
        outputs.removeOpus(client.id)
        outputs.setCodecs(Set(listeners.values.map(\.codec)))
        return wasAAC || wasOpus
    }

    /// The live screen was turned off: the phones see that and stop asking.
    func stopAll() {
        listeners.removeAll()
        opusListeners.removeAll()
        outputs.removeAll()
        stopCapture()
    }

    private func stopCapture() {
        recovery.reset()
        guard let streamer else { return }
        self.streamer = nil
        Task { await streamer.stop() }
    }

    /// The capture ended by itself: `recovery` decides from the error whether it starts again (the lid closed, the
    /// display slept: ScreenCaptureKit captures sound only with a display), stays stopped (a person stopped it at the
    /// Mac), or its phones ask again. The phones stay listening meanwhile.
    private func stopped(_ streamer: AudioStreamer?, error: Error?) {
        guard let streamer, streamer === self.streamer else { return }
        self.streamer = nil
        recovery.stopped(Self.key, error: error, watched: everyone)
    }

    /// A person stopped a capture at the Mac: the sound stops, its phones still listening. Taken off `streamer` first,
    /// so its end doesn't read as a stop of its own. Returns it if phones listen.
    private func halt() -> [String] {
        guard let streamer else { return [] }
        self.streamer = nil
        Task { await streamer.stop() }
        return everyone ? [Self.key] : []
    }

    /// Closing the phones' sound connections makes them ask again.
    private func drop() {
        let gone = listeners.values.map(\.client) + Array(opusListeners.values)
        listeners.removeAll()
        opusListeners.removeAll()
        outputs.removeAll()
        for client in gone { client.close() }
    }

    /// A display may be back: a capture that had nothing to capture starts again.
    func displaysMayBeBack() {
        recovery.retry()
    }

    /// A phone's person asked for the live screen again (`screen.start`): a capture a person stopped at the Mac starts
    /// again too.
    func liveScreenAsked() {
        recovery.asked(Self.key)
    }

    /// Starts the capture again. Opus over UDP carries on from a new encoder; a phone taking AAC over the WebSocket has
    /// its sound connection closed, so it asks again and gets the new encoder's format.
    private func revive() async {
        guard streamer == nil, (try? await capture()) != nil else { return }
        // Each close goes through `stopListening`, which stops the capture if nobody is left.
        for listener in Array(listeners.values) { listener.client.close() }
    }

    /// One codec's packets to the phones taking it: as a timed message to those that asked for capture times, as the
    /// old untimed one to the rest.
    private func deliver(_ packets: AudioStreamer.Packets) {
        sequence &+= 1
        var timed: Data?
        var untimed: Data?
        for listener in listeners.values where listener.codec == packets.codec {
            if listener.timed, let captureTime = packets.captureTime {
                if timed == nil {
                    timed = TimedAudioMessage.make(sequence: sequence, captureTime: captureTime, packets: packets.packets)
                }
                if let timed { listener.client.sendAudio(timed) }
            } else {
                if untimed == nil { untimed = AudioPacketMessage.make(sequence: sequence, packets: packets.packets) }
                if let untimed { listener.client.sendAudio(untimed) }
            }
        }
    }

    // MARK: UDP

    /// A new target from a listener's session: its path or loss may have changed, and Opus follows.
    func mediaEvent(_ event: SenderEvent, from client: ClientConnection) {
        guard case .encoderTarget = event, opusListeners[client.id] === client, let session = client.udp else { return }
        let snapshot = session.snapshot
        outputs.setOpus(client.id, session: session, path: snapshot.path, plan: snapshot.plan)
    }

    /// A listener's UDP session ended: its sound has nowhere to go, so its connection closes and the phone asks again
    /// (over UDP if that works by then, else for AAC).
    func mediaEnded(_ client: ClientConnection) {
        guard opusListeners[client.id] === client else { return }
        client.close()
    }
}
