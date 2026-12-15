import XCTest

/// What the page's `notify` message becomes, and where a tap on the
/// notification goes (#1391).
final class JournalNotificationsTests: XCTestCase {
    private func message(
        id: String? = "Trend.ipynb#c1", title: String? = "Agent asks in Trend",
        body: String? = "Which file?", path: String? = "Trend.ipynb"
    ) -> [String: Any] {
        var fields: [String: Any] = [:]
        if let id { fields["id"] = id }
        if let title { fields["title"] = title }
        if let body { fields["body"] = body }
        if let path { fields["path"] = path }
        return fields
    }

    func testParsesThePagesMessage() throws {
        let n = try XCTUnwrap(JournalNotification(body: message()))
        XCTAssertEqual(
            n, JournalNotification(
                id: "Trend.ipynb#c1", title: "Agent asks in Trend", body: "Which file?", path: "Trend.ipynb"))
    }

    func testRefusesAMessageWithoutAnIdATitleOrAPath() {
        XCTAssertNil(JournalNotification(body: message(id: nil)))
        XCTAssertNil(JournalNotification(body: message(title: "")))
        XCTAssertNil(JournalNotification(body: message(path: nil)))
        XCTAssertNil(JournalNotification(body: message(path: "")))
        XCTAssertNil(JournalNotification(body: "not an object"))
    }

    func testAMissingBodyIsEmptyAndALongOneIsCut() throws {
        XCTAssertEqual(try XCTUnwrap(JournalNotification(body: message(body: nil))).body, "")
        let long = String(repeating: "x", count: 2_000)
        let n = try XCTUnwrap(JournalNotification(body: message(title: long, body: long)))
        XCTAssertEqual(n.title.count, JournalNotification.maxTitle)
        XCTAssertEqual(n.body.count, JournalNotification.maxBody)
    }

    // MARK: Routing a tap

    func testATapOpensTheJournalWithTheOpenLink() throws {
        let n = try XCTUnwrap(JournalNotification(body: message(path: "My Notes/Trend & fit.ipynb")))
        let url = try XCTUnwrap(JournalNotification.openURL(userInfo: n.userInfo))
        // The route is the existing `ganymede://open`, whatever the path holds.
        let request = try AppURL(url)
        XCTAssertEqual(request.command, .open(path: "My Notes/Trend & fit.ipynb"))
        XCTAssertFalse(request.runsCode)
    }

    func testANotificationWithoutAPathOpensNothing() {
        XCTAssertNil(JournalNotification.openURL(userInfo: [:]))
        XCTAssertNil(JournalNotification.openURL(userInfo: [JournalNotification.pathKey: ""]))
        XCTAssertNil(JournalNotification.openURL(userInfo: [JournalNotification.pathKey: 3]))
    }
}
