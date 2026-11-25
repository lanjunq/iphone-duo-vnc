import Foundation

/// The last minute of a few overlay numbers, one sample a second, for the overlay's curves
/// (spec/performance-overlay.md). Fed with the summaries the overlay shows as it refreshes; seconds
/// without a refresh (the overlay was off screen) become gaps, so the x axis stays time.
public struct StatsHistory: Equatable, Sendable {
    /// The numbers that have a curve.
    public enum Metric: CaseIterable, Sendable {
        case framesPerSecond
        /// An input's time to the frame that showed its answer; only in the second it was measured.
        case inputToFrame
        /// The "等数据" stage.
        case data
        case bytesPerSecond
    }

    public static let interval: TimeInterval = 1
    public static let capacity = 60
    /// A refresh this much before the next second is due still takes its sample (timer jitter).
    static let tolerance: TimeInterval = 0.1

    private struct Sample: Equatable {
        var framesPerSecond: Double?
        var inputToFrame: TimeInterval?
        var data: TimeInterval?
        var bytesPerSecond: Double?

        func value(_ metric: Metric) -> Double? {
            switch metric {
            case .framesPerSecond: return framesPerSecond
            case .inputToFrame: return inputToFrame
            case .data: return data
            case .bytesPerSecond: return bytesPerSecond
            }
        }
    }

    /// Oldest first, at most `capacity`.
    private var samples: [Sample] = []
    private var nextAt: TimeInterval?
    private var lastSampleAt: TimeInterval?

    public init() {}

    /// Takes `summary` as the sample of the second due at `now`, if one is due. Seconds skipped since
    /// the last sample are recorded as gaps.
    public mutating func sample(_ summary: SessionStats.Summary, at now: TimeInterval) {
        if let next = nextAt {
            guard now >= next - Self.tolerance else { return }
            let missed = max(0, Int(((now - next) / Self.interval).rounded(.down)))
            for _ in 0..<min(missed, Self.capacity) { append(Sample()) }
            nextAt = next + Double(missed + 1) * Self.interval
        } else {
            nextAt = now + Self.interval
        }
        let since = lastSampleAt ?? now - Self.interval
        var s = Sample(framesPerSecond: summary.framesPerSecond, data: summary.data, bytesPerSecond: summary.bytesPerSecond)
        if let answered = summary.inputAnsweredAt, answered > since { s.inputToFrame = summary.inputToFrame }
        append(s)
        lastSampleAt = now
    }

    private mutating func append(_ sample: Sample) {
        samples.append(sample)
        if samples.count > Self.capacity { samples.removeFirst(samples.count - Self.capacity) }
    }

    /// The samples of `metric`, oldest first; nil where there was none.
    public func values(_ metric: Metric) -> [Double?] {
        samples.map { $0.value(metric) }
    }

    /// The top of `metric`'s curve: its largest sample rounded up to a round number, but at least
    /// 60 fps, 50 ms or 1 MB/s, so a quiet curve stays low instead of filling the height.
    public func ceiling(_ metric: Metric) -> Double {
        let floor: Double
        switch metric {
        case .framesPerSecond: floor = 60
        case .inputToFrame, .data: floor = SessionStats.fastTotal
        case .bytesPerSecond: floor = 1_000_000
        }
        let most = values(metric).compactMap { $0 }.max() ?? 0
        return most <= floor ? floor : Self.roundUp(most)
    }

    /// The smallest of 1, 1.2, 1.5, 2, 2.5, 3, 4, 5, 6, 8 times a power of ten that is at least `value` (> 0).
    static func roundUp(_ value: Double) -> Double {
        let power = pow(10, (log10(value)).rounded(.down))
        let steps: [Double] = [1, 1.2, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10]
        let step = steps.first { $0 * power >= value * (1 - 1e-12) } ?? 10
        return step * power
    }
}
