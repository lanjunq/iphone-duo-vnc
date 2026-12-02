import Foundation
import RFBCore
import RFBMedia
import DuoVNCKit

/// Where the Mac's sound stands on the current connection (see `SessionController.soundEnabled`).
public enum SoundStatus: Equatable, Sendable {
    /// Not asked for, or this connection cannot carry it (not macOS Screen Sharing with a Mac account
    /// login, or the Mac did not announce media).
    case off
    /// Asked for, but held back by the start limit (`SoundStartPolicy`): the picture is unaffected.
    case limited(SoundStartDecision)
    /// The offer went out; waiting for the Mac's answer and the first audio.
    case starting
    /// Authentic audio is arriving.
    case playing
    /// Sound stopped or never started on this connection; the picture is unaffected.
    case failed(SoundFailure)
    /// After the offer the Mac stopped sending pictures for `soundStallLimit` seconds (its media daemon
    /// is being held back); the session reconnects without sound.
    case stalled
}

/// Per-connection sound state, owned by `SessionController`.
struct SoundSessionState {
    var status: SoundStatus = .off
    /// The connection asked for the encrypted session.
    var requested = false
    var announced = false
    var offeredAt: Date?
    var lastPictureAt: Date?
    var negotiator: SoundNegotiator?
    var receiver: AudioReceiver?
    var checkTask: Task<Void, Never>?
    /// Sound is not tried again on this session (the Mac stalled, or the encrypted session failed).
    var disabled = false
}

/// The Mac's sound (macOS Screen Sharing's media session, see `RFBMedia`): asked for per connection when
/// `soundEnabled` and the start limit allow it, offered once input flows, received over UDP and handed
/// to `soundOutput` as PCM. Nothing here touches the picture; every failure only ends the sound.
extension SessionController {
    /// Whether this connection asks for the encrypted session (and so for sound). Called while connecting.
    func soundWanted() -> Bool {
        sound.checkTask?.cancel()
        sound = SoundSessionState(disabled: sound.disabled)
        setSoundStatus(.off)
        guard soundEnabled, !sound.disabled, let store = soundStarts else { return false }
        let decision = store.decide(host: soundHostID, now: now())
        guard decision == .allowed else {
            setSoundStatus(.limited(decision))
            return false
        }
        sound.requested = true
        return true
    }

    /// The connection is ending (any reason): stop receiving and remember when sound ended.
    func soundConnectionEnded() {
        sound.checkTask?.cancel()
        sound.checkTask = nil
        sound.receiver?.stop()
        sound.receiver = nil
        if sound.offeredAt != nil { soundStarts?.recordEnd(host: soundHostID, now: now()) }
        sound.offeredAt = nil
        sound.negotiator = nil
    }

    /// A connection that asked for the encrypted session failed before it showed anything: try the
    /// following connections without it.
    func soundConnectionFailed(_ error: RFBError, hadPicture: Bool) {
        guard sound.requested, !hadPicture, case .protocolViolation = error else { return }
        sound.disabled = true
        setSoundStatus(.failed(.localError("encrypted session")))
    }

    func soundNotePicture() {
        sound.lastPictureAt = now()
    }

    func soundMediaMessage(_ payload: [UInt8], generation gen: Int) {
        guard sound.requested, let message = MediaMessage.parse(payload) else { return }
        if case .announcement = message {
            sound.announced = true
            startSoundIfReady(generation: gen)
            return
        }
        guard let negotiator = sound.negotiator else { return }
        if negotiator.handle(message, now: now()) {
            do {
                let output = soundOutput
                let receiver = try AudioReceiver(toViewerKey: negotiator.audioToViewer, toServerKey: negotiator.audioToServer,
                                                 audioPort: soundPorts.audio, videoPort: soundPorts.video) { pcm in output?(pcm) }
                try receiver.start()
                sound.receiver = receiver
            } catch {
                negotiator.receiverFailed(String(describing: error))
            }
        }
        if case .failed(let f) = negotiator.state { endSound(.failed(f)) }
    }

    /// Sends the offer once the connection carries the encrypted session, the Mac announced media and
    /// input flows (the picture is up and the warm-up passed).
    func startSoundIfReady(generation gen: Int) {
        guard gen == connectionID, sound.requested, sound.announced, sound.negotiator == nil, inputReady,
              let client, client.isAppleEncryptedSession, let store = soundStarts else { return }
        let t = now()
        let decision = store.decide(host: soundHostID, now: t)
        guard decision == .allowed else {
            setSoundStatus(.limited(decision))
            return
        }
        let negotiator = SoundNegotiator(endpoint: Self.mediaEndpoint)
        store.recordStart(host: soundHostID, now: t)
        sound.negotiator = negotiator
        sound.offeredAt = t
        sound.lastPictureAt = t
        client.sendAppleMedia(negotiator.makeOffer(now: t))
        setSoundStatus(.starting)
        sound.checkTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let me = self, gen == me.connectionID else { return }
                me.checkSound(generation: gen)
            }
        }
    }

    private func checkSound(generation gen: Int) {
        let t = now()
        if let negotiator = sound.negotiator {
            let stats = sound.receiver?.stats
            if let failure = negotiator.check(now: t, firstAudioAt: stats?.firstAudioAt, videoBytes: stats?.videoBytes ?? 0) {
                endSound(.failed(failure))
            } else if negotiator.state == .streaming, sound.status != .playing {
                setSoundStatus(.playing)
            }
        }
        // While the Mac waits for its media daemon, its whole Screen Sharing service stops: no pictures.
        if sound.offeredAt != nil || sound.status == .failed(.noAnswer),
           let last = sound.lastPictureAt, t.timeIntervalSince(last) > soundStallLimit {
            sound.disabled = true
            endSound(.stalled)
            reconnectAfterSoundStall()
        }
    }

    /// Ends the sound on this connection with `status`; the connection itself goes on.
    private func endSound(_ status: SoundStatus) {
        let keepWatching = status == .failed(.noAnswer)
        sound.receiver?.stop()
        sound.receiver = nil
        if sound.offeredAt != nil { soundStarts?.recordEnd(host: soundHostID, now: now()) }
        sound.negotiator = nil
        if !keepWatching {
            sound.offeredAt = nil
            sound.checkTask?.cancel()
            sound.checkTask = nil
        }
        setSoundStatus(status)
    }

    func setSoundStatus(_ status: SoundStatus) {
        guard sound.status != status else { return }
        sound.status = status
        delegate?.session(self, didChangeSound: status)
    }

    private func now() -> Date { soundClock() }

    var soundHostID: UUID { host?.id ?? inProcessSoundID }

    /// Who the offers say they come from: this device's model and OS build.
    static let mediaEndpoint: MediaOffer.Endpoint = {
        func sysctl(_ name: String) -> String {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
            var buf = [CChar](repeating: 0, count: size)
            guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return "" }
            return String(cString: buf)
        }
        #if os(iOS)
        let model = sysctl("hw.machine")
        #else
        let model = sysctl("hw.model")
        #endif
        return MediaOffer.Endpoint(model: model.isEmpty ? "iPhone" : model, osBuild: sysctl("kern.osversion"))
    }()
}
