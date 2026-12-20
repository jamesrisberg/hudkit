import AppKit

/// The MacHUD panel window, in one of three behaviours.
///
/// - `.hover` (the default): the recipe hover panels and dock strips use. Borderless,
///   non-activating, floating, on every Space, transparent with a shadow, dark appearance,
///   never hidden on deactivate. `keyable` is false for click-only strips (clicking must never
///   take focus from the app the user is in) and true for panels with text fields. A
///   non-activating panel can take key status without activating its app.
/// - `.windowed`: a windowed HUD app's main window (Sift's browser, an app's dashboard)
///   behaves like a normal window. Same glass look (borderless, transparent, shadow,
///   draggable by its background), but at `.normal` level, activating its app when clicked,
///   key and main, on the current Space only, in Mission Control and the ⌘` cycle. Other
///   apps' windows can cover it. `showsInDock` (default true) gives the app a Dock tile and a
///   ⌘-Tab entry while such a window is on screen (see `HUDDockPolicy`).
///
/// - `.widget`: a desktop widget (see `HUDWidgetHost`, which makes these). Same glass look,
///   borderless and non-activating, on every Space but stationary (Mission Control leaves it
///   in place) and out of the ⌘` cycle, at `widgetDesktopLevel` (just above the desktop icons,
///   below every app window) or `.floating`. Never key unless `keyable` (text input), never
///   main, and not movable: `HUDWidgetHost` unlocks it in edit mode.
///
/// A window can switch behaviour at runtime with `applyHUDRecipe(behavior:)` (Sift's one
/// window is the windowed browser in full mode and the hover dock strip in compact mode).
/// HUDParking and HUDAnimation only move frames and alpha, so they work for both.
///
/// Hover and widget windows stay on every Space for as long as they are ordered in: if the
/// window server drops one from the desktop the user is looking at, `HUDPresenceKeeper` puts it
/// back once the Space change, wake or screen change has settled, and logs it.
open class HUDPanelWindow: NSPanel {
    public enum Behavior: String, Codable, Sendable {
        case hover, windowed, widget
    }

    /// Set by `applyHUDRecipe`.
    public private(set) var behavior: Behavior = .hover
    /// Hover only: whether the panel takes key status. A windowed window always can.
    open var keyable = false
    /// Windowed only: while this window is on screen the app is a regular app (Dock tile,
    /// ⌘-Tab entry), and goes back to `HUDDockPolicy.hiddenPolicy` when no such window is.
    open var showsInDock = true {
        didSet { HUDDockPolicy.shared.update(self) }
    }
    /// Whether this window may sit outside a display's `visibleFrame` (e.g. parked past an
    /// edge, sliding out of the dock, or anchored under the notch).
    ///
    /// Defaults to `true` for `.hover` and `.widget`, and `false` for `.windowed`. While
    /// `false`, `constrainFrameRect(_:to:)` and `setFrame(_:display:)` keep the window inside
    /// `visibleFrame` (shrinking resizable windows to fit and keeping the top bar below the
    /// menu bar), and `HUDWindowBoundsKeeper` re-fits the window automatically when displays
    /// change or wake. A `.windowed` panel that supports edge parking sets this to `true`
    /// while parked and back to `false` once unparked.
    open var allowsOffScreenFrame = true {
        didSet { boundsKeeper.update(self) }
    }

    open override var canBecomeKey: Bool { behavior == .windowed || keyable }
    open override var canBecomeMain: Bool { behavior == .windowed }

