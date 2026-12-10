import Foundation

/// How long a few stages of the picture's and the input's way take on the Mac, for the log: the median and 95th
/// percentile of each since the last report, every 30 seconds while a phone watches. Recording is a lock and a store
/// into a fixed buffer, so it stays on.
final class StageTimes: @unchecked Sendable {
    enum Stage: Int, CaseIterable {
        /// A frame's capture time to the encoder's output.
        case encode
        /// The encoder's output to the frame handed to the sender.
        case handoff
        /// A phone's input received to its first event posted.
        case input

        var label: String {
            switch self {
            case .encode: "capture→encoded"
            case .handoff: "encoded→sender"
            case .input: "input received→posted"
            }
        }
    }

    static let shared = StageTimes()
    static let every: Duration = .seconds(30)
    /// Samples kept per stage between reports (30 s of 120 fps is 3,600 frames); past it, the newest replace the oldest.
    static let kept = 4096

    private let lock = NSLock()
    private var samples = [[Double]](repeating: [], count: Stage.allCases.count)
    private var counts = [Int](repeating: 0, count: Stage.allCases.count)
    private var lastReport: ContinuousClock.Instant?

    func record(_ stage: Stage, ms: Double) {
        lock.withLock {
            let index = stage.rawValue
            if samples[index].count < Self.kept {
                samples[index].append(ms)
            } else {
                samples[index][counts[index] % Self.kept] = ms
            }
            counts[index] += 1
        }
    }

    /// Since `start` (`DispatchTime`'s uptime nanoseconds).
    func record(_ stage: Stage, since start: UInt64) {
        let now = DispatchTime.now().uptimeNanoseconds
        record(stage, ms: now > start ? Double(now - start) / 1_000_000 : 0)
    }

    /// The report line, at most once every 30 s whoever asks (each video stream's own report does), and the samples
    /// start again; nil when none is due or nothing was recorded.
    func reportIfDue(now: ContinuousClock.Instant = .now) -> String? {
        let taken: [[Double]]? = lock.withLock {
            if let last = lastReport, now - last < Self.every { return nil }
            lastReport = now
            defer {
                samples = [[Double]](repeating: [], count: Stage.allCases.count)
                counts = [Int](repeating: 0, count: Stage.allCases.count)
            }
            return samples
        }
        guard let taken else { return nil }
        let parts = Stage.allCases.compactMap { stage -> String? in
            let sorted = taken[stage.rawValue].sorted()
            guard !sorted.isEmpty else { return nil }
            return String(format: "%@ p50 %.1f p95 %.1f ms (%ld)", stage.label, Self.percentile(sorted, 0.5),
                          Self.percentile(sorted, 0.95), sorted.count)
        }
        return parts.isEmpty ? nil : "stages: " + parts.joined(separator: "; ")
    }

    /// Nearest rank: the smallest value with at least `p` of the values at or below it.
    static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        sorted[max(0, min(sorted.count - 1, Int((p * Double(sorted.count)).rounded(.up)) - 1))]
    }
}
