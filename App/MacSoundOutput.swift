// Experiment (spec/sound.md): only in builds with EXPERIMENTS (Debug, Profile, Experimental).
#if EXPERIMENTS
import Foundation
import DuoVNCKit
import DuoVNCSession

/// The app side of 播放 Mac 的声音 for one session screen: turns sound on for the session, plays it
/// while it plays (claiming the audio session from `AudioSessionOwner`), and says why when it is held back.
@MainActor
final class MacSoundOutput {
    private let player: SoundPlayer

    init(session: SessionController) {
        session.soundEnabled = true
        session.soundStarts = SoundStartStore.app
        player = SoundPlayer(buffer: session.soundBuffer)
    }

    /// Follows the session's sound; returns a note to show, if any.
    func statusChanged(_ status: SoundStatus) -> String? {
        switch status {
        case .playing:
            start()
            return nil
        case .limited(.tooMany):
            stop()
            return "最近声音开得太频繁，这次没有声音，几分钟后重新连接会恢复"
        case .limited(.quickReconnect):
            stop()
            return "刚断开不久，这次没有声音，稍后重新连接会恢复"
        case .stalled:
            stop()
            return "Mac 迟迟没有响应声音，已不带声音重新连接"
        default:
            stop()
            return nil
        }
    }

    private func start() {
        guard !player.isPlaying, AudioSessionOwner.shared.claim(.macSound) else { return }
        do {
            try player.start()
        } catch {
            AudioSessionOwner.shared.release(.macSound)
        }
    }

    func stop() {
        guard player.isPlaying else { return }
        player.stop()
        AudioSessionOwner.shared.release(.macSound)
    }
}

extension SoundStartStore {
    /// When sound last started and ended with each Mac (Library/Application Support/DuoVNC/sound-starts.json),
    /// so the start limit holds across launches (spec/sound.md).
    static let app: SoundStartStore = {
        let fm: FileManager = FileManager.default
        let base: URL = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        return SoundStartStore(fileURL: base.appendingPathComponent("DuoVNC", isDirectory: true)
            .appendingPathComponent("sound-starts.json"))
    }()
}
#endif
