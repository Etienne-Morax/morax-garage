import XCTest
@testable import MoraxCockpitKit

final class ProjectRootsStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suiteName = "com.morax.cockpit.tests.project-roots"
    private let home = URL(fileURLWithPath: "/Users/tester")

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func store(existing: Set<String>) -> ProjectRootsStore {
        ProjectRootsStore(defaults: defaults, homeDirectory: home, fileExists: { existing.contains($0) })
    }

    func testUsesTheUsualFoldersFoundOnThisMacUntilEdited() {
        let store = store(existing: ["/Users/tester/GitHub", "/Users/tester/Documents/Claude/Projects"])

        XCTAssertFalse(store.isCustomized)
        XCTAssertEqual(store.paths, ["/Users/tester/GitHub", "/Users/tester/Documents/Claude/Projects"])
        XCTAssertEqual(store.roots.map(\.path), ["/Users/tester/GitHub", "/Users/tester/Documents/Claude/Projects"])
    }

    func testAnEditedListReplacesTheUsualFolders() {
        let store = store(existing: ["/Users/tester/GitHub", "/Volumes/Work/code"])
        store.save(["/Volumes/Work/code"])

        XCTAssertTrue(store.isCustomized)
        XCTAssertEqual(store.roots.map(\.path), ["/Volumes/Work/code"])
    }

    func testAnEmptyEditedListScansNothing() {
        let store = store(existing: ["/Users/tester/GitHub"])
        store.save([])

        XCTAssertTrue(store.isCustomized)
        XCTAssertEqual(store.roots, [])
    }

    func testSaveTrimsDropsBlanksAndDuplicates() {
        let store = store(existing: [])
        store.save([" /Volumes/Work/code ", "", "/Volumes/Work/code/", "/Volumes/Work/../Work/code", "/Users/tester/dev"])

        XCTAssertEqual(store.paths, ["/Volumes/Work/code", "/Users/tester/dev"])
    }

    func testFoldersThatNoLongerExistStayListedButAreNotScanned() {
        let store = store(existing: ["/Users/tester/dev"])
        store.save(["/Volumes/Unplugged/code", "/Users/tester/dev"])

        XCTAssertEqual(store.paths.count, 2)
        XCTAssertEqual(store.roots.map(\.path), ["/Users/tester/dev"])
    }

    func testResetGoesBackToTheUsualFolders() {
        let store = store(existing: ["/Users/tester/Projects"])
        store.save(["/Volumes/Work/code"])
        store.reset()

        XCTAssertFalse(store.isCustomized)
        XCTAssertEqual(store.paths, ["/Users/tester/Projects"])
    }
}
