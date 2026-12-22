import XCTest
import HUDFileSearch

final class FileNamePredicateTests: XCTestCase {
    func testLiteralsAndWhitespace() {
        let file = [NSMetadataItemFSNameKey: "Café-2026.pdf"]
        for term in [" cafe\t pdf ", "2026 café", "ca"] {
            XCTAssertTrue(FileNameQuery.predicate(term).evaluate(with: file))
        }
        for term in ["", "  ", "*", "?", "\\", "2026 jpg"] {
            XCTAssertFalse(FileNameQuery.predicate(term).evaluate(with: file))
        }
    }
}

extension FileNamePredicateTests {
    func testSnapshotBoundsAndRoundTrip() throws {
        let snapshot = FileSearchSnapshot(paths: ["/a b", "/résumé"], truncated: true)
        XCTAssertEqual(try FileSearchSnapshot.decode(snapshot.encoded()), snapshot)
        for paths in [["../tmp"], ["/a", "/a"], ["/.ssh/key"], ["/a/../b"], (0...100).map { "/file-\($0)" }] {
            XCTAssertThrowsError(try FileSearchSnapshot(paths: paths, truncated: false).encoded())
        }
        XCTAssertThrowsError(try FileSearchSnapshot.decode(#"{"version":2,"paths":[],"truncated":false}"#))
    }
}
