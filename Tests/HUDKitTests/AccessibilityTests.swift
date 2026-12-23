import XCTest
@testable import HUDKit

/// The wording and the way of asking per macOS release. Nothing here prompts or opens Settings.
final class AccessibilityTests: XCTestCase {
    func testInstructionsNameTheAppAndThePane() {
        let text = HUDAccessibility.instructions(for: "TallyHUD")
        XCTAssertTrue(text.contains(HUDAccessibility.paneName))
        XCTAssertTrue(text.contains("enable TallyHUD"))
        XCTAssertTrue(text.contains("+"), "says how to add an app that is not listed")
    }

    func testPaneAndRequestFollowTheMacOSRelease() {
        if #available(macOS 27.3, *) {
            XCTAssertEqual(HUDAccessibility.paneName, "System & App Protection Override")
            XCTAssertTrue(HUDAccessibility.usesSettingsForRequests)
        } else {
            XCTAssertNotEqual(HUDAccessibility.paneName, "System & App Protection Override")
            XCTAssertFalse(HUDAccessibility.usesSettingsForRequests)
        }
    }

    func testScopeAgreesWithTrust() {
        XCTAssertEqual(HUDAccessibility.Scope.current == .none, !HUDAccessibility.isTrusted)
    }

    func testScopeRawValuesAreTheReportedOnes() {
        XCTAssertEqual([HUDAccessibility.Scope.none, .selectedApps, .systemWide].map(\.rawValue),
                       ["none", "selectedApps", "systemWide"])
    }
}
