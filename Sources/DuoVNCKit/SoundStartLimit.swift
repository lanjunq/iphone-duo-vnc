import Foundation

/// Limits how often the app starts a sound (media) session with one Mac.
///
/// Every media session makes the Mac launch a per-user media daemon that quits about 20 s after the
/// session; launching it many times in a short while makes launchd delay the next launch by up to
/// minutes, and while it waits the Mac's whole Screen Sharing service stops answering. Measured on
/// macOS 27: 11 sessions in 15 minutes led to delays of 29 s, 39 s, then 281 s (see
/// docs/macos-screen-sharing-notes.md). So this is a hard limit, not a tuning knob.
public struct SoundStartPolicy: Equatable, Sendable {
    /// At most this many starts within `window`.
    public var maxStarts: Int
    public var window: TimeInterval
    /// No new start this soon after the previous sound session with the same Mac ended.
    public var quickReconnect: TimeInterval

    public static let standard = SoundStartPolicy(maxStarts: 3, window: 600, quickReconnect: 15)

    public init(maxStarts: Int, window: TimeInterval, quickReconnect: TimeInterval) {
        self.maxStarts = maxStarts
        self.window = window
        self.quickReconnect = quickReconnect
    }
}

/// What happened with sound on one Mac recently.
public struct SoundStartRecord: Codable, Equatable, Sendable {
    /// When sound sessions were started (offer sent), oldest first, within the policy window.
    public var starts: [Date] = []
    /// When the last sound session ended.
    public var lastEnd: Date?
    public init(starts: [Date] = [], lastEnd: Date? = nil) {
        self.starts = starts
        self.lastEnd = lastEnd
    }
}

public enum SoundStartDecision: Equatable, Sendable {
    case allowed
    /// The previous sound session ended less than `quickReconnect` ago.
    case quickReconnect
    /// `maxStarts` already within the window; the next start is possible at `until`.
    case tooMany(until: Date)
}

public extension SoundStartPolicy {
    func decide(_ record: SoundStartRecord, now: Date) -> SoundStartDecision {
        if let end = record.lastEnd, now >= end, now.timeIntervalSince(end) < quickReconnect { return .quickReconnect }
        let recent = record.starts.filter { now.timeIntervalSince($0) < window && $0 <= now }
        if recent.count >= maxStarts, let oldest = recent.min() {
            return .tooMany(until: oldest.addingTimeInterval(window))
        }
        return .allowed
    }

    /// The record after a start at `now`, pruned to the window.
    func recordingStart(_ record: SoundStartRecord, now: Date) -> SoundStartRecord {
        var r = record
        r.starts = (r.starts + [now]).filter { now.timeIntervalSince($0) < window }.sorted()
        return r
    }
}

/// Persists `SoundStartRecord`s per Mac (keyed by the saved host's id) as JSON at an injected file URL,
/// so the limit still holds after the app restarts. Thread-safe. An unreadable file counts as empty.
public final class SoundStartStore: @unchecked Sendable {
    public let fileURL: URL
    public let policy: SoundStartPolicy
    private let lock = NSLock()

    public init(fileURL: URL, policy: SoundStartPolicy = .standard) {
        self.fileURL = fileURL
        self.policy = policy
    }

    public func decide(host: UUID, now: Date = Date()) -> SoundStartDecision {
        lock.withLock { policy.decide(load()[host.uuidString] ?? SoundStartRecord(), now: now) }
    }

    /// Records a start (call right before sending the offer).
    public func recordStart(host: UUID, now: Date = Date()) {
        update(host) { policy.recordingStart($0, now: now) }
    }

    /// Records the end of a sound session (stopped, failed, or the connection closed).
    public func recordEnd(host: UUID, now: Date = Date()) {
        update(host) { r in var r = r; r.lastEnd = now; return r }
    }

    public func record(host: UUID) -> SoundStartRecord {
        lock.withLock { load()[host.uuidString] ?? SoundStartRecord() }
    }

    private func update(_ host: UUID, _ change: (SoundStartRecord) -> SoundStartRecord) {
        lock.withLock {
            var all = load()
            all[host.uuidString] = change(all[host.uuidString] ?? SoundStartRecord())
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let data = try? encoder.encode(all) else { return }
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: fileURL, options: [.atomic])
        }
    }

    private func load() -> [String: SoundStartRecord] {
        guard let data = try? Data(contentsOf: fileURL) else { return [:] }
        return (try? JSONDecoder().decode([String: SoundStartRecord].self, from: data)) ?? [:]
    }
}
