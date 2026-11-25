import Foundation
import RFBBase

/// Wraps a `ByteStream` and counts bytes in both directions (for `RFBStatistics`), and the time spent
/// waiting for reads (for `RFBUpdateTiming.transferTime`).
final class CountingByteStream: ByteStream, @unchecked Sendable {
    let base: ByteStream
    private let lock = NSLock()
    private var _received = 0
    private var _sent = 0
    private var _readWait: TimeInterval = 0

    init(_ base: ByteStream) { self.base = base }

    var received: Int { lock.withLock { _received } }
    var sent: Int { lock.withLock { _sent } }

    /// Bytes received and the total time spent inside `read`, read together.
    var receiveCounters: (bytes: Int, readWait: TimeInterval) { lock.withLock { (_received, _readWait) } }

    func read(maxLength: Int) async throws -> Data {
        let start = PerfClock.now()
        let d = try await base.read(maxLength: maxLength)
        let waited = PerfClock.now() - start
        lock.withLock {
            _received += d.count
            _readWait += waited
        }
        return d
    }

    func write(_ data: Data) async throws {
        try await base.write(data)
        lock.withLock { _sent += data.count }
    }

    func close() { base.close() }
}
