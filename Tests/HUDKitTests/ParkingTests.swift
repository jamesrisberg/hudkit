import XCTest
@testable import HUDKit

final class ParkingTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let frame = CGRect(x: 100, y: 200, width: 300, height: 400)

    func testOffScreenFrames() {
        XCTAssertEqual(HUDParking.offScreenFrame(for: frame, edge: .left, peek: 8, in: screen),
                       CGRect(x: -292, y: 200, width: 300, height: 400))
        XCTAssertEqual(HUDParking.offScreenFrame(for: frame, edge: .right, peek: 8, in: screen),
                       CGRect(x: 992, y: 200, width: 300, height: 400))
        XCTAssertEqual(HUDParking.offScreenFrame(for: frame, edge: .top, peek: 10, in: screen),
                       CGRect(x: 100, y: 790, width: 300, height: 400))
        XCTAssertEqual(HUDParking.offScreenFrame(for: frame, edge: .bottom, peek: 10, in: screen),
                       CGRect(x: 100, y: -390, width: 300, height: 400))
    }

    func testPeekIsVisibleSliverOnSecondaryScreen() {
        let second = CGRect(x: 1000, y: -200, width: 1200, height: 900)
        let f = CGRect(x: 1500, y: 0, width: 200, height: 100)
        for edge in HUDEdge.allCases {
            let parked = HUDParking.offScreenFrame(for: f, edge: edge, peek: 6, in: second)
            let visible = parked.intersection(second)
            XCTAssertEqual(edge == .left || edge == .right ? visible.width : visible.height, 6, accuracy: 0.001, "\(edge)")
            XCTAssertEqual(parked.size, f.size)
        }
    }

    func testOtherAxisClampedAndPeekBounded() {
        let hanging = CGRect(x: 100, y: 700, width: 300, height: 400) // top overhangs
        XCTAssertEqual(HUDParking.offScreenFrame(for: hanging, edge: .left, peek: 5, in: screen).minY, 400)
        XCTAssertEqual(HUDParking.offScreenFrame(for: frame, edge: .left, peek: 1000, in: screen).minX, 0, "peek capped at the frame size")
        XCTAssertEqual(HUDParking.offScreenFrame(for: frame, edge: .right, peek: -5, in: screen).minX, 1000)
    }

    func testRestFrame() {
        XCTAssertEqual(HUDParking.restFrame(for: frame, in: screen), frame)
        XCTAssertEqual(HUDParking.restFrame(for: CGRect(x: -292, y: 200, width: 300, height: 400), in: screen).origin, CGPoint(x: 0, y: 200))
        XCTAssertEqual(HUDParking.restFrame(for: CGRect(x: 900, y: 700, width: 300, height: 400), in: screen).origin, CGPoint(x: 700, y: 400))
        XCTAssertEqual(HUDParking.restFrame(for: CGRect(x: 50, y: 50, width: 2000, height: 100), in: screen).origin, CGPoint(x: 0, y: 50))
        // A frame taller than the screen keeps its top edge aligned to screen.maxY (not bottom),
        // so the top drag bar stays reachable inside bounds.
        XCTAssertEqual(HUDParking.restFrame(for: CGRect(x: 50, y: 200, width: 300, height: 1200), in: screen),
                       CGRect(x: 50, y: -400, width: 300, height: 1200))
        // Parking then resting round-trips to an on-screen frame of the same size.
        for edge in HUDEdge.allCases {
            let parked = HUDParking.offScreenFrame(for: frame, edge: edge, peek: 8, in: screen)
            XCTAssertTrue(screen.contains(HUDParking.restFrame(for: parked, in: screen)))
        }
    }

    func testFittedFrameShrinksOversizedResizableAndAnchorsTopWhenFixed() {
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1084)
        // Window fits in size, but top is 232pt above the menu bar (unplugged taller monitor).
        XCTAssertEqual(
            HUDParking.fittedFrame(for: CGRect(x: 475, y: 260, width: 1253, height: 1056),
                                   in: visible, minSize: CGSize(width: 420, height: 102), resizable: true),
            CGRect(x: 475, y: 28, width: 1253, height: 1056)
        )
        // Resizable window larger than the laptop screen shrinks to fit visibleFrame.
        XCTAssertEqual(
            HUDParking.fittedFrame(for: CGRect(x: 475, y: 260, width: 1900, height: 1300),
                                   in: visible, minSize: CGSize(width: 420, height: 102), resizable: true),
            CGRect(x: 0, y: 0, width: 1728, height: 1084)
        )
        // Resizable window never shrinks below minSize on a tiny screen, and still aligns its top edge.
        let tiny = CGRect(x: 0, y: 0, width: 300, height: 200)
        XCTAssertEqual(
            HUDParking.fittedFrame(for: CGRect(x: 100, y: 100, width: 600, height: 500),
                                   in: tiny, minSize: CGSize(width: 420, height: 250), resizable: true),
            CGRect(x: 0, y: -50, width: 420, height: 250)
        )
        // Non-resizable window taller than the screen keeps its size and aligns top edge to visible.maxY.
        XCTAssertEqual(
            HUDParking.fittedFrame(for: CGRect(x: 100, y: 260, width: 800, height: 1300),
                                   in: visible, resizable: false),
            CGRect(x: 100, y: -216, width: 800, height: 1300)
        )
    }

    func testEnsureReachablePreservesGoodFramesAndRepairsStrandedOnes() {
        let laptop = (frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                      visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1084))
        let external = (frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440),
                        visibleFrame: CGRect(x: 1728, y: 0, width: 2560, height: 1415))
        let minSize = CGSize(width: 420, height: 102)

        // Comfortably on screen: untouched.
        let normal = CGRect(x: 200, y: 100, width: 1000, height: 800)
        XCTAssertEqual(HUDParking.ensureReachable(frame: normal, among: [laptop], fallback: laptop.visibleFrame, minSize: minSize), normal)

        // Slightly off right edge with plenty of top bar grabbable: untouched.
        let nudged = CGRect(x: 1400, y: 100, width: 800, height: 600)
        XCTAssertEqual(HUDParking.ensureReachable(frame: nudged, among: [laptop], fallback: laptop.visibleFrame, minSize: minSize), nudged)

        // Straddling two attached displays: untouched.
        XCTAssertEqual(HUDParking.ensureReachable(frame: nudged, among: [laptop, external], fallback: laptop.visibleFrame, minSize: minSize), nudged)

        // Top bar above the menu bar / viewport: pulled down below visibleFrame.maxY.
        let aboveViewport = CGRect(x: 475, y: 260, width: 1253, height: 1056)
        XCTAssertEqual(HUDParking.ensureReachable(frame: aboveViewport, among: [laptop], fallback: laptop.visibleFrame, minSize: minSize),
                       CGRect(x: 475, y: 28, width: 1253, height: 1056))

        // Top bar tucked behind the 33pt menu bar (maxY=1110 > 1084): pulled down.
        let behindMenuBar = CGRect(x: 100, y: 100, width: 1200, height: 1010)
        XCTAssertEqual(HUDParking.ensureReachable(frame: behindMenuBar, among: [laptop], fallback: laptop.visibleFrame, minSize: minSize),
                       CGRect(x: 100, y: 74, width: 1200, height: 1010))

        // Stranded completely on unplugged external monitor coordinates and oversized: shrunk onto laptop.
        let stranded = CGRect(x: 2200, y: 300, width: 1400, height: 1300)
        XCTAssertEqual(HUDParking.ensureReachable(frame: stranded, among: [laptop], fallback: laptop.visibleFrame, minSize: minSize),
                       CGRect(x: 328, y: 0, width: 1400, height: 1084))

        // Almost entirely off the right edge (only 18pt showing): pulled back inside.
        let almostGone = CGRect(x: 1710, y: 100, width: 800, height: 600)
        XCTAssertEqual(HUDParking.ensureReachable(frame: almostGone, among: [laptop], fallback: laptop.visibleFrame, minSize: minSize),
                       CGRect(x: 928, y: 100, width: 800, height: 600))
    }

    func testNearestEdge() {
        XCTAssertEqual(HUDParking.nearestEdge(for: CGRect(x: 10, y: 300, width: 50, height: 50), in: screen), .left)
        XCTAssertEqual(HUDParking.nearestEdge(for: CGRect(x: 940, y: 300, width: 50, height: 50), in: screen), .right)
        XCTAssertEqual(HUDParking.nearestEdge(for: CGRect(x: 400, y: 760, width: 50, height: 30), in: screen), .top)
        XCTAssertEqual(HUDParking.nearestEdge(for: CGRect(x: 400, y: 5, width: 50, height: 30), in: screen), .bottom)
    }

    func testTimings() {
        XCTAssertEqual(HUDAnimation.revealDuration, 0.22)
        XCTAssertEqual(HUDAnimation.concealDuration, 0.18)
    }

    func testSpringSettles() {
        var s = HUDSpring(0)
        s.target = 100
        var settled = false
        for _ in 0..<600 where !settled { settled = s.step(dt: 1.0 / 120, stiffness: 260, damping: 0.72, epsilon: 0.2) }
        XCTAssertTrue(settled)
        XCTAssertEqual(s.value, 100)
        s.jump(to: 5)
        XCTAssertEqual(s, { var t = HUDSpring(5); t.velocity = 0; return t }())
    }
}
