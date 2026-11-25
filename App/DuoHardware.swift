import UIKit

/// Reserved regions overlapping a view, in that view's coordinates.
struct ReservedLayoutRegions: Equatable {
    /// Areas that cover content: the iPhone Duo cameras, the Dynamic Island, the status-bar strip of
    /// a home-button iPhone. Empty when the system reports none (before iOS 27.1, and on some launches).
    var occlusions: [CGRect] = []
    /// The fold, when it splits the screen (the iPhone Duo inner screen while partly folded). nil when
    /// the screen has no fold at all: the system reports no division region on it, active or not
    /// (every other iPhone, the Duo's outer screen, systems before iOS 27.1).
    var divisions: [CGRect]?

    /// The active divisions for the layout; none on a screen without a fold.
    var activeDivisions: [CGRect] { divisions ?? [] }
}

/// The only file that touches the iOS 27.1 reserved-region and hinge API. Everything is behind
/// `#available`; on older systems it reports no regions and no hinge, and the layout falls back to
/// bounds + safe area.
///
/// The occlusion regions are general iOS 27.1 API, read on every iPhone. Fold handling is a capability
/// of the screen: only a screen that reports a division region (active or inactive) has a fold, and
/// only a device whose hinge interaction delivers a hinge reacts to hinge changes. A regular iPhone
/// reports neither, so the fold rules never apply there.
///
/// Declarations used, as published in Apple's documentation JSON (fetched 2026-11-24) and the SDK:
/// - `@MainActor func reservedRegions(kind: UIView.ReservedRegion.Kind,
///    options: UIView.ReservedRegion.QueryOptions = []) -> [UIView.ReservedRegion]` (iOS 27.1)
/// - `UIView.ReservedRegion.Kind.occlusion`, `.division`; `QueryOptions.includeInactive`;
///   `ReservedRegion.frame: CGRect` (view coordinates, margins included), `isActive`.
/// - `@MainActor class UIHingeInteraction`, `init(updateHandler: @escaping (UIHingeInteraction,
///    UIHingeInteraction.Update) -> Void)`, added with `view.addInteraction(_:)`; `Update.hinge` is nil
///   outside a hierarchy that provides hinge updates.
/// UIKit re-runs `updateConstraints()` of a view that read regions there when they change; the
/// session root view reads them in `updateConstraints()` for that reason.
@MainActor
enum DuoHardware {
    static func reservedRegions(in view: UIView) -> ReservedLayoutRegions {
        if #available(iOS 27.1, *) {
            let occlusions: [CGRect] = view.reservedRegions(kind: .occlusion).map { (r: UIView.ReservedRegion) -> CGRect in r.frame }
            let folds: [UIView.ReservedRegion] = view.reservedRegions(kind: .division, options: .includeInactive)
            let divisions: [CGRect]? = folds.isEmpty ? nil
                : folds.filter { (r: UIView.ReservedRegion) -> Bool in r.isActive }.map { (r: UIView.ReservedRegion) -> CGRect in r.frame }
            return ReservedLayoutRegions(occlusions: occlusions, divisions: divisions)
        }
        return ReservedLayoutRegions()
    }

    /// Calls `onChange` whenever the hinge state changes (fold / unfold) on a device that has a hinge.
    /// Returns the interaction (keep it alive with the view), or nil before iOS 27.1. Folding only
    /// changes the layout; the session keeps running.
    static func observeHinge(on view: UIView, onChange: @escaping () -> Void) -> AnyObject? {
        if #available(iOS 27.1, *) {
            let interaction: UIHingeInteraction = UIHingeInteraction(updateHandler: { (_: UIHingeInteraction, update: UIHingeInteraction.Update) in
                guard update.hinge != nil else { return }
                onChange()
            })
            view.addInteraction(interaction)
            return interaction
        }
        return nil
    }
}
