import XCTest
import AppKit
@testable import HUDKit

@MainActor
final class HUDWindowBoundsKeeperTests: XCTestCase {
    private let laptop = (frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                          visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1084))
    private let external = (frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440),
                            visibleFrame: CGRect(x: 1728, y: 0, width: 2560, height: 1415))

    func testWindowedPanelClampsOffscreenSetFrameAndPreservesParkingOptOut() {
        let clock = ManualClock()
        let env = HUDEnvironmentMonitor(scheduler: clock.scheduler, workspaceCenter: nil, appCenter: nil)
        let keeper = HUDWindowBoundsKeeper(
            environment: env,
            screens: HUDWindowBoundsKeeper.Screens(all: { [self.laptop] }, fallback: { self.laptop.visibleFrame })
        )
        let w = HUDPanelWindow(contentRect: CGRect(x: 200, y: 100, width: 900, height: 640), behavior: .windowed)
        w.styleMask.insert(.resizable)
        w.minSize = CGSize(width: 420, height: 102)
        w.boundsKeeper = keeper
        defer { w.close() }

        XCTAssertFalse(w.allowsOffScreenFrame, "windowed panels constrain frames by default")

        // Setting a frame whose top is above the menu bar pulls it below visibleFrame.maxY.
        w.setFrame(CGRect(x: 475, y: 260, width: 1253, height: 1056), display: false)
        XCTAssertEqual(w.frame, CGRect(x: 475, y: 28, width: 1253, height: 1056))

        // Setting a frame taller/wider than the laptop shrinks it to fit visibleFrame.
        w.setFrame(CGRect(x: 475, y: 260, width: 1900, height: 1300), display: false)
        XCTAssertEqual(w.frame, CGRect(x: 0, y: 0, width: 1728, height: 1084))

        // Opting out (while parked) lets the window sit past the top edge unobstructed.
        w.allowsOffScreenFrame = true
        let parked = CGRect(x: 475, y: 1101, width: 900, height: 640)
        w.setFrame(parked, display: false)
        XCTAssertEqual(w.frame, parked)
    }

    func testUnpluggingExternalMonitorRefitsVisibleWindowedPanelOnSettle() {
        let clock = ManualClock()
        let env = HUDEnvironmentMonitor(scheduler: clock.scheduler, workspaceCenter: nil, appCenter: nil)
        var attached = [laptop, external]
        let keeper = HUDWindowBoundsKeeper(
            environment: env,
            screens: HUDWindowBoundsKeeper.Screens(all: { attached }, fallback: { attached.first?.visibleFrame })
        )
        let w = HUDPanelWindow(contentRect: CGRect(x: 2000, y: 100, width: 1400, height: 1300), behavior: .windowed)
        w.styleMask.insert(.resizable)
        w.minSize = CGSize(width: 420, height: 102)
        w.boundsKeeper = keeper
        defer { w.close() }

        w.orderFrontRegardless()
        XCTAssertTrue(keeper.isTracking(w))
        XCTAssertEqual(w.frame, CGRect(x: 2000, y: 100, width: 1400, height: 1300), "fits on external display")

        // Unplug external monitor; macOS migrates the borderless window onto the laptop without
        // clamping its top edge (simulated by bypassing clamping).
        attached = [laptop]
        w.allowsOffScreenFrame = true
        w.setFrame(CGRect(x: 475, y: 260, width: 1253, height: 1056), display: false)
        w.allowsOffScreenFrame = false
        XCTAssertEqual(w.frame, CGRect(x: 475, y: 260, width: 1253, height: 1056))

        // Environment monitor settles after screenParameters -> keeper pulls it below menu bar.
        env.note(.screenParameters)
        clock.advance(by: HUDEnvironmentMonitor.defaultSettleDelay)
        XCTAssertEqual(w.frame, CGRect(x: 475, y: 28, width: 1253, height: 1056))
    }

    func testUnpluggingExternalMonitorLeavesParkedAndHoverPanelsAlone() {
        let clock = ManualClock()
        let env = HUDEnvironmentMonitor(scheduler: clock.scheduler, workspaceCenter: nil, appCenter: nil)
        let keeper = HUDWindowBoundsKeeper(
            environment: env,
            screens: HUDWindowBoundsKeeper.Screens(all: { [self.laptop] }, fallback: { self.laptop.visibleFrame })
        )

        let parked = HUDPanelWindow(contentRect: CGRect(x: 100, y: 1101, width: 400, height: 300), behavior: .windowed)
        parked.boundsKeeper = keeper
        parked.allowsOffScreenFrame = true
        parked.orderFrontRegardless()
        defer { parked.close() }

        let hover = HUDPanelWindow(contentRect: CGRect(x: 100, y: 1101, width: 200, height: 100), behavior: .hover)
        hover.boundsKeeper = keeper
        hover.orderFrontRegardless()
        defer { hover.close() }

        XCTAssertFalse(keeper.isTracking(parked))
        XCTAssertFalse(keeper.isTracking(hover))

        env.note(.screenParameters)
        clock.advance(by: HUDEnvironmentMonitor.defaultSettleDelay)

        XCTAssertEqual(parked.frame.origin.y, 1101, accuracy: 0.5)
        XCTAssertEqual(hover.frame.origin.y, 1101, accuracy: 0.5)
    }

    func testShowingHiddenWindowedPanelAfterUnplugFitsItBeforeOrderIn() {
        let clock = ManualClock()
        let env = HUDEnvironmentMonitor(scheduler: clock.scheduler, workspaceCenter: nil, appCenter: nil)
        var attached = [laptop, external]
        let keeper = HUDWindowBoundsKeeper(
            environment: env,
            screens: HUDWindowBoundsKeeper.Screens(all: { attached }, fallback: { attached.first?.visibleFrame })
        )
        let w = HUDPanelWindow(contentRect: CGRect(x: 2000, y: 100, width: 1400, height: 1300), behavior: .windowed)
        w.styleMask.insert(.resizable)
        w.minSize = CGSize(width: 420, height: 102)
        w.boundsKeeper = keeper
        defer { w.close() }

        // Hidden while on external monitor, then external monitor is unplugged before it shows.
        attached = [laptop]
        w.orderFrontRegardless()
        XCTAssertEqual(w.frame, CGRect(x: 328, y: 0, width: 1400, height: 1084))
    }

    func testActiveSpaceOnlyChangeDoesNotRefit() {
        let clock = ManualClock()
        let env = HUDEnvironmentMonitor(scheduler: clock.scheduler, workspaceCenter: nil, appCenter: nil)
        let keeper = HUDWindowBoundsKeeper(
            environment: env,
            screens: HUDWindowBoundsKeeper.Screens(all: { [self.laptop] }, fallback: { self.laptop.visibleFrame })
        )
        let w = HUDPanelWindow(contentRect: CGRect(x: 200, y: 100, width: 900, height: 640), behavior: .windowed)
        w.boundsKeeper = keeper
        w.orderFrontRegardless()
        defer { w.close() }

        var refits = 0
        keeper.onRefit = { _, _, _ in refits += 1 }
        env.note(.activeSpace)
        clock.advance(by: HUDEnvironmentMonitor.defaultSettleDelay)
        XCTAssertEqual(refits, 0)
    }
}
