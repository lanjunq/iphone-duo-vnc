import Foundation

/// What the session screen shows over (or instead of) the remote picture, for every connection
/// stage. Pure: the UI only displays it (placement, text, spinner, buttons, timing).
public struct SessionOverlay: Equatable, Sendable {
    public enum Placement: Equatable, Sendable {
        /// Nothing: the desktop is live.
        case none
        /// Covers the whole session screen, toolbar included: no picture has been drawn yet.
        case cover
        /// A card over the last picture, which stays visible behind it.
        case card
        /// A small note that leaves the picture and the input usable.
        case hint
    }

    public var placement: Placement
    /// One short line (or the whole error message).
    public var title: String
    /// Optional second line.
    public var detail: String?
    public var showsSpinner: Bool
    public var offersRetry: Bool
    public var offersClose: Bool
    /// Tapping the overlay reloads the picture (`SessionController.reloadPicture`); the UI shows it
    /// where it is seen at once, not in a corner.
    public var offersReload: Bool
    /// How long the overlay must stay wanted before it appears. Busy states wait, so a connection
    /// that is done quickly shows no flash; errors appear at once.
    public var appearanceDelay: TimeInterval
    /// Whether the toolbar takes taps (false while the screen could be taken for a live session).
    public var toolbarEnabled: Bool

    /// The wait before a busy overlay appears.
    public static let quickConnectGrace: TimeInterval = 0.3
    /// How long an all-black picture stays unremarked: a waking display turns black for a moment.
    public static let blankPictureGrace: TimeInterval = 1.5

    public init(placement: Placement, title: String, detail: String? = nil, showsSpinner: Bool = false,
                offersRetry: Bool = false, offersClose: Bool = false, offersReload: Bool = false,
                appearanceDelay: TimeInterval = 0, toolbarEnabled: Bool) {
        self.placement = placement
        self.title = title
        self.detail = detail
        self.showsSpinner = showsSpinner
        self.offersRetry = offersRetry
        self.offersClose = offersClose
        self.offersReload = offersReload
        self.appearanceDelay = appearanceDelay
        self.toolbarEnabled = toolbarEnabled
    }

    /// Nothing over a live desktop.
    public static let none = SessionOverlay(placement: .none, title: "", toolbarEnabled: true)

