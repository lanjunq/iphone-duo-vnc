import Foundation
import CoreGraphics

/// How the session controls (toolbar, category row, keyboard key strip) look, in one place. The keys
/// are system Liquid Glass buttons; this decides which system style each state uses and the few
/// geometry values the layout needs. Labels (SF Symbols, short texts) are in `ToolbarState.label(for:)`.
public enum ToolbarStyle {
    // MARK: Geometry (points)

    /// No key is shorter than this in either direction.
    public static let minKeySide: CGFloat = 44
    /// Comfortable key length along a lane; the layout uses it when there is room.
    public static let preferredKeyLength: CGFloat = 56
    /// Keys never grow longer than this (per unit of weight); the rest of a lane stays free.
    public static let maxKeyLength: CGFloat = 72
    /// Lane (row or column) thickness bounds.
    public static let minLaneThickness: CGFloat = 44
    public static let maxLaneThickness: CGFloat = 52
    /// Space between keys of one group, between groups, and between lanes.
    public static let keySpacing: CGFloat = 6
    public static let groupSpacing: CGFloat = 14
    public static let laneSpacing: CGFloat = 8
    /// Glass shapes closer than this merge (`UIGlassContainerEffect.spacing`). 0: every key is its own
    /// capsule (merged neighbours read as blobs at these sizes).
    public static let glassMergeDistance: CGFloat = 0
    /// Lanes keep this far from the outer screen edge, and `inset + endMargin` from both ends of the
    /// bar (rounded screen corners).
    public static let edgeInset: CGFloat = 4
    public static let endMargin: CGFloat = 12
    /// The key strip above the soft keyboard: its height and its keys' width.
    public static let stripHeight: CGFloat = 52
    public static let stripKeyWidth: CGFloat = 50

    /// How long the zoom level stays on screen after a change, in seconds.
    public static let zoomBadgeDuration: TimeInterval = 1.0

    // MARK: System styles

    /// The system button style a key uses.
    public enum ButtonStyle: Equatable, Sendable {
        /// `UIButton.Configuration.glass()`.
        case glass
        /// `glass()` with the label in the accent color: a modifier applying to the next key only.
        case glassAccentLabel
        /// `UIButton.Configuration.prominentGlass()` in the accent color: on / selected / locked.
        case prominent
        /// `prominentGlass()` in system red: 断开 only.
        case prominentDestructive
    }

    public static func buttonStyle(_ appearance: KeyAppearance) -> ButtonStyle {
        switch appearance {
        case .normal: return .glass
        case .oneShot: return .glassAccentLabel
        case .latched, .on: return .prominent
        case .danger: return .prominentDestructive
        }
    }
}
