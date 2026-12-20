import AppKit

/// Keeps every visible `HUDPanelWindow` whose `allowsOffScreenFrame` is false (`.windowed`
/// panels by default) reachable inside an attached display's `visibleFrame` when the screen
/// arrangement changes or the Mac wakes (e.g. unplugging an external monitor and opening the
/// laptop).
///
/// Borderless windows are not shrunk by AppKit's default `constrainFrameRect`, and macOS can
/// relocate them onto a smaller display with their top bar above the menu bar or off the top
/// of the viewport. Every `HUDPanelWindow` reports itself here on order-in, order-out, close,
/// recipe change and `allowsOffScreenFrame` change, and is held weakly while tracked.
@MainActor
final class HUDWindowBoundsKeeper {
    static let shared = HUDWindowBoundsKeeper(environment: .shared, screens: .live)

    /// The screen changes that can strand a window off-screen or leave it larger than its display.
    static let screenChanges: HUDEnvironmentMonitor.Change = [.screenParameters, .wake, .screensWake]

    /// The screens the keeper fits windows against; tests substitute fake displays.
    struct Screens {
        var all: @MainActor () -> [(frame: CGRect, visibleFrame: CGRect)]
        var fallback: @MainActor () -> CGRect?

        static let live = Screens(
            all: { NSScreen.screens.map { ($0.frame, $0.visibleFrame) } },
            fallback: { NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame }
        )
    }

    var screens: Screens
    /// Called after each window is re-fitted (tests).
    var onRefit: ((HUDPanelWindow, CGRect, CGRect) -> Void)?

    private let environment: HUDEnvironmentMonitor
    private var settled: HUDEnvironmentMonitor.Observation?
    private var tracked: [Weak] = []

    private struct Weak {
        weak var window: HUDPanelWindow?
    }

    init(environment: HUDEnvironmentMonitor, screens: Screens) {
        self.environment = environment
        self.screens = screens
    }

    var trackedWindows: [HUDPanelWindow] {
        tracked.removeAll { $0.window == nil }
        return tracked.compactMap(\.window)
    }

    func isTracking(_ window: HUDPanelWindow) -> Bool {
        tracked.contains { $0.window === window }
    }

    /// Tracks `window` while it is visible and constrained to the visible screen; stops otherwise.
    func update(_ window: HUDPanelWindow) {
        if window.isVisible && !window.allowsOffScreenFrame {
            guard !isTracking(window) else { return }
            tracked.append(Weak(window: window))
            if settled == nil {
                settled = environment.observeSettled { [weak self] change in _ = self?.check(change) }
            }
        } else {
            forget(window)
        }
    }

    func forget(_ window: HUDPanelWindow) {
        tracked.removeAll { $0.window == nil || $0.window === window }
    }

    /// Checks every tracked window after a settled environment change and re-fits any whose
    /// top drag bar is no longer reachable or whose size exceeds its display.
    @discardableResult
    func check(_ change: HUDEnvironmentMonitor.Change) -> [HUDPanelWindow] {
        guard !change.isDisjoint(with: Self.screenChanges) else { return [] }
        return reconcile(windows: trackedWindows, reason: change.description)
    }

    /// Re-fits `window` if it is constrained (`!allowsOffScreenFrame`) and unreachable on the
    /// current displays. Used both on screen changes and before ordering a window in.
    @discardableResult
    func reconcile(_ window: HUDPanelWindow, reason: String) -> Bool {
        !reconcile(windows: [window], reason: reason).isEmpty
    }

    @discardableResult
    func reconcile(windows: [HUDPanelWindow], reason: String) -> [HUDPanelWindow] {
        guard !windows.isEmpty else { return [] }
        let current = screens.all()
        guard let fallback = screens.fallback() ?? current.first?.visibleFrame,
              fallback.width > 0, fallback.height > 0 else { return [] }
        var refitted: [HUDPanelWindow] = []
        for window in windows where !window.allowsOffScreenFrame {
            let before = window.frame
            let target = HUDParking.ensureReachable(
                frame: before,
                among: current,
                fallback: fallback,
                minSize: window.minSize,
                resizable: window.styleMask.contains(.resizable)
            )
            guard !Self.framesMatch(before, target) else { continue }
            HUDLog.presence.notice(
                "re-fitting \(window.logName, privacy: .public) onto visible screen after \(reason, privacy: .public): \(HUDLog.format(before), privacy: .public) -> \(HUDLog.format(target), privacy: .public)"
            )
            window.setFrame(target, display: true)
            onRefit?(window, before, target)
            refitted.append(window)
        }
        return refitted
    }

    private static func framesMatch(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 0.5 && abs(a.minY - b.minY) <= 0.5
            && abs(a.width - b.width) <= 0.5 && abs(a.height - b.height) <= 0.5
    }
}
