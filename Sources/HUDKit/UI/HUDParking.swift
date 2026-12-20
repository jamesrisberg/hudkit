import AppKit

/// A screen edge a panel parks against.
public enum HUDEdge: String, Codable, CaseIterable, Sendable {
    case left, right, top, bottom
}

/// Parking geometry and animation: a parked panel sits almost entirely off-screen with a
/// `peek`-point sliver showing on one edge, and slides back to its rest frame on demand.
/// All rects are AppKit screen coordinates (origin bottom-left).
public enum HUDParking {
    /// `frame` moved (not resized) so it lies inside `bounds`. A frame larger than `bounds`
    /// is aligned to its left/top edge so its top drag bar stays reachable inside `bounds`.
    public static func restFrame(for frame: CGRect, in bounds: CGRect) -> CGRect {
        var f = frame
        f.origin.x = frame.width >= bounds.width ? bounds.minX : min(max(frame.minX, bounds.minX), bounds.maxX - frame.width)
        f.origin.y = frame.height >= bounds.height ? bounds.maxY - frame.height : min(max(frame.minY, bounds.minY), bounds.maxY - frame.height)
        return f
    }

    /// `frame` resized (when `resizable`, never below `minSize`) and moved so it lies inside
    /// `bounds`, with its top edge at or below `bounds.maxY`.
    public static func fittedFrame(for frame: CGRect, in bounds: CGRect,
                                   minSize: CGSize = .zero, resizable: Bool = true) -> CGRect {
        var f = frame
        if resizable {
            let maxWidth = max(bounds.width, min(frame.width, minSize.width))
            let maxHeight = max(bounds.height, min(frame.height, minSize.height))
            let newWidth = min(frame.width, maxWidth)
            let newHeight = min(frame.height, maxHeight)
            // Keep the top edge anchored when shrinking vertically.
            f.origin.y += frame.height - newHeight
            f.size = CGSize(width: newWidth, height: newHeight)
        }
        return restFrame(for: f, in: bounds)
    }

    /// Returns `frame` unchanged when it fits its screen and its top drag strip is reachable
    /// inside a screen's `visibleFrame` (below the menu bar, above the bottom edge, with
    /// enough horizontal width to grab); otherwise returns `fittedFrame` on the screen
    /// containing most of `frame`, or `fallback` when `frame` is off every screen.
    public static func ensureReachable(
        frame: CGRect,
        among screens: [(frame: CGRect, visibleFrame: CGRect)],
        fallback: CGRect,
        minSize: CGSize = .zero,
        resizable: Bool = true,
        topBarHeight: CGFloat = 32,
        minVisibleWidth: CGFloat = 80
    ) -> CGRect {
        let target = visibleFrame(for: frame, among: screens) ?? fallback
        guard target.width > 0, target.height > 0 else { return frame }
        let tol: CGFloat = 0.5
        if resizable && (frame.width > target.width + tol || frame.height > target.height + tol) {
            return fittedFrame(for: frame, in: target, minSize: minSize, resizable: true)
        }
        let barHeight = min(max(topBarHeight, 1), max(frame.height, 1))
        let topBar = CGRect(x: frame.minX, y: frame.maxY - barHeight, width: frame.width, height: barHeight)
        let neededWidth = min(minVisibleWidth, frame.width)
        let barReachable = screens.contains { screen in
            let visible = screen.visibleFrame
            guard topBar.maxY <= visible.maxY + tol, topBar.minY >= visible.minY - tol else { return false }
            let overlap = topBar.intersection(visible)
            return !overlap.isNull && overlap.width + tol >= neededWidth
        }
        if barReachable { return frame }
        return fittedFrame(for: frame, in: target, minSize: minSize, resizable: resizable)
    }