    /// Keeps constrained windows (`.windowed` unless parked) inside `screen.visibleFrame`
    /// (shrinking resizable borderless windows to fit, which AppKit's default skips for
    /// borderless windows). Unconstrained panels (`.hover`, `.widget`, or parked windows)
    /// return `frameRect` unchanged so top-edge parking and notch anchoring work.
    open override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        guard !allowsOffScreenFrame else { return frameRect }
        let current = boundsKeeper.screens.all()
        let visible: CGRect? = screen?.visibleFrame
            ?? HUDParking.visibleFrame(for: frameRect, among: current)
            ?? boundsKeeper.screens.fallback()
            ?? self.screen?.visibleFrame
        guard let visible, visible.width > 0, visible.height > 0 else { return frameRect }
        return HUDParking.fittedFrame(for: frameRect, in: visible,
                                      minSize: minSize,
                                      resizable: styleMask.contains(.resizable))
    }

    open override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        // AppKit skips `constrainFrameRect` for non-animated `setFrame` on `.borderless` windows,
        // so enforce it explicitly when this window is constrained to the visible screen.
        let target = allowsOffScreenFrame ? frameRect : constrainFrameRect(frameRect, to: nil)
        super.setFrame(target, display: flag)
    }

    /// Re-fits this window into a visible screen if it is constrained (`!allowsOffScreenFrame`)
    /// and its top drag bar is currently unreachable or its size exceeds its display.
    public func fitToVisibleScreen() {
        _ = boundsKeeper.reconcile(self, reason: "manual")
    }

    /// The hover style mask.
    public static let recipeStyleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel, .fullSizeContentView]
    /// The windowed style mask: no `.nonactivatingPanel`, so a click activates the app.
    public static let windowedStyleMask: NSWindow.StyleMask = [.borderless, .fullSizeContentView]

    public static func styleMask(for behavior: Behavior) -> NSWindow.StyleMask {
        behavior == .windowed ? windowedStyleMask : recipeStyleMask
    }

    /// The hover recipe's Spaces behaviour: every Space, ignored by Mission Control, over full-screen apps.
    public static let hoverCollectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
    /// The windowed recipe's: the current Space only, shown in Mission Control, in the ⌘` cycle.
    public static let windowedCollectionBehavior: NSWindow.CollectionBehavior = [.managed, .participatesInCycle]

    /// The hover recipe's Spaces behaviour plus whatever else `current` asks for that does not
    /// conflict with it (`.ignoresCycle`, say): the Spaces, Exposé and full-screen bits the
    /// recipe sets replace their alternatives (`.managed`, `.transient`, `.moveToActiveSpace`,
    /// `.participatesInCycle`, `.fullScreenPrimary`, `.fullScreenNone`).
    static func hoverBehavior(keeping current: NSWindow.CollectionBehavior) -> NSWindow.CollectionBehavior {
        let conflicting: NSWindow.CollectionBehavior = [.moveToActiveSpace, .managed, .transient, .participatesInCycle,
                                                        .fullScreenPrimary, .fullScreenNone]
        return current.subtracting(conflicting).union(hoverCollectionBehavior)
    }

    /// The manifest panel id this window shows, so `HUDPanelHost.panelWindow(_:)`'s default can
    /// find it and report `onActiveSpace`. Optional for an app with one panel and one
    /// `HUDPanelWindow`.
    public var panelID: String?

    /// Creates a hover panel with the recipe applied.
    public convenience init(contentRect: CGRect, keyable: Bool = false, level: NSWindow.Level = .floating) {
        self.init(contentRect: contentRect, styleMask: Self.recipeStyleMask, backing: .buffered, defer: false)
        self.keyable = keyable
        applyHUDRecipe(level: level)
    }

    /// Creates a panel with `behavior`'s recipe applied.
    public convenience init(contentRect: CGRect, behavior: Behavior) {
        self.init(contentRect: contentRect, styleMask: Self.styleMask(for: behavior), backing: .buffered, defer: false)
        applyHUDRecipe(behavior: behavior)
    }

    /// Applies the hover recipe to a panel made with a custom initializer.
    public func applyHUDRecipe(level: NSWindow.Level = .floating) {
        applyHUDRecipe(behavior: .hover, level: level)
    }

    /// Applies `behavior`'s recipe (to a panel made with a custom initializer, or to switch a
    /// panel's behaviour). `level` defaults to `.floating` for hover and `.normal` for
    /// windowed and `widgetDesktopLevel` for widget. Other style mask bits (`.resizable`) are kept.
    public func applyHUDRecipe(behavior: Behavior, level: NSWindow.Level? = nil) {
        cancelSpaceMove()
        self.behavior = behavior
        switch behavior {
        case .hover:
            styleMask.insert(.nonactivatingPanel)
            collectionBehavior = Self.hoverCollectionBehavior
            animationBehavior = .utilityWindow
        case .windowed:
            styleMask.remove(.nonactivatingPanel)
            collectionBehavior = Self.windowedCollectionBehavior
            animationBehavior = .documentWindow
        case .widget:
            styleMask.insert(.nonactivatingPanel)
            collectionBehavior = Self.widgetCollectionBehavior
            animationBehavior = .none
        }
        setPreventsActivation(behavior != .windowed)
        self.level = level ?? Self.defaultLevel(for: behavior)
        styleMask.insert(.borderless)
        styleMask.insert(.fullSizeContentView)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
        // Every HUD panel can be dragged by its chrome; views that need the drag for
        // themselves (text views, sliders) still win because they handle mouseDown first.
        isMovableByWindowBackground = true
        isMovable = true
        allowsOffScreenFrame = behavior != .windowed
        if behavior == .widget { setWidgetLocked(true) }
        HUDDockPolicy.shared.update(self)
        presenceKeeper.update(self)
        boundsKeeper.update(self)
    }

    /// NSPanel reads `.nonactivatingPanel` once, at init: inserting or removing it later
    /// changes the style mask but not whether a click activates the app (verified on macOS
    /// 26). Sift's one window switches between windowed and hover, so the flag is set here
    /// through AppKit's own setter when it exists. Without it a switched window keeps the
    /// activation behaviour it was created with (nothing else breaks).
    private func setPreventsActivation(_ prevents: Bool) {
        let selector = NSSelectorFromString("_setPreventsActivation:")
        guard responds(to: selector), let method = class_getInstanceMethod(NSPanel.self, selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(self, selector, prevents)
    }

    /// Whether a click on the window activates its app (false for hover). Nil where AppKit
    /// does not expose it.
    public var preventsActivation: Bool? {
        responds(to: NSSelectorFromString("_preventsActivation")) ? value(forKey: "_preventsActivation") as? Bool : nil
    }

    /// Brings the window forward for a `panel show` (or the app's own summon). A hover
    /// show (`reason=hover`: the pointer is only passing over MacHUD's dock) orders it in
    /// without taking focus (and, like every order-in of a hover window, onto the Space the
    /// user is on). Anything else (click, summon, no reason) makes it key; a
    /// windowed window also activates the app, and first moves to the current Space if it
    /// is on another one. Returns whether it took focus.
    @discardableResult
    public func activateOnShow(_ transition: HUDPanelTransition = HUDPanelTransition()) -> Bool {
        guard Self.takesFocus(transition) else {
            if !isVisible || behavior == .hover { orderFrontRegardless() }
            return false
        }
        if behavior == .windowed {
            let onOtherSpace = isVisible && !isOnActiveSpace
            if onOtherSpace {
                // Pull it over rather than switching the user to the Space it was left on.
                collectionBehavior = Self.windowedCollectionBehavior.union(.moveToActiveSpace)
            }
            // macOS 14+ may decline the activation (cooperative activation: the app the user
            // is typing in keeps focus unless the app that took the click yields to us, as
            // MacHUD's dock should). The window still comes to the front, ready for a click.
            NSApp.activate(ignoringOtherApps: true)
            makeKeyAndOrderFront(nil)
            orderFrontRegardless()
            if onOtherSpace {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.behavior == .windowed else { return }
                    self.collectionBehavior = Self.windowedCollectionBehavior
                }
            }
        } else if canBecomeKey {
            makeKeyAndOrderFront(nil)
        } else if !isVisible {
            orderFrontRegardless()
        }
        return true
    }

    /// Whether a show for `transition` takes focus: everything but `reason=hover`.
    public nonisolated static func takesFocus(_ transition: HUDPanelTransition) -> Bool {
        transition.reason != .hover
    }

    // Keep the activation policy in step with visibility, hover windows on the user's Space,
    // all-Spaces windows in the presence keeper's care, and constrained windows inside the
    // visible screen.
    open override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place == .out { cancelSpaceMove() }
        if place != .out && !allowsOffScreenFrame { _ = boundsKeeper.reconcile(self, reason: "show") }
        let hoverShow = place != .out && prepareHoverShow()
        super.order(place, relativeTo: otherWin)
        if hoverShow { finishHoverShow() }
        HUDDockPolicy.shared.update(self)
        presenceKeeper.update(self)
        boundsKeeper.update(self)
    }

    open override func orderFrontRegardless() {
        if !allowsOffScreenFrame { _ = boundsKeeper.reconcile(self, reason: "show") }
        let hoverShow = prepareHoverShow()
        super.orderFrontRegardless()
        if hoverShow { finishHoverShow() }
        HUDDockPolicy.shared.update(self)
        presenceKeeper.update(self)
        boundsKeeper.update(self)
    }

    open override func close() {
        cancelSpaceMove()
        super.close()
        HUDDockPolicy.shared.update(self)
        presenceKeeper.update(self)
        boundsKeeper.update(self)
    }

    /// The keeper that tracks this window while it is ordered in (`HUDPresenceKeeper`); tests
    /// substitute their own.
    var presenceKeeper: HUDPresenceKeeper = .shared {
        didSet {
            guard oldValue !== presenceKeeper else { return }
            oldValue.forget(self)
            presenceKeeper.update(self)
        }
    }

    /// The keeper that keeps this window inside the visible screen across display changes and
    /// wake while `!allowsOffScreenFrame`; tests substitute their own.
    var boundsKeeper: HUDWindowBoundsKeeper = .shared {
        didSet {
            guard oldValue !== boundsKeeper else { return }
            oldValue.forget(self)
            boundsKeeper.update(self)
        }
    }

    // MARK: Hover windows on every Space

    /// Held until AppKit has processed the temporary move behaviour.
    private var movingToActiveSpace = false
    private var spaceMoveWork: HUDScheduledWork?
    /// Tests advance the move's run-loop wait without sleeping.
    var spaceScheduler: HUDScheduler = .main
    /// Bumped by every order-in; a scheduled Space check runs only if no order-in followed it.
    private var spaceCheckGeneration = 0
    /// `isOnActiveSpace` right after the latest order-in (what a panel reply reported).
    private var onActiveSpaceAtShow = true
    /// Test seam: false skips the show's re-assertion so the fallback can be tested alone.
    var reassertsSpacesOnShow = true

    /// Posted (object: the window) when the Space check after a hover show or a presence
    /// repair (`HUDPresenceKeeper`) finds the window somewhere other than `isOnActiveSpace` said
    /// before it, or had to bring it over (then once AppKit has caught up with the move).
    /// `HUDControlRouter` publishes `state` on it, so `onActiveSpace` settles for subscribers.
    public static let activeSpaceDidSettleNotification = Notification.Name("HUDPanelWindowActiveSpaceDidSettle")
    /// Initial wait after order-in, and the interval used to let each move and restoration
    /// reach the window server. AppKit learns where a window was put asynchronously, so
    /// `isOnActiveSpace` read sooner can still describe the desktop it was on before.
    static let spaceCheckDelay: TimeInterval = 0.15
    /// One wait for the move, then one for the restored all-Spaces behaviour to settle.
    static let spaceMoveSettleDelay = spaceCheckDelay * 2

    /// Every order-in of a hover window (`orderFrontRegardless`, `orderFront`,
    /// `makeKeyAndOrderFront`, HUDAnimation, `activateOnShow`) first re-asserts the hover
    /// Spaces behaviour (`reassertAllSpaces`). Returns whether this is a hover show to finish
    /// after ordering in.
    private func prepareHoverShow() -> Bool {
        guard behavior == .hover, !movingToActiveSpace else { return false }
        guard reassertsSpacesOnShow else { return true }
        rejoinAllSpaces()
        return true
    }

    /// Re-asserts this behaviour's every-Space membership (`reassertAllSpaces`): the hover
    /// Spaces behaviour keeping the window's other bits, or exactly `widgetCollectionBehavior`.
    /// A windowed window is left alone.
    func rejoinAllSpaces() {
        // An overlapping environment check must not clear the move before AppKit sends it.
        guard !movingToActiveSpace else { return }
        switch behavior {
        case .hover: reassertAllSpaces(Self.hoverBehavior(keeping: collectionBehavior))
        case .widget: reassertAllSpaces(Self.widgetCollectionBehavior)
        case .windowed: break
        }
    }

    /// Schedules the Space check for once the window server has settled, restarting the wait
    /// on every order-in so the check never reads state from before the latest show.
    private func finishHoverShow() {
        onActiveSpaceAtShow = isOnActiveSpace
        spaceCheckGeneration &+= 1
        scheduleSpaceCheck(afterMove: false)
    }

    private func scheduleSpaceCheck(afterMove: Bool) {
        let generation = spaceCheckGeneration
        // The move holds its temporary behaviour for one wait; the restored all-Spaces
        // behaviour then needs its own turn before its result can be published.
        let delay = afterMove ? Self.spaceMoveSettleDelay : Self.spaceCheckDelay
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.spaceCheckGeneration == generation,
                      self.behavior == .hover, self.isVisible else { return }
                if afterMove {
                    if self.movingToActiveSpace {
                        self.scheduleSpaceCheck(afterMove: true)
                        return
                    }
                    // A show uses the same server-aware failure handling as an environment
                    // change if the first move did not bring the panel back.
                    self.presenceKeeper.checkAfterShow(self)
                    NotificationCenter.default.post(name: Self.activeSpaceDidSettleNotification, object: self)
                } else if self.ensureOnActiveSpace() {
                    self.scheduleSpaceCheck(afterMove: true)
                } else if self.isOnActiveSpace != self.onActiveSpaceAtShow {
                    NotificationCenter.default.post(name: Self.activeSpaceDidSettleNotification, object: self)
                }
            }
        }
    }

    /// Brings an intended visible hover window over when the window server has it off
    /// screen, falling back to AppKit only if the server cannot list it.
    ///
    /// `isOnActiveSpace` is true for a window on the current Space of any display (with
    /// "Displays have separate Spaces", a panel on the other display's current desktop counts
    /// as on screen), so a panel shown on a second display is left alone.
    @discardableResult
    func ensureOnActiveSpace() -> Bool {
        guard behavior == .hover, isVisible, alphaValue > 0, !movingToActiveSpace,
              HUDParking.screenFrame(for: frame, among: presenceKeeper.probe.screens().map(\.frame)) != nil
        else { return false }
        let server = presenceKeeper.probe.serverWindow(self)
        guard server?.isOnScreen == false || (server == nil && !isOnActiveSpace) else { return false }
        HUDLog.presence.notice("moving \(self.logName, privacy: .public) to the active Space: still elsewhere after a show")
        moveToActiveSpace()
        return true
    }

    /// Brings a visible hover window to the active Space the way a windowed show does
    /// (`.moveToActiveSpace`, without switching Spaces or activating the app). The temporary
    /// behaviour stays set for a run-loop wait before restoring all-Spaces membership:
    /// clearing it in the same turn cancels the move if the membership repair does not take.
    /// A window that was key stays key. Called only for an off-screen window.
    func moveToActiveSpace() {
        guard behavior == .hover, isVisible, !movingToActiveSpace else { return }
        let hover = Self.hoverBehavior(keeping: collectionBehavior)
        let wasKey = isKeyWindow
        movingToActiveSpace = true
        // Ordering out resigns key; `orderFrontRegardless` neither makes it key nor activates
        // the app, so key status is given back explicitly.
        super.order(.out, relativeTo: 0)
        collectionBehavior = hover.subtracting(.canJoinAllSpaces).union(.moveToActiveSpace)
        super.orderFrontRegardless()
        if wasKey { makeKey() }
        spaceMoveWork = spaceScheduler.after(Self.spaceCheckDelay) { [weak self] in
            self?.cancelSpaceMove()
        }
    }

    /// Finishes a move, or cancels it before a hide, close or recipe change. Restoring the
    /// recipe never orders the window in, so a late completion cannot undo a hide.
    private func cancelSpaceMove() {
        guard movingToActiveSpace else { return }
        spaceMoveWork?.cancel()
        spaceMoveWork = nil
        movingToActiveSpace = false
        if behavior == .hover { rejoinAllSpaces() }
    }

    /// How the presence and full-screen logs name this window: its class, the first of
    /// `panelID`, `identifier`, `title` and accessibility label that is set, and its number.
    var logName: String {
        let name = [panelID, identifier?.rawValue, title, accessibilityLabel()].compactMap { $0 }.first { !$0.isEmpty }
        return "\(type(of: self))" + (name.map { " \"\($0)\"" } ?? "") + " #\(windowNumber)"
    }

    /// Level for a panel anchored under the notch or hanging from the menu bar: `.statusBar`
    /// (25), the lowest standard level above `.mainMenu` (24, where the menu bar itself and its
    /// own status-item menus draw) — anything at `.mainMenu` or below would be covered by the
    /// menu bar; `.statusBar` is the first level guaranteed to draw above it.
    public static let notchAnchorLevel: NSWindow.Level = .statusBar

    /// Moves the window to sit centered under the notch (or hanging from the menu bar where
    /// there is none), sized to `size`, and raises it to `notchAnchorLevel` so it draws above
    /// the menu bar. Frame math is `HUDNotchGeometry.anchorFrame(for:)`; call again after a
    /// resize or a screen change.
    public func anchorUnderNotch(size: CGSize, geometry: HUDNotchGeometry) {
        allowsOffScreenFrame = true
        level = Self.notchAnchorLevel
        setFrame(geometry.anchorFrame(for: size), display: true)
    }

    /// `anchorUnderNotch(size:geometry:)` reading live geometry off `screen`.
    public func anchorUnderNotch(size: CGSize, on screen: NSScreen) {
        anchorUnderNotch(size: size, geometry: HUDNotchGeometry(screen: screen))
    }
}

