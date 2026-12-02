import Foundation

/// Why a sound session ended or never started. The picture is never affected by any of these.
public enum SoundFailure: Equatable, Sendable {
    /// The server refused the offer (a version 3 media message).
    case refused(type: UInt16, subCode: UInt32)
    /// No answer within `answerTimeout`.
    case noAnswer
    /// Answered, but no authentic audio packet within `firstPacketTimeout` (UDP blocked, or no direct path).
    case noAudio
    /// The server started sending video, which this client does not use.
    case unexpectedVideo
    /// The UDP ports could not be bound or the decoder could not start.
    case localError(String)
}

/// The client side of one media negotiation, as pure logic with an injected clock: build the offer, read
/// the server's media messages, and decide when to give up. The caller sends the offer, runs the
/// `AudioReceiver`, and calls `check` periodically.
public final class SoundNegotiator {
    public enum State: Equatable, Sendable {
        case idle, offered(at: Date), answered(at: Date), streaming, failed(SoundFailure)
    }

    public static let answerTimeout: TimeInterval = 5
    public static let firstPacketTimeout: TimeInterval = 3
    /// More video than this within `videoWindow` ends the session.
    public static let videoLimitBytes = 2_000_000
    public static let videoWindow: TimeInterval = 5

    public private(set) var state: State = .idle
    /// Key the server encrypts audio with / key for what the client sends.
    public let audioToViewer = SRTPKeys.randomBlob()
    public let audioToServer = SRTPKeys.randomBlob()
    let endpoint: MediaOffer.Endpoint
    private var videoSamples: [(Date, Int)] = []

    public init(endpoint: MediaOffer.Endpoint) { self.endpoint = endpoint }

    /// The MediaStreamOptions message to send. Moves to `offered`.
    public func makeOffer(now: Date) -> [UInt8] {
        let ntp = MediaOffer.ntp(now)
        let options = MediaStreamOptions(
            sessionID: UUID(),
            audioKeys: (audioToServer, audioToViewer),
            audioOffer: MediaOffer.audio(ssrc: .random(in: 1...UInt32.max), ntp: ntp, endpoint: endpoint),
            videoKeys: (SRTPKeys.randomBlob(), SRTPKeys.randomBlob()),
            videoOffer: MediaOffer.video(ssrc: .random(in: 1...UInt32.max), ntp: ntp, endpoint: endpoint))
        state = .offered(at: now)
        return options.encoded()
    }

    /// Feeds a media message (encoding 1010). Returns true when the answer arrived and the caller should
    /// start receiving.
    public func handle(_ message: MediaMessage, now: Date) -> Bool {
        guard case .offered = state else { return false }
        switch message {
        case .answer(let audio, _, _) where !audio.isEmpty:
            state = .answered(at: now)
            return true
        case .answer:
            state = .failed(.refused(type: 0, subCode: 0))
        case .error(let type, let sub):
            state = .failed(.refused(type: type, subCode: sub))
        case .announcement, .unknown:
            break
        }
        return false
    }

    private var isAnswered: Bool { if case .answered = state { return true }; return false }

    /// The receiver could not start.
    public func receiverFailed(_ description: String) { state = .failed(.localError(description)) }

    /// Applies the timeouts and the video guard. Returns the failure when one just happened.
    @discardableResult
    public func check(now: Date, firstAudioAt: Date?, videoBytes: Int) -> SoundFailure? {
        if case .failed = state { return nil }
        switch state {
        case .offered(let at):
            if now.timeIntervalSince(at) > Self.answerTimeout { state = .failed(.noAnswer) }
        case .answered(let at):
            if firstAudioAt != nil {
                state = .streaming
            } else if now.timeIntervalSince(at) > Self.firstPacketTimeout {
                state = .failed(.noAudio)
            }
        default:
            break
        }
        if state == .streaming || isAnswered {
            videoSamples.append((now, videoBytes))
            videoSamples.removeAll { now.timeIntervalSince($0.0) > Self.videoWindow }
            if let oldest = videoSamples.first, videoBytes - oldest.1 > Self.videoLimitBytes {
                state = .failed(.unexpectedVideo)
            }
        }
        if case .failed(let f) = state { return f }
        return nil
    }
}
