import Foundation
import os

/// Puts RTP packets back in sequence order. A packet that comes after a later one waits; a gap is
/// declared lost once the packet after it has waited `window` seconds (macOS's audio packets are 10 ms
/// apart, so a short window covers reordering on a tunnel without adding much delay).
public struct PacketOrder: Sendable {
    public enum Item: Equatable, Sendable {
        case audio([UInt8])
        /// A packet that did not arrive in time: play 10 ms of silence in its place.
        case missing
    }

    public var window: TimeInterval = 0.03
    /// A jump of more than this many sequence numbers restarts the order (a new stream).
    public var resyncDistance = 100
    public private(set) var lost = 0
    /// Packets that arrived after a later packet but in time.
    public private(set) var reordered = 0
    /// Packets that arrived after their place was played (or duplicates).
    public private(set) var late = 0

    private var expected: UInt16?
    private var pending: [UInt16: (payload: [UInt8], arrived: TimeInterval)] = [:]

    public init() {}

    /// Adds a packet that arrived at `time` (seconds, any monotonic clock); returns what can be played now, in order.
    public mutating func push(sequence: UInt16, payload: [UInt8], at time: TimeInterval) -> [Item] {
        var out: [Item] = []
        if expected == nil { expected = sequence }
        var distance = Int(Int16(bitPattern: sequence &- expected!))
        if distance > resyncDistance || distance < -resyncDistance {
            pending.removeAll()
            expected = sequence
            distance = 0
        }
        if distance < 0 || pending[sequence] != nil {
            late += 1
            return out
        }
        if distance == 0 && !pending.isEmpty { reordered += 1 }
        pending[sequence] = (payload, time)
        drain(into: &out)
        expire(at: time, into: &out)
        return out
    }

    /// Declares gaps lost whose following packet waited past the window (call when time passes without packets too).
    public mutating func expire(at time: TimeInterval) -> [Item] {
        var out: [Item] = []
        expire(at: time, into: &out)
        return out
    }

    private mutating func drain(into out: inout [Item]) {
        while let e = expected, let p = pending.removeValue(forKey: e) {
            out.append(.audio(p.payload))
            expected = e &+ 1
        }
    }

    private mutating func expire(at time: TimeInterval, into out: inout [Item]) {
        while let oldest = pending.values.map(\.arrived).min(), time - oldest >= window, let e = expected {
            if pending[e] == nil {
                out.append(.missing)
                lost += 1
                expected = e &+ 1
            }
            drain(into: &out)
        }
    }
}

/// RFC 3550 interarrival jitter, in seconds.
public struct JitterEstimate: Sendable {
    public private(set) var jitter: TimeInterval = 0
    private var last: (arrival: TimeInterval, timestamp: UInt32)?
    public let clockRate: Double
    public init(clockRate: Double = 48000) { self.clockRate = clockRate }

    public mutating func add(arrival: TimeInterval, timestamp: UInt32) {
        if let last {
            let transit = (arrival - last.arrival) - Double(Int32(bitPattern: timestamp &- last.timestamp)) / clockRate
            jitter += (abs(transit) - jitter) / 16
        }
        last = (arrival, timestamp)
    }
}

/// The PCM waiting to be played: written by the receiver as packets are decoded, read by the audio
/// output in render-sized chunks. It starts (and restarts after running dry) only once `target` frames
/// are waiting, so playback rides out the network's jitter; the target follows the measured jitter
/// between 40 and 120 ms. When far too much piles up (the output stalled), the oldest is dropped.
public final class PlayoutBuffer: @unchecked Sendable {
    public struct Stats: Equatable, Sendable {
        /// Times the output found the buffer empty while playing.
        public var underruns = 0
        /// Frames thrown away because too much was waiting.
        public var droppedFrames = 0
        public var depthFrames = 0
        public var targetFrames = 0
    }

    public static let sampleRate = 48000
    public let minTarget: Int
    public let maxTarget: Int
    private let capacity: Int
    private struct State {
        var ring: [Float]
        var readIndex = 0
        var count = 0          // frames waiting
        var playing = false
        var target: Int
        var stats = Stats()
    }
    private let state: OSAllocatedUnfairLock<State>

    /// Frames are stereo; targets in frames (48 kHz).
    public init(minTarget: Int = 1920, maxTarget: Int = 5760, initialTarget: Int = 2880, capacityFrames: Int = 48000) {
        self.minTarget = minTarget
        self.maxTarget = maxTarget
        self.capacity = capacityFrames
        state = OSAllocatedUnfairLock(initialState: State(ring: [Float](repeating: 0, count: capacityFrames * 2),
                                                          target: initialTarget))
    }

    public var stats: Stats {
        state.withLock { s in var r = s.stats; r.depthFrames = s.count; r.targetFrames = s.target; return r }
    }

    /// Sets the target from the measured jitter: three times the jitter plus 20 ms, within the limits.
    public func setJitter(_ jitter: TimeInterval) {
        let frames = Int((3 * jitter + 0.02) * Double(Self.sampleRate))
        let target = min(maxTarget, max(minTarget, frames))
        state.withLock { $0.target = target }
    }

    /// Appends interleaved stereo samples.
    public func write(_ interleaved: [Float]) {
        let frames = interleaved.count / 2
        guard frames > 0 else { return }
        state.withLock { s in
            let cap = capacity
            for f in 0..<frames {
                if s.count == cap {           // full: drop the oldest frame
                    s.readIndex = (s.readIndex + 1) % cap
                    s.count -= 1
                    s.stats.droppedFrames += 1
                }
                let w = (s.readIndex + s.count) % cap
                s.ring[2 * w] = interleaved[2 * f]
                s.ring[2 * w + 1] = interleaved[2 * f + 1]
                s.count += 1
            }
            // Too much waiting (the output stalled): keep only the target's worth.
            if s.count > s.target + Self.sampleRate / 10 {
                let excess = s.count - s.target
                s.readIndex = (s.readIndex + excess) % cap
                s.count -= excess
                s.stats.droppedFrames += excess
            }
        }
    }

    /// Fills `frames` frames into the two channel buffers: buffered samples while playing, silence
    /// while (re)starting.
    public func read(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        state.withLockUnchecked { s in
            if !s.playing && s.count >= s.target { s.playing = true }
            var written = 0
            if s.playing {
                let cap = capacity
                let n = min(frames, s.count)
                for i in 0..<n {
                    let r = (s.readIndex + i) % cap
                    left[i] = s.ring[2 * r]
                    right[i] = s.ring[2 * r + 1]
                }
                s.readIndex = (s.readIndex + n) % cap
                s.count -= n
                written = n
                if n < frames {
                    s.playing = false
                    s.stats.underruns += 1
                }
            }
            for i in written..<frames { left[i] = 0; right[i] = 0 }
        }
    }

    /// Drops everything waiting (a new stream).
    public func reset() {
        state.withLock { s in s.readIndex = 0; s.count = 0; s.playing = false }
    }
}
