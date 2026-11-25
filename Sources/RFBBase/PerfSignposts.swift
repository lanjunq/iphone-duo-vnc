import Foundation
import os

/// Signposts on the input-to-picture path, all defined here so the names stay in one place.
///
/// Read them with Instruments (os_signpost) or `scripts/perf.sh`, which records them with `xctrace`
/// and turns them into a latency table. They are compiled into every build configuration; when nobody
/// is recording, each one costs a flag check.
///
/// The path, in order:
/// - Input / `touch` (event): a touch or toolbar button made `PointerEngine` produce a pointer
///   action. Message: `press` when the actions press a button, otherwise `move` or `scroll`.
/// - Input / `sent` (event): `InputPacer` let one message out to the client (after its spacing).
///   Message: `pointer buttons=N`, `scroll` or `key`.
/// - Frame / `receive and decode` (interval): a FramebufferUpdate, from its first byte until every
///   rect is decoded. Includes reading the rest of the message from the socket.
/// - Render / `upload` (interval): copying the dirty rects into the Metal texture on the main thread.
/// - Render / `wait for GPU` (interval, inside `upload`): waiting for the previous frame's GPU work
///   before the shared texture may be written.
/// - Render / `draw` (interval): encoding and committing one frame on the main thread.
/// - Render / `GPU` (interval): from commit until the GPU finished that frame.
///   `draw` and `GPU` messages say `fresh=1` when the frame carries newly uploaded pixels.
public enum PerfSignposts {
    public static let subsystem: String = "com.lanjunq.duovnc.perf"

    public static let input: OSSignposter = OSSignposter(subsystem: subsystem, category: "Input")
    public static let frame: OSSignposter = OSSignposter(subsystem: subsystem, category: "Frame")
    public static let render: OSSignposter = OSSignposter(subsystem: subsystem, category: "Render")

    public static let touch: StaticString = "touch"
    public static let sent: StaticString = "sent"
    public static let receiveAndDecode: StaticString = "receive and decode"
    public static let upload: StaticString = "upload"
    public static let waitForGPU: StaticString = "wait for GPU"
    public static let draw: StaticString = "draw"
    public static let gpu: StaticString = "GPU"
}

/// The monotonic clock every performance measurement uses (the stats overlay's timestamps), so times
/// taken on the receive task, the main thread and the GPU's completion handler can be subtracted.
/// Seconds since boot, not counting sleep (the same clock as `CACurrentMediaTime`).
public enum PerfClock {
    @inline(__always)
    public static func now() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
    }
}