extension NSWindow {
    /// Sets `behavior` (which includes `.canJoinAllSpaces`) so the window server is sure to
    /// hear it. The window server can drop a window's all-Spaces membership while AppKit still
    /// holds `.canJoinAllSpaces`, and AppKit's setter skips an unchanged value, so assigning the
    /// same behaviour would not repair it; taking `.canJoinAllSpaces` out and putting it back
    /// makes AppKit send it again. Windows meant to be on every Space call this on every order-in,
    /// and `HUDPresenceKeeper` calls it for one it finds off the user's desktop.
    func reassertAllSpaces(_ behavior: NSWindow.CollectionBehavior) {
        collectionBehavior = behavior.subtracting(.canJoinAllSpaces)
        collectionBehavior = behavior
    }
}

/// Gives a menu bar HUD app a Dock tile and a ⌘-Tab entry while one of its windowed
/// panels (`HUDPanelWindow` with `behavior == .windowed` and `showsInDock`) is on screen,
/// and takes them away again when none is: `NSApp.setActivationPolicy(.regular)` while
/// such a window is visible, `hiddenPolicy` (`.accessory`) otherwise. HUDPanelWindow
/// reports its own visibility; apps need do nothing. To opt a window out, set its
/// `showsInDock` to false; to opt the whole app out, set `HUDDockPolicy.shared.isEnabled`
/// to false before showing anything.
@MainActor
public final class HUDDockPolicy {
    public static let shared = HUDDockPolicy()

    public var isEnabled = true
    /// The policy while no windowed panel is showing.
    public var hiddenPolicy: NSApplication.ActivationPolicy = .accessory
    /// Applies a policy; `NSApp.setActivationPolicy` unless replaced (tests).
    public var apply: (NSApplication.ActivationPolicy) -> Void = { policy in
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
    /// The policy last applied, nil before the first change.
    public private(set) var current: NSApplication.ActivationPolicy?

    private var showing = Set<ObjectIdentifier>()

    public init() {}

    /// Windows showing that want a Dock tile.
    public var visibleWindowedCount: Int { showing.count }

    /// Records whether `window` is a visible windowed panel that wants a Dock tile, and
    /// applies the resulting policy on change.
    public func update(_ window: HUDPanelWindow) {
        let key = ObjectIdentifier(window)
        let wants = window.behavior == .windowed && window.showsInDock && window.isVisible
        let changed = wants ? showing.insert(key).inserted : showing.remove(key) != nil
        guard changed, isEnabled else { return }
        let policy: NSApplication.ActivationPolicy = showing.isEmpty ? hiddenPolicy : .regular
        guard policy != current else { return }
        current = policy
        apply(policy)
    }
}