    /// - Parameters:
    ///   - state: the session state.
    ///   - step: progress of the attempt while `state` is `.connecting`.
    ///   - picture: what the current connection has delivered of the picture.
    ///   - pictureOnScreen: some frame (possibly from an earlier connection) is drawn on screen.
    ///   - pictureCurrent: the current connection's first frame is drawn.
    ///   - inputReady: input reaches the server (the warm-up after connecting is over).
    ///   - blankReconnectPending: a black picture still gets a fresh connection by itself
    ///     (`SessionController.blankReconnectAvailable`).
    public static func make(state: SessionState, step: ConnectStep, picture: PictureStatus,
                            pictureOnScreen: Bool, pictureCurrent: Bool, inputReady: Bool,
                            blankReconnectPending: Bool = false) -> SessionOverlay {
        let blocking: Placement = pictureOnScreen ? .card : .cover
        func busy(_ title: String, _ detail: String? = nil) -> SessionOverlay {
            SessionOverlay(placement: blocking, title: title, detail: detail, showsSpinner: true,
                           offersClose: true, appearanceDelay: quickConnectGrace, toolbarEnabled: false)
        }
        switch state {
        case .idle:
            return busy(String(localized: "Connecting", bundle: .module))
        case .connecting(let attempt):
            let title: String = step == .loggingIn ? String(localized: "Signing in", bundle: .module) : String(localized: "Connecting", bundle: .module)
            return busy(title, attempt > 0 ? String(localized: "Reconnect attempt \(attempt)", bundle: .module) : nil)
        case .connected:
            if !pictureCurrent {
                if picture == .overdue {
                    // Never a silent black screen: a connection without a picture says so and offers a way out.
                    return SessionOverlay(placement: blocking, title: String(localized: "The picture hasn't appeared", bundle: .module), detail: String(localized: "Asked for the picture again. You can also tap “Retry” to reconnect.", bundle: .module),
                                          showsSpinner: true, offersRetry: true, offersClose: true, toolbarEnabled: false)
                }
                return busy(String(localized: "Loading the picture", bundle: .module))
            }
            if picture == .blank {
                // Says that the app knows and what it does; the desktop stays usable (a sleeping display
                // wakes from a click or a key).
                if blankReconnectPending {
                    return SessionOverlay(placement: .hint, title: String(localized: "The Mac's screen is black", bundle: .module), detail: String(localized: "Getting the picture again", bundle: .module),
                                          showsSpinner: true, appearanceDelay: blankPictureGrace, toolbarEnabled: true)
                }
                return SessionOverlay(placement: .hint, title: String(localized: "The Mac's screen is black", bundle: .module), detail: String(localized: "Tap here to reload the picture", bundle: .module),
                                      offersReload: true, appearanceDelay: blankPictureGrace, toolbarEnabled: true)
            }
            if !inputReady {
                return SessionOverlay(placement: .hint, title: String(localized: "Getting ready", bundle: .module), showsSpinner: true,
                                      appearanceDelay: quickConnectGrace, toolbarEnabled: true)
            }
            return .none
        case .waitingToReconnect(_, let delay, let reason):
            let secs: Int = max(1, Int(delay.rounded(.up)))
            return SessionOverlay(placement: blocking, title: reason, detail: String(localized: "Reconnecting in \(secs) s", bundle: .module),
                                  showsSpinner: true, offersRetry: true, offersClose: true, toolbarEnabled: false)
        case .suspended:
            return SessionOverlay(placement: blocking, title: String(localized: "Paused", bundle: .module), detail: String(localized: "Reconnects when you return to the app", bundle: .module),
                                  offersRetry: true, offersClose: true, toolbarEnabled: false)
        case .failed(let failure):
            return SessionOverlay(placement: blocking, title: failure.message,
                                  offersRetry: true, offersClose: true, toolbarEnabled: false)
        case .closed:
            return SessionOverlay(placement: blocking, title: String(localized: "Disconnected", bundle: .module), toolbarEnabled: false)
        }
    }
}

/// What the screen has drawn of the remote picture, for `SessionOverlay.make`: whether some frame is
/// on screen (it stays there across reconnects) and whether the current connection's first frame is.
/// Pure; the UI reports state changes, arriving frames and finished draws.
public struct PictureDrawing: Equatable, Sendable {
    /// What a finished draw meant.
    public enum Drawn: Equatable, Sendable {
        /// A late report from an earlier connection, or the picture was already drawn: nothing changes.
        case ignored
        /// The current connection's first frame is on screen, and it is the first frame ever.
        case first
        /// The current connection's first frame is on screen (after a reconnect).
        case again
    }

    /// Some frame is drawn on screen.
    public private(set) var onScreen: Bool = false
    /// The current connection's first frame is drawn.
    public private(set) var current: Bool = false
    private var requested: Bool = false
    /// The session's connection the current state belongs to (`SessionController.connectionID`), so a
    /// late report of an earlier one is ignored.
    private var connection: Int = 0

    public init() {}

    /// The session state changed (`connection`: the session's `connectionID` now): a new attempt starts
    /// over, a lost connection has no current frame.
    public mutating func stateChanged(_ state: SessionState, connection id: Int) {
        connection = id
        if case .connecting = state {
            current = false
            requested = false
        } else if !state.isConnected {
            current = false
            requested = false
        }
    }

    /// A frame arrived. Returns the connection to pass to `drawn(connection:isConnected:)` once the
    /// screen has drawn it, when that is still to be learned (once per connection); nil otherwise.
    public mutating func frameArrived() -> Int? {
        guard !current, !requested else { return nil }
        requested = true
        return connection
    }

    /// The screen finished drawing a frame `frameArrived` asked about.
    public mutating func drawn(connection drawnConnection: Int, isConnected: Bool) -> Drawn {
        guard drawnConnection == connection, isConnected, !current else { return .ignored }
        let first: Bool = !onScreen
        current = true
        onScreen = true
        return first ? .first : .again
    }
}
