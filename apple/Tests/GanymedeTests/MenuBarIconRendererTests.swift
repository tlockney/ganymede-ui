#if os(macOS)
import AppKit
import XCTest

/// `MenuBarIconRenderer` loads its SF Symbols once and reuses images (#1181):
/// a symbol lookup inside a drawing handler made CoreUI reopen the helper's
/// bundle catalog on every redraw, which failed after an update replaced the
/// bundle on disk.
final class MenuBarIconRendererTests: XCTestCase {
    func testGlyphsAreLoadedOnceUpFront() {
        XCTAssertNotNil(MenuBarIconRenderer.glyphs["book.closed"])
        XCTAssertNotNil(MenuBarIconRenderer.glyphs["book.closed.fill"])
    }

    func testSameStateReturnsTheSameImage() {
        let first = MenuBarIconRenderer.image(for: .runningIdle, differentiateWithoutColor: false)
        let second = MenuBarIconRenderer.image(for: .runningIdle, differentiateWithoutColor: false)
        XCTAssertTrue(first === second)
    }

    func testOnlyTheBusyStateDependsOnDifferentiateWithoutColor() {
        let idleOff = MenuBarIconRenderer.image(for: .runningIdle, differentiateWithoutColor: false)
        let idleOn = MenuBarIconRenderer.image(for: .runningIdle, differentiateWithoutColor: true)
        XCTAssertTrue(idleOff === idleOn)
        let busyOff = MenuBarIconRenderer.image(for: .runningBusy, differentiateWithoutColor: false)
        let busyOn = MenuBarIconRenderer.image(for: .runningBusy, differentiateWithoutColor: true)
        XCTAssertFalse(busyOff === busyOn)
    }

    func testStoppedIsATemplateAndTheOthersAreNot() {
        XCTAssertTrue(MenuBarIconRenderer.image(for: .stopped, differentiateWithoutColor: false).isTemplate)
        XCTAssertFalse(MenuBarIconRenderer.image(for: .runningBusy, differentiateWithoutColor: false).isTemplate)
        XCTAssertEqual(MenuBarIconRenderer.image(for: .stopped).size, MenuBarIconRenderer.iconSize)
    }
}
#endif
