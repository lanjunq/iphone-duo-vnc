import Foundation
import CoreGraphics

/// Places the session toolbar's buttons inside `LayoutEngine.Output.toolbarFrame`.
///
/// The toolbar is split into lanes (rows for a bottom bar, columns for a side bar), packed against the
/// outer edge (where the thumbs are) and kept `endMargin` away from both ends of the bar (rounded screen
/// corners). Each lane is cut into segments around the keep-out rects (the fold crossing the bar).
/// Items keep their visual order and are spread over the segments in reading order; an item's length
/// is proportional to its weight. Items of one group are `spacing` apart, groups `groupSpacing`. The
/// fewest lanes in which every unit of weight gets `preferredItemLength` are used; if no lane count
/// allows that, the fewest lanes in which every unit gets `minItemLength`; if even the maximum number
/// of lanes is not enough, every item is shrunk (`fits == false`); nothing is ever hidden. Within a
/// segment every unit gets the same length, at most `maxItemLength`, and the items are centered.
/// `band` is the part of the bar the lanes occupy; the rest of the bar is free (`SessionLayout` turns
/// it into display area).
public enum ToolbarLayout {
    public struct Item: Equatable, Sendable {
        public var id: String
        /// Relative length (1 = normal key, 2 = the zoom pair). Values < 1 count as 1.
        public var weight: Int
        /// Neighbours of different groups are `groupSpacing` apart.
        public var group: Int

        public init(id: String, weight: Int = 1, group: Int = 0) {
            self.id = id
            self.weight = max(1, weight)
            self.group = group
        }
    }

    public struct Placement: Equatable, Sendable {
        /// Frame of every visible item, in the same coordinate space as the toolbar frame.
        public var frames: [String: CGRect]
        /// Whether every item got at least `minItemLength` (otherwise all of them were shrunk to fit).
        public var fits: Bool
        /// Number of lanes used.
        public var lanes: Int
        /// The rect the lanes occupy (all lanes, full length), in the toolbar frame's coordinate space;
        /// `.zero` when nothing is placed.
        public var band: CGRect = .zero
    }

    public static func layout(items: [Item], in frame: CGRect, axis: LayoutEngine.ToolbarAxis,
                              keepOut: [CGRect] = [], minItemLength: CGFloat = ToolbarStyle.minKeySide,
                              preferredItemLength: CGFloat = ToolbarStyle.preferredKeyLength,
                              maxItemLength: CGFloat = ToolbarStyle.maxKeyLength,
                              minLaneThickness: CGFloat = ToolbarStyle.minLaneThickness,
                              maxLaneThickness: CGFloat = ToolbarStyle.maxLaneThickness,
                              maxLanes: Int = 6, spacing: CGFloat = ToolbarStyle.keySpacing,
                              groupSpacing: CGFloat = ToolbarStyle.groupSpacing,
                              laneSpacing: CGFloat = ToolbarStyle.laneSpacing, inset: CGFloat = ToolbarStyle.edgeInset,
                              endMargin: CGFloat = ToolbarStyle.endMargin) -> Placement {
        let f = frame.standardized
        guard !items.isEmpty, f.width.isFinite, f.height.isFinite, f.origin.x.isFinite, f.origin.y.isFinite else {
            return Placement(frames: [:], fits: items.isEmpty, lanes: 0)
        }
        let end = max(0, endMargin.isFinite ? endMargin : 0)
        let content = axis == .bottom
            ? f.insetBy(dx: inset + end, dy: inset)
            : f.insetBy(dx: inset, dy: inset + end)
        guard !content.isNull, content.width > 0, content.height > 0 else {
            return Placement(frames: [:], fits: false, lanes: 0)
        }
        let thickness = axis == .bottom ? content.height : content.width
        let minUnit = max(1, minItemLength)
        let laneMin = max(1, minLaneThickness)
        let possibleLanes = max(1, min(max(1, maxLanes), Int(((thickness + laneSpacing) / (laneMin + laneSpacing)).rounded(.down))))
        let metrics = Metrics(spacing: spacing, groupExtra: max(0, groupSpacing - spacing),
                              minUnit: minUnit, maxUnit: max(minUnit, maxItemLength.isFinite ? maxItemLength : minUnit))
        // Room the group gaps take, counted against every segment (exact for one segment, cautious for more).
        let reserve = metrics.groupExtra * CGFloat(groupBoundaries(items))

        let totalWeight = items.reduce(0) { $0 + $1.weight }
        var chosenLanes = possibleLanes
        var chosenSegments: [CGRect] = []
        var unit = minUnit
        var found = false
        // Comfortable length first, then the minimum.
        for candidate in [max(minUnit, preferredItemLength.isFinite ? preferredItemLength : minUnit), minUnit] where !found {
            for k in 1...possibleLanes {
                let segs = segments(lanes: k, content: content, axis: axis, keepOut: keepOut,
                                    spacing: laneSpacing, minLength: candidate, maxLaneThickness: maxLaneThickness)
                let cap = segs.reduce(0) { $0 + capacity(of: $1, axis: axis, unit: candidate, spacing: spacing, reserve: reserve) }
                if cap >= totalWeight {
                    chosenLanes = k
                    chosenSegments = segs
                    unit = candidate
                    found = true
                    break
                }
            }
        }
        if !found {
            chosenSegments = segments(lanes: possibleLanes, content: content, axis: axis, keepOut: keepOut,
                                      spacing: laneSpacing, minLength: minUnit, maxLaneThickness: maxLaneThickness)
        }
        let band = laneRects(lanes: chosenLanes, content: content, axis: axis, spacing: laneSpacing,
                             maxLaneThickness: maxLaneThickness).reduce(CGRect.null) { $0.union($1) }

        let bandRect: CGRect = band.isNull ? .zero : band
        let reserveAll = metrics.groupExtra * CGFloat(groupBoundaries(items))
        if let frames = distribute(items, segments: chosenSegments, axis: axis, unit: unit, metrics: metrics, reserve: reserveAll) {
            return Placement(frames: frames, fits: true, lanes: chosenLanes, band: bandRect)
        }
        // Too small for every key at the minimum size (no real screen is): shrink them all rather than hide any.
        var shrunk = metrics
        shrunk.minUnit = 0
        let frames = distribute(items, segments: chosenSegments, axis: axis, unit: 0, metrics: shrunk, reserve: reserveAll) ?? [:]
        return Placement(frames: frames, fits: false, lanes: chosenLanes, band: frames.isEmpty ? .zero : bandRect)
    }

