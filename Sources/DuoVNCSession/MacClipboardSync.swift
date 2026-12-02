import Foundation

/// Where Mac clipboard text goes on the phone. The app wraps the system pasteboard (local only, so
/// Universal Clipboard does not carry it back to the Mac); tests record.
@MainActor
public protocol PhonePasteboard: AnyObject {
    func setText(_ text: String)
}

/// When to ask the Mac for its clipboard after it reported a copy: at most one request in flight;
/// copies reported meanwhile fold into one more request once the answer is in. A request that got no
/// answer within `replyTimeout` no longer blocks the next one. Every answer is handed on, even when it
/// repeats the last one: writing the same text again is harmless, and skipping it would miss a copy of
/// the same text on the Mac after something else was copied on the phone.
public struct MacClipboardSync: Sendable, Equatable {
    public static let replyTimeout: TimeInterval = 5

    private var requestedAt: TimeInterval?
    private var changedMeanwhile = false

    public init() {}

    /// The Mac reported a copy at `now`. True: send a request now.
    public mutating func macCopied(at now: TimeInterval) -> Bool {
        if let t = requestedAt, now - t < Self.replyTimeout {
            changedMeanwhile = true
            return false
        }
        requestedAt = now
        changedMeanwhile = false
        return true
    }

    /// An answer arrived at `now`. True: send one more request now (a copy was reported meanwhile).
    public mutating func answered(at now: TimeInterval) -> Bool {
        requestedAt = nil
        guard changedMeanwhile else { return false }
        changedMeanwhile = false
        requestedAt = now
        return true
    }
}
