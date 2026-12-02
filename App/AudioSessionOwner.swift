// Used only by experiments (Picture in Picture, the Mac's sound): only in builds with EXPERIMENTS.
#if EXPERIMENTS
import AVFoundation
import os

/// The one place that sets the app's audio session category and activates or releases it. Features
/// claim it instead of calling AVAudioSession themselves: Picture in Picture needs an active
/// `.playback` session (it plays nothing); the Mac's sound plays through it. The category is `.playback`
/// while either holds a claim (sound then plays even with the silent switch on), always mixing with
/// other apps; the session is released when the last claim goes.
@MainActor
final class AudioSessionOwner {
    enum Claim: Hashable { case pictureInPicture, macSound }

    static let shared = AudioSessionOwner()
    private static let log = Logger(subsystem: "com.lanjunq.duovnc", category: "Audio")
    private var claims: Set<Claim> = []
    private var active = false

    /// Activates the session for `claim`. Returns false when the system refused.
    @discardableResult
    func claim(_ claim: Claim) -> Bool {
        claims.insert(claim)
        guard !active else { return true }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: claims.contains(.pictureInPicture) ? .moviePlayback : .default,
                                  options: [.mixWithOthers])
            try audio.setActive(true)
            active = true
            return true
        } catch {
            claims.remove(claim)
            Self.log.error("DuoVNC audio session failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Drops `claim`; the session is released when nothing holds it.
    func release(_ claim: Claim) {
        claims.remove(claim)
        guard claims.isEmpty, active else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        active = false
    }
}
#endif