    // MARK: Internals

    struct Metrics {
        var spacing: CGFloat
        /// `groupSpacing - spacing`: what a group boundary adds to the plain spacing.
        var groupExtra: CGFloat
        var minUnit: CGFloat
        var maxUnit: CGFloat
    }

    /// Neighbouring items of different groups.
    static func groupBoundaries(_ items: [Item]) -> Int {
        guard items.count > 1 else { return 0 }
        return (1..<items.count).filter { items[$0].group != items[$0 - 1].group }.count
    }

    /// Units of weight that fit a segment at `unit` length each, after `reserve` points of group gaps.
    static func capacity(of segment: CGRect, axis: LayoutEngine.ToolbarAxis, unit: CGFloat, spacing: CGFloat,
                         reserve: CGFloat = 0) -> Int {
        let len = (axis == .bottom ? segment.width : segment.height) - reserve
        return max(0, Int(((len + spacing) / (unit + spacing)).rounded(.down)))
    }

    /// Lanes packed toward the outer edge (bottom of a bottom bar, right of a side bar), each cut around keep-outs.
    static func laneRects(lanes k: Int, content: CGRect, axis: LayoutEngine.ToolbarAxis, spacing: CGFloat,
                          maxLaneThickness: CGFloat) -> [CGRect] {
        guard k > 0 else { return [] }
        let thickness = axis == .bottom ? content.height : content.width
        let laneT = min(max(1, maxLaneThickness), (thickness - spacing * CGFloat(k - 1)) / CGFloat(k))
        guard laneT > 0 else { return [] }
        let used = laneT * CGFloat(k) + spacing * CGFloat(k - 1)
        let start = (axis == .bottom ? content.minY : content.minX) + (thickness - used)
        return (0..<k).map { lane in
            let p = start + CGFloat(lane) * (laneT + spacing)
            return axis == .bottom
                ? CGRect(x: content.minX, y: p, width: content.width, height: laneT)
                : CGRect(x: p, y: content.minY, width: laneT, height: content.height)
        }
    }

