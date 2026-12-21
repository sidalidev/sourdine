import AppKit
import SourdineCore
import XCTest
@testable import Sourdine

/// Real clicks on the real alert window, sent inside this process: the mouse doesn't move.
@MainActor
final class AlertTests: XCTestCase {
    private var model: Model { .shared }
    private var decided: [(name: String, choice: Choice, onlyThisTime: Bool)] = []

    override func setUp() async throws {
        try XCTSkipIf(NSScreen.main == nil, "needs a screen")
        NSApplication.shared.setActivationPolicy(.accessory)
        model.onDecide = { [weak self] in self?.decided.append(($0.identity.name, $1, $2)) }
    }

    override func tearDown() async throws { model.onDecide = nil }

    private func row(_ name: String, trust: Trust = .developer("Someone"), direct: Bool = false) -> Guard.Row {
        Guard.Row(handle: name, pid: 1, identity: Identity(key: "team/X/\(name)", name: name, trust: trust, path: "/System/Applications/Chess.app"),
                  executable: "", openedBy: nil, started: nil, since: Date(), listening: true, choice: nil, hears: .silence, direct: direct,
                  silencedByAnother: false, outOfReach: false)
    }

    private func settle(_ seconds: Double = 0.4) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func alert(_ rows: [Guard.Row], driver: Guard.Driver = .ready) -> AlertWindow {
        var state = Guard.Snapshot()
        state.driver = driver
        state.asks = rows
        model.show(state)
        let window = AlertWindow(model: model)
        window.show()
        settle()
        return window
    }

    /// Where things are in a card, from its bottom left corner (see AlertCard and Tokens).
    private enum Spot {
        static let allow = NSPoint(x: 70, y: 62), mute = NSPoint(x: 186, y: 62), jam = NSPoint(x: 302, y: 62)
        static let onlyUntilItQuits = NSPoint(x: 26, y: 26)
        static func of(_ choice: Choice) -> NSPoint { choice == .allow ? allow : choice == .mute ? mute : jam }
    }

    private func click(_ point: NSPoint, in window: AlertWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: window.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.panel.sendEvent(event)
            settle(0.05)
        }
        settle(0.2)
    }

    func testTheFirstClickDecides() throws {
        for choice in Choice.allCases {
            decided = []
            let window = alert([row("Chess")])
            XCTAssertTrue(window.panel.isVisible)
            try click(Spot.of(choice), in: window)
            XCTAssertEqual(decided.map(\.choice), [choice])
            XCTAssertEqual(decided.map(\.onlyThisTime), [false])
            window.hide()
        }
    }

    func testOnlyUntilItQuits() throws {
        let window = alert([row("Chess")])
        try click(Spot.onlyUntilItQuits, in: window)
        try click(Spot.mute, in: window)
        XCTAssertEqual(decided.map(\.onlyThisTime), [true])
        window.hide()
    }

    func testAnAppAroundSourdineCannotBeJammed() throws {
        let window = alert([row("Chess", direct: true)])
        try click(Spot.jam, in: window)
        XCTAssertTrue(decided.isEmpty)
        try click(Spot.mute, in: window)
        XCTAssertEqual(decided.map(\.choice), [.mute])
        window.hide()
    }

    func testTheAlertStaysOnScreenAndDoesNotTakeTheKeyboard() throws {
        let before = NSWorkspace.shared.frontmostApplication
        let window = alert([row("One"), row("Two", trust: .anonymous), row("Three"), row("Four")])
        let area = try XCTUnwrap(NSScreen.main?.visibleFrame)
        XCTAssertTrue(area.contains(window.panel.frame), "\(window.panel.frame) in \(area)")
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication, before)
        window.hide()
    }
}
