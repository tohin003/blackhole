import Foundation
import Testing

/// The whole transport (packetizer, parity, pacer, resends, rate control, assembler) between the hub's sender and the
/// phone's receiver over emulated paths. Simulated time, so the runs are exact and fast; every measured number is
/// printed with "TRANSPORT-METRIC".
@Suite("Transport over an emulated network")
struct TransportSimulationTests {
    private static func percentile(_ sorted: [Int64], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        return Double(sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * fraction))]) / 1000
    }

    /// A 5 Mbit/s bottleneck with a deep (500 ms) buffer for 10 s, then 2 Mbit/s: the delay-based estimate should
    /// find the capacity within a few seconds without filling the buffer, and back off within about a second.
    @Test func rateControlFindsFiveMegabitsAndBacksOffWhenItDropsToTwo() throws {
        let start: Int64 = 1_000_000
        let drop: Int64 = 11_000_000
        let end: Int64 = 17_000_000
        var forward = EmulatedLink.Config()
        forward.capacity = { $0 < drop ? 5_000_000 : 2_000_000 }
        forward.delay = 20_000
        forward.jitter = 1_000
        forward.queueLimit = 500_000
        var backward = EmulatedLink.Config()
        backward.delay = 20_000
        let simulation = try TransportSimulation(profile: .profile(for: .direct), forward: forward, backward: backward,
                                                 seed: 1)
        simulation.run(until: end)

        let settled = try #require(simulation.firstTarget(after: start) { $0 >= 4_000_000 }) - start
        let utilization = simulation.forward.throughput(from: 4_000_000, to: drop) / 5_000_000
        let steady = simulation.forward.queueDelays(from: 4_000_000, to: drop)
        let backedOff = try #require(simulation.firstTarget(after: drop) { $0 <= 2_200_000 }) - drop
        let lastLongQueue = simulation.forward.queueDelays.last { $0.time >= drop && $0.delay >= 50_000 }?.time ?? drop
        let afterUtilization = simulation.forward.throughput(from: drop + 2_000_000, to: end) / 2_000_000
        let after = simulation.forward.queueDelays(from: drop + 2_000_000, to: end)
        let peak = Double(simulation.forward.queueDelays(from: drop, to: end).last ?? 0) / 1000
        reportMetric(String(format: "5 Mbit/s link: target ≥ 4 Mbit/s after %.2f s; mean target %.2f Mbit/s; delivered "
            + "%.1f%% of capacity (4–11 s); queue delay p50 %.1f ms, p95 %.1f ms, max %.1f ms",
                            Double(settled) / 1e6, simulation.meanTarget(from: 4_000_000, to: drop) / 1e6,
                            utilization * 100, Self.percentile(steady, 0.5), Self.percentile(steady, 0.95),
                            Self.percentile(steady, 1)))
        reportMetric(String(format: "drop to 2 Mbit/s: target ≤ 2.2 Mbit/s after %.2f s; queue under 50 ms again after "
            + "%.2f s (peak %.0f ms); then delivered %.1f%% of capacity, mean target %.2f Mbit/s, queue p50 %.1f ms, "
            + "p95 %.1f ms; frames dropped at the hub %ld, loss drops %ld",
                            Double(backedOff) / 1e6, Double(lastLongQueue - drop) / 1e6, peak, afterUtilization * 100,
                            simulation.meanTarget(from: drop + 2_000_000, to: end) / 1e6, Self.percentile(after, 0.5),
                            Self.percentile(after, 0.95), simulation.dropsAtSender, simulation.forward.stats.queueDrops))
        #expect(settled <= 4_000_000, "near capacity within a few seconds")
        #expect(utilization >= 0.75 && utilization <= 1.0)
        #expect(Self.percentile(steady, 0.5) <= 40, "low queuing delay")
        #expect(Self.percentile(steady, 0.95) <= 120)
        #expect(backedOff <= 1_200_000, "backs off within about a second")
        #expect(afterUtilization >= 0.7)
        #expect(Self.percentile(after, 0.95) <= 150)
    }

    /// Direct path, 40 ms round trip, 3% random loss both ways, no parity: resends, each sent twice, get the frames
    /// shown by their deadline. One run's share swings by a point or two with its losses, so the mean of ten counts.
    /// Sharp's floor is lower: at 20 Mbit/s its frames fill this 20 Mbit/s link, so a frame has more pieces to lose
    /// and its resends wait behind the picture.
    @Test(arguments: [(name: "Balanced", asked: 12_000_000, mean: 0.99, worst: 0.98),
                      (name: "Sharp", asked: 20_000_000, mean: 0.98, worst: 0.95)])
    func resendsSentTwiceCoverThreePercentLoss(_ run: (name: String, asked: Int, mean: Double, worst: Double)) throws {
        var link = EmulatedLink.Config()
        link.capacity = { _ in 20_000_000 }
        link.delay = 20_000
        link.jitter = 2_000
        link.loss = .random(0.03)
        var profile = PathProfile.profile(for: .direct)
        profile.maxBitrate = run.asked
        var shares: [Double] = []
        for seed in UInt64(1)...10 {
            let simulation = try TransportSimulation(profile: profile, forward: link, backward: link, seed: seed)
            simulation.run(until: 13_000_000)
            let plan = simulation.sender.plan
            let summary = simulation.summary(from: 2_000_000, to: 12_500_000, budget: plan.frameDeadline + link.delay)
            shares.append(summary.onTimeShare)
            #expect(plan.nack && plan.fec.ratio == 0, "direct Wi-Fi: resends, no parity")
            #expect(summary.corrupt == 0)
            #expect(summary.withResends > 0)
        }
        let worst = try #require(shares.min())
        reportMetric(String(format: "3%% loss, 40 ms RTT, direct, %@ (%.0f Mbit/s): on time %.2f%% on average over ten runs, "
            + "worst %.2f%%", run.name, Double(run.asked) / 1e6, Self.mean(shares) * 100, worst * 100))
        #expect(Self.mean(shares) >= run.mean)
        #expect(worst >= run.worst)
    }

    /// Peer relay, 60 ms round trip, 10% random loss both ways: parity rebuilds most damaged frames at once, resends
    /// most of the rest.
    @Test func tenPercentLossOnARelayIsCoveredByParityAndResends() throws {
        var link = EmulatedLink.Config()
        link.capacity = { _ in 10_000_000 }
        link.delay = 30_000
        link.jitter = 3_000
        link.loss = .random(0.10)
        let simulation = try TransportSimulation(profile: .profile(for: .peerRelay), forward: link, backward: link, seed: 4)
        simulation.sendsAudio = true
        simulation.run(until: 21_000_000)
        let plan = simulation.sender.plan
        let summary = simulation.summary(from: 2_000_000, to: 20_500_000, budget: plan.frameDeadline + link.delay)
        let stall = simulation.longestStall(from: 2_000_000, to: 20_500_000)
        let sound = Double(simulation.audioFramesReceived) / Double(max(simulation.audioFramesSent, 1))
        reportMetric("10% loss, 60 ms RTT, peer relay: \(summary); parity ratio \(plan.fec.ratio), resends \(plan.nack); "
            + "deadline \(plan.frameDeadline / 1000) ms; longest stall \(stall / 1000) ms; pieces rebuilt "
            + "\(simulation.receiver.stats.fecRecovered); resends \(simulation.sender.stats.retransmissions); sound frames "
            + String(format: "%.1f%% (%ld of them from copies)", sound * 100,
                     simulation.receiver.stats.audioFramesFromRedundancy))
        #expect(plan.fec.ratio >= 0.15, "parity follows the loss")
        #expect(plan.nack)
        #expect(summary.onTimeShare >= 0.95, "most frames saved")
        #expect(summary.withRecovery > 0 && summary.withResends > 0)
        #expect(summary.corrupt == 0)
        #expect(sound >= 0.97, "one copy per packet brings most lost sound back")
    }

    /// Cellular with bursts of loss (3% overall, 3 packets at a time, both ways) on a direct path: light parity plus
    /// resends. A burst of 3 defeats a block's single parity piece and sometimes a resend too, so a few frames (2–5 of
    /// ≈1,100 across seeds and versions) are lost, and each costs a refresh round trip (≈16 frames at 60 fps); the
    /// test holds that to ≥95% on time and a worst freeze under 0.4 s.
    @Test func burstyCellularLoss() throws {
        var link = EmulatedLink.Config()
        link.capacity = { _ in 8_000_000 }
        link.delay = 35_000
        link.jitter = 8_000
        link.loss = .bursty(meanLoss: 0.03, meanBurst: 3)
        let simulation = try TransportSimulation(profile: .profile(for: .direct), network: .cellular, forward: link,
                                                 backward: link, seed: 5)
        simulation.run(until: 21_000_000)
        let plan = simulation.sender.plan
        let summary = simulation.summary(from: 2_000_000, to: 20_500_000, budget: plan.frameDeadline + link.delay)
        let stall = simulation.longestStall(from: 2_000_000, to: 20_500_000)
        reportMetric("bursty 3% loss (bursts of 3), 70 ms RTT, cellular direct: \(summary); parity ratio "
            + "\(plan.fec.ratio); longest stall \(stall / 1000) ms; loss drops \(simulation.forward.stats.lossDrops)")
        #expect(plan.fec.ratio >= 0.1, "cellular gets parity even on a direct path")
        #expect(summary.onTimeShare >= 0.95)
        #expect(stall < 400_000, "no long freeze")
        #expect(summary.corrupt == 0)
    }

    /// DERP: a 300 ms round trip, 5% loss, a 3 Mbit/s path: the profile caps the rate at 2 Mbit/s and 30 fps, and
    /// parity carries the load since resends can't arrive in time.
    @Test func derpLeansOnParityUnderTwoMegabits() throws {
        var link = EmulatedLink.Config()
        link.capacity = { _ in 3_000_000 }
        link.delay = 150_000
        link.jitter = 10_000
        link.loss = .random(0.05)
        let simulation = try TransportSimulation(profile: .profile(for: .derp), forward: link, backward: link, seed: 6)
        simulation.run(until: 21_000_000)
        let plan = simulation.sender.plan
        let summary = simulation.summary(from: 3_000_000, to: 20_000_000, budget: plan.frameDeadline + link.delay)
        let stall = simulation.longestStall(from: 3_000_000, to: 20_000_000)
        let highest = simulation.targets.map(\.bitrate).max() ?? 0
        reportMetric("DERP, 5% loss, 300 ms RTT: \(summary); parity ratio \(plan.fec.ratio), resends \(plan.nack); "
            + "highest target \(highest / 1000) kbit/s; longest stall \(stall / 1000) ms; refresh requests "
            + "\(simulation.refreshRequests)")
        #expect(!plan.nack, "resends can't arrive in time at 300 ms")
        #expect(plan.fec.ratio >= 0.2)
        #expect(highest <= 2_000_000)
        #expect(summary.deliveredShare >= 0.9)
        #expect(summary.corrupt == 0)
    }

    // MARK: Dead spots, wandering links and steady ones

    /// A phone on a cellular path: 70 ms round trip, jitter and a little bursty loss, unless a test says otherwise.
    private static func cellular(_ capacity: @escaping (Int64) -> Double, delay: Int64 = 35_000, jitter: Int64 = 15_000,
                                 loss: EmulatedLink.Loss = .bursty(meanLoss: 0.005, meanBurst: 2),
                                 queueLimit: Int64 = 800_000) -> (forward: EmulatedLink.Config, backward: EmulatedLink.Config) {
        var forward = EmulatedLink.Config()
        forward.capacity = capacity
        forward.delay = delay
        forward.jitter = jitter
        forward.loss = loss
        forward.queueLimit = queueLimit
        var backward = EmulatedLink.Config()
        backward.delay = delay
        backward.jitter = jitter
        return (forward, backward)
    }

    private struct Phase {
        var utilization = 0.0
        var target = 0.0
        /// ms.
        var queue95 = 0.0
        var latencies: [Int64] = []
        var lost = 0
        var sent = 0
    }

    /// A screen by turns busy and still (4 small frames a second) until each of `ends` (s), starting busy: the busy
    /// phases. `mean` is the link's mean capacity.
    private static func busyPhases(_ link: (forward: EmulatedLink.Config, backward: EmulatedLink.Config), mean: Double,
                                   ends: [Int64], seed: UInt64) throws -> [Phase] {
        let simulation = try TransportSimulation(profile: .profile(for: .direct), network: .cellular, forward: link.forward,
                                                 backward: link.backward, seed: seed)
        var phases: [Phase] = []
        var from = simulation.now
        for (index, end) in ends.enumerated() {
            let busy = index.isMultiple(of: 2)
            simulation.fixedFrameSize = busy ? nil : 700
            simulation.framesPerSecond = busy ? 60 : 4
            let to = 1_000_000 + end * 1_000_000
            simulation.run(until: to)
            if busy {
                // The last second's frames may still be on their way.
                let summary = simulation.summary(from: from, to: to - 1_000_000, budget: 250_000)
                phases.append(Phase(utilization: simulation.forward.throughput(from: from, to: to) / mean,
                                    target: simulation.meanTarget(from: from, to: to),
                                    queue95: percentile(simulation.forward.queueDelays(from: from, to: to), 0.95),
                                    latencies: summary.latencies, lost: summary.lost, sent: summary.sent))
            }
            from = to
        }
        return phases
    }

    private static func latency95(_ phases: [Phase]) -> Double {
        percentile(phases.flatMap(\.latencies).sorted(), 0.95)
    }

    private static func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(values.count, 1)) }

    /// A quarter second of almost nothing every 5 s (a train, a lift, a handover). The rate used to stay where the dead
    /// spot left it: a phase used as little as 20% of the link.
    @Test(arguments: [4_000_000.0, 8_000_000.0], [UInt64(1), 2, 3, 4])
    func theRateComesBackAfterADeadSpot(capacity: Double, seed: UInt64) throws {
        let link = Self.cellular { $0 % 5_000_000 < 250_000 ? 200_000 : capacity }
        let phases = try Self.busyPhases(link, mean: capacity * 0.95 + 10_000, ends: [10, 30, 45, 65, 80], seed: seed)
        let used = phases.map(\.utilization)
        let latency = Self.latency95(phases)
        let lost = phases.map(\.lost).reduce(0, +)
        reportMetric("dead spots, \(Int(capacity / 1e6)) Mbit/s, seed \(seed): used "
            + used.map { String(format: "%.0f%%", $0 * 100) }.joined(separator: " ")
            + String(format: ", latency p95 %.0f ms, %ld of %ld frames lost", latency, lost, phases.map(\.sent).reduce(0, +)))
        #expect(used.allSatisfy { $0 >= 0.65 }, "every busy phase: \(used)")
        #expect(latency <= 170)
        #expect(lost <= 4)
    }

    /// A link that swings between two rates every few seconds. Before: 47% of 1–5 Mbit/s and 59% of 3–8 used, frames
    /// p95 147 and 138 ms.
    @Test(arguments: [(low: 1e6, high: 5e6, used: 0.47, latency: 147.0), (low: 3e6, high: 8e6, used: 0.59, latency: 138.0)])
    func theRateFollowsAWanderingLink(_ run: (low: Double, high: Double, used: Double, latency: Double)) throws {
        let link = Self.cellular { time in
            let turn = 2 * Double.pi * Double(time) / 7e6
            return run.low + (run.high - run.low) * (0.5 + 0.35 * sin(turn) + 0.15 * sin(3.7 * turn))
        }
        var phases: [Phase] = []
        for seed in [UInt64(1), 2, 3, 4] {
            phases += try Self.busyPhases(link, mean: (run.low + run.high) / 2, ends: [10, 30, 45, 65, 80], seed: seed)
        }
        let used = Self.mean(phases.map(\.utilization))
        let latency = Self.latency95(phases)
        reportMetric(String(format: "wandering %.0f–%.0f Mbit/s: used %.0f%%, latency p95 %.0f ms", run.low / 1e6,
                            run.high / 1e6, used * 100, latency))
        #expect(used >= run.used + 0.15)
        #expect(latency <= run.latency * 1.1)
    }

    /// What a steady link gave before the rate came back faster (the mean of seeds 1–3): no worse by more than 10%.
    @Test(arguments: [
        (capacity: 4e6, delay: Int64(40_000), jitter: Int64(10_000), loss: 0.005, target: 3.54e6, latency: 106.0, queue: 38.0),
        (capacity: 4e6, delay: Int64(40_000), jitter: Int64(25_000), loss: 0.01, target: 3.44e6, latency: 151.0, queue: 48.0),
        (capacity: 8e6, delay: Int64(30_000), jitter: Int64(10_000), loss: 0.005, target: 6.62e6, latency: 95.0, queue: 45.0),
        (capacity: 8e6, delay: Int64(30_000), jitter: Int64(0), loss: 0, target: 7.02e6, latency: 51.0, queue: 19.0),
    ])
    func aSteadyLinkIsNoWorse(_ run: (capacity: Double, delay: Int64, jitter: Int64, loss: Double, target: Double,
                                      latency: Double, queue: Double)) throws {
        let loss: EmulatedLink.Loss = run.loss > 0 ? .bursty(meanLoss: run.loss, meanBurst: 2) : .none
        var link = Self.cellular({ _ in run.capacity }, delay: run.delay, jitter: run.jitter, loss: loss, queueLimit: 400_000)
        link.backward.loss = loss
        var runs: [[Phase]] = []
        for seed in [UInt64(1), 2, 3] {
            runs.append(try Self.busyPhases(link, mean: run.capacity, ends: [10, 40, 55, 85, 100], seed: seed))
        }
        let target = Self.mean(runs.flatMap { $0 }.map(\.target))
        let queue = Self.mean(runs.flatMap { $0 }.map(\.queue95))
        let latency = Self.mean(runs.map(Self.latency95))
        reportMetric(String(format: "steady %.0f Mbit/s, %lld ms jitter: mean target %.2f (was %.2f), latency p95 %.0f ms "
            + "(%.0f), queue p95 %.0f ms (%.0f)", run.capacity / 1e6, run.jitter / 1000, target / 1e6, run.target / 1e6,
                            latency, run.latency, queue, run.queue))
        #expect(target >= run.target * 0.9)
        #expect(latency <= run.latency * 1.1)
        #expect(queue <= run.queue * 1.1)
    }

    /// 8 Mbit/s, then 1 for good: a cut within about a second, and the probes that would find a dead spot's end don't
    /// keep filling the link, nor go on for good.
    @Test(arguments: [UInt64(1), 2, 3, 4]) func aLinkThatStaysSlowIsLeftAlone(seed: UInt64) throws {
        let drop: Int64 = 11_000_000
        let link = Self.cellular { $0 < drop ? 8_000_000 : 1_000_000 }
        let simulation = try TransportSimulation(profile: .profile(for: .direct), network: .cellular, forward: link.forward,
                                                 backward: link.backward, seed: seed)
        simulation.run(until: drop + 22_000_000)
        let probes = simulation.sender.pacerStats.probesSent
        simulation.run(until: drop + 40_000_000)
        let backedOff = try #require(simulation.firstTarget(after: drop) { $0 <= 1_200_000 }) - drop
        let queue = simulation.forward.queueDelays(from: drop + 3_000_000, to: simulation.now)
        let used = simulation.forward.throughput(from: drop + 3_000_000, to: simulation.now) / 1_000_000
        reportMetric(String(format: "8 to 1 Mbit/s for good, seed %lld: target ≤ 1.2 Mbit/s after %.2f s; from 3 s on "
            + "queue p95 %.0f ms, max %.0f ms, used %.0f%%; %ld probe packets, %ld of them after 22 s", Int64(seed),
                            Double(backedOff) / 1e6, Self.percentile(queue, 0.95), Self.percentile(queue, 1), used * 100,
                            simulation.sender.pacerStats.probesSent, simulation.sender.pacerStats.probesSent - probes))
        #expect(backedOff <= 1_200_000)
        #expect(Self.percentile(queue, 0.95) <= 100)
        #expect(used >= 0.7)
        #expect(simulation.sender.pacerStats.probesSent - probes <= 60, "a few, not one a second: the old rate is forgotten")
    }

    /// Good Wi-Fi: room for Sharp's 20 Mbit/s within seconds, with no queue to speak of.
    @Test(arguments: [UInt64(1), 2, 3]) func aFastLinkIsUsedWithinSeconds(seed: UInt64) throws {
        var link = EmulatedLink.Config()
        link.capacity = { _ in 30_000_000 }
        link.delay = 15_000
        link.jitter = 3_000
        link.queueLimit = 400_000
        let simulation = try TransportSimulation(profile: .profile(for: .direct), forward: link, backward: link, seed: seed)
        simulation.run(until: 11_000_000)
        let reached = try #require(simulation.firstTarget(after: 1_000_000) { $0 >= 18_000_000 }) - 1_000_000
        let queue = simulation.forward.queueDelays(from: 0, to: simulation.now)
        let settled = simulation.meanTarget(from: 5_000_000, to: simulation.now)
        reportMetric(String(format: "30 Mbit/s, 30 ms, seed %lld: 18 Mbit/s after %.2f s, then %.1f on average; queue max "
            + "%.0f ms", Int64(seed), Double(reached) / 1e6, settled / 1e6, Self.percentile(queue, 1)))
        #expect(reached <= 4_000_000)
        #expect(settled >= 18_000_000)
        #expect(Self.percentile(queue, 1) <= 100)
    }
}