    /// The lanes of `laneRects`, each cut into segments around keep-outs.
    static func segments(lanes k: Int, content: CGRect, axis: LayoutEngine.ToolbarAxis, keepOut: [CGRect],
                         spacing: CGFloat, minLength: CGFloat, maxLaneThickness: CGFloat) -> [CGRect] {
        var out: [CGRect] = []
        for laneRect in laneRects(lanes: k, content: content, axis: axis, spacing: spacing,
                                  maxLaneThickness: maxLaneThickness) {
            // Blocked intervals along the lane's length axis.
            var blocked: [(CGFloat, CGFloat)] = []
            for r in keepOut {
                let s = r.standardized
                guard s.origin.x.isFinite, s.origin.y.isFinite, s.width.isFinite, s.height.isFinite else { continue }
                let i = s.intersection(laneRect)
                if i.isNull || (i.width <= 0 && i.height <= 0) { continue }
                if axis == .bottom {
                    blocked.append((s.minX - spacing, s.maxX + spacing))
                } else {
                    blocked.append((s.minY - spacing, s.maxY + spacing))
                }
            }
            blocked.sort { $0.0 < $1.0 }
            var cursor = axis == .bottom ? laneRect.minX : laneRect.minY
            let end = axis == .bottom ? laneRect.maxX : laneRect.maxY
            func emit(_ a: CGFloat, _ b: CGFloat) {
                guard b - a >= minLength else { return }
                if axis == .bottom {
                    out.append(CGRect(x: a, y: laneRect.minY, width: b - a, height: laneRect.height))
                } else {
                    out.append(CGRect(x: laneRect.minX, y: a, width: laneRect.width, height: b - a))
                }
            }
            for (a, b) in blocked {
                if a > cursor { emit(cursor, min(a, end)) }
                cursor = max(cursor, b)
                if cursor >= end { break }
            }
            if cursor < end { emit(cursor, end) }
        }
        return out
    }

    /// Spreads items over segments in order (see the type's documentation). Returns nil if they do not
    /// all fit at `metrics.minUnit` per unit.
    static func distribute(_ items: [Item], segments: [CGRect], axis: LayoutEngine.ToolbarAxis,
                           unit: CGFloat, metrics: Metrics, reserve: CGFloat) -> [String: CGRect]? {
        let spacing = metrics.spacing
        let caps = segments.map { capacity(of: $0, axis: axis, unit: unit, spacing: spacing, reserve: reserve) }
        var remainingWeight = items.reduce(0) { $0 + $1.weight }
        var remainingCap = caps.reduce(0, +)
        guard remainingCap >= remainingWeight else { return nil }
        var frames: [String: CGRect] = [:]
        var index = 0
        for (j, seg) in segments.enumerated() {
            guard index < items.count else { break }
            let cap = caps[j]
            if cap == 0 { continue }
            let isLast = j == segments.count - 1
            let share = Int((Double(remainingWeight) * Double(cap) / Double(max(1, remainingCap))).rounded(.up))
            let target = isLast ? cap : min(cap, share)
            var taken: [Item] = []
            var w = 0
            while index < items.count {
                let it = items[index]
                if w + it.weight <= target || (taken.isEmpty && it.weight <= cap) {
                    taken.append(it)
                    w += it.weight
                    index += 1
                } else {
                    break
                }
            }
            remainingWeight -= w
            remainingCap -= cap
            guard !taken.isEmpty else { continue }
            guard let placed = place(taken, weight: w, in: seg, axis: axis, metrics: metrics) else { return nil }
            frames.merge(placed) { a, _ in a }
        }
        return index == items.count ? frames : nil
    }

    /// Lays out the items of one segment: equal unit length (at most `maxUnit`), centered.
    static func place(_ items: [Item], weight w: Int, in seg: CGRect, axis: LayoutEngine.ToolbarAxis,
                      metrics: Metrics) -> [String: CGRect]? {
        let spacing = metrics.spacing
        let len = axis == .bottom ? seg.width : seg.height
        func gap(after i: Int) -> CGFloat {
            spacing + (items[i + 1].group != items[i].group ? metrics.groupExtra : 0)
        }
        let gaps: CGFloat = items.indices.dropLast().reduce(0) { $0 + gap(after: $1) }
        // A weight-n item spans n units and the n-1 spacings between them.
        let spans = CGFloat(w - items.count) * spacing
        let unitLength = min(metrics.maxUnit, (len - gaps - spans) / CGFloat(w))
        guard unitLength >= metrics.minUnit - 0.001 else { return nil }
        func length(_ it: Item) -> CGFloat { unitLength * CGFloat(it.weight) + spacing * CGFloat(it.weight - 1) }
        let used = items.reduce(0) { $0 + length($1) } + gaps
        let free = max(0, len - used)
        var pos = (axis == .bottom ? seg.minX : seg.minY) + free / 2
        var frames: [String: CGRect] = [:]
        for (i, it) in items.enumerated() {
            let l = length(it)
            frames[it.id] = axis == .bottom
                ? CGRect(x: pos, y: seg.minY, width: l, height: seg.height)
                : CGRect(x: seg.minX, y: pos, width: seg.width, height: l)
            if i < items.count - 1 { pos += l + gap(after: i) }
        }
        return frames
    }
}