    /// `frame` pushed past `edge` of `bounds` so only `peek` points remain visible. The other
    /// axis is clamped into `bounds` so the sliver is actually on screen.
    public static func offScreenFrame(for frame: CGRect, edge: HUDEdge, peek: CGFloat, in bounds: CGRect) -> CGRect {
        let peek = max(0, min(peek, edge == .left || edge == .right ? frame.width : frame.height))
        var f = restFrame(for: frame, in: bounds)
        switch edge {
        case .left: f.origin.x = bounds.minX - frame.width + peek
        case .right: f.origin.x = bounds.maxX - peek
        case .bottom: f.origin.y = bounds.minY - frame.height + peek
        case .top: f.origin.y = bounds.maxY - peek
        }
        return f
    }

    /// The edge of `bounds` closest to `frame`'s centre.
    public static func nearestEdge(for frame: CGRect, in bounds: CGRect) -> HUDEdge {
        let distances: [(HUDEdge, CGFloat)] = [
            (.left, frame.midX - bounds.minX), (.right, bounds.maxX - frame.midX),
            (.bottom, frame.midY - bounds.minY), (.top, bounds.maxY - frame.midY),
        ]
        return distances.min { $0.1 < $1.1 }!.0
    }

    /// The screen frame to park against: the screen containing most of `frame`, else the main screen.
    @MainActor
    public static func screenFrame(for frame: CGRect) -> CGRect {
        screenFrame(for: frame, among: NSScreen.screens.map(\.frame)) ?? NSScreen.main?.frame ?? NSScreen.screens.first?.frame ?? frame
    }

    /// The one of `screens` containing most of `frame`; nil when `frame` is on none of them.
    static func screenFrame(for frame: CGRect, among screens: [CGRect]) -> CGRect? {
        let best = screens.max { area($0.intersection(frame)) < area($1.intersection(frame)) }
        guard let best, area(best.intersection(frame)) > 0 else { return nil }
        return best
    }

    /// The visible frame (clear of the menu bar and Dock) of the screen containing most of
    /// `frame`, else the main screen. Use this for resting windows; use `screenFrame(for:)`
    /// for parking against the physical display edge.
    @MainActor
    public static func visibleFrame(for frame: CGRect) -> CGRect {
        visibleFrame(for: frame, among: NSScreen.screens.map { ($0.frame, $0.visibleFrame) })
            ?? NSScreen.main?.visibleFrame
            ?? NSScreen.screens.first?.visibleFrame
            ?? frame
    }

    /// The `visibleFrame` of the screen whose `frame` contains most of `frame`; nil when
    /// `frame` intersects none of them.
    public static func visibleFrame(for frame: CGRect, among screens: [(frame: CGRect, visibleFrame: CGRect)]) -> CGRect? {
        let best = screens.max { area($0.frame.intersection(frame)) < area($1.frame.intersection(frame)) }
        guard let best, area(best.frame.intersection(frame)) > 0 else { return nil }
        return best.visibleFrame
    }

    /// `offScreenFrame` against the screen `frame` is on.
    @MainActor
    public static func offScreenFrame(for frame: CGRect, edge: HUDEdge, peek: CGFloat) -> CGRect {
        offScreenFrame(for: frame, edge: edge, peek: peek, in: screenFrame(for: frame))
    }

    /// Slides the window to its off-screen frame (conceal timing). Stays ordered in so the peek shows.
    @MainActor
    public static func slideOut(_ window: NSWindow, edge: HUDEdge, peek: CGFloat,
                                completion: (@MainActor () -> Void)? = nil) {
        if let panel = window as? HUDPanelWindow { panel.allowsOffScreenFrame = true }
        let target = offScreenFrame(for: window.frame, edge: edge, peek: peek)
        HUDAnimation.conceal(window, to: target, fade: false, completion: completion)
    }

    /// Slides the window back to `restFrame` (reveal timing), ordering it in first if needed.
    @MainActor
    public static func slideIn(_ window: NSWindow, to restFrame: CGRect,
                               completion: (@MainActor () -> Void)? = nil) {
        if !window.isVisible { window.orderFrontRegardless() }
        HUDAnimation.reveal(window, to: restFrame) {
            if let panel = window as? HUDPanelWindow, panel.behavior == .windowed {
                panel.allowsOffScreenFrame = false
            }
            completion?()
        }
    }

    private static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
}
