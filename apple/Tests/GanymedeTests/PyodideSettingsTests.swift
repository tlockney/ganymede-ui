import Foundation
import WebKit
import XCTest

final class PyodideSettingsTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "PyodideSettingsTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testAllowPackageInstallsDefaultsToTrueAndPersistsChanges() {
        XCTAssertTrue(PyodideSettings.allowPackageInstalls(defaults: defaults))

        PyodideSettings.setAllowPackageInstalls(false, defaults: defaults)
        XCTAssertFalse(PyodideSettings.allowPackageInstalls(defaults: defaults))

        PyodideSettings.setAllowPackageInstalls(true, defaults: defaults)
        XCTAssertTrue(PyodideSettings.allowPackageInstalls(defaults: defaults))
    }

    @MainActor
    func testPageScriptInjectsBooleanSettingBeforeLoad() {
        XCTAssertEqual(
            PyodideSettings.pageScriptSource(allowPackageInstalls: true),
            "window.ganymedePyodideInstallPackages = true;"
        )
        XCTAssertEqual(
            PyodideSettings.pageScriptSource(allowPackageInstalls: false),
            "window.ganymedePyodideInstallPackages = false;"
        )

        PyodideSettings.setAllowPackageInstalls(false, defaults: defaults)
        let script = PyodideSettings.pageScript(defaults: defaults)
        XCTAssertEqual(script.injectionTime, .atDocumentStart)
        XCTAssertTrue(script.isForMainFrameOnly)
        XCTAssertEqual(script.source, "window.ganymedePyodideInstallPackages = false;")
    }
}
