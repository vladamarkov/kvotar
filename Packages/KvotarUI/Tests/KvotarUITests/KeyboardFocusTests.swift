import XCTest
import SwiftUI
import AppKit
@testable import KvotarUI

/// `KeyboardFocus`: the popover's plan row and `Hide this suggestion` keep focus only when it
/// arrives from the Tab key, and only then draw their focus mark.
@MainActor
final class KeyboardFocusTests: XCTestCase {

    private func key(_ type: NSEvent.EventType, _ code: UInt16, _ chars: String,
                     _ flags: NSEvent.ModifierFlags = [], at time: TimeInterval = 100) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: time, windowNumber: 0, context: nil,
            characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
    }

    private func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: 100, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func keyboard(_ event: NSEvent?) -> Bool {
        KeyboardFocus.arrivedByKeyboard(event, now: 100.5)
    }

    /// Tab and Shift-Tab bring focus from the keyboard, pressed or just released; a click, a
    /// window opening with no event or by a shortcut, Return, Space and an old Tab do not.
    func testOnlyARecentTabBringsFocus() throws {
        XCTAssertTrue(keyboard(try key(.keyDown, 48, "\t")))
        XCTAssertTrue(keyboard(try key(.keyDown, 48, "\u{19}", .shift)))
        XCTAssertTrue(keyboard(try key(.keyUp, 48, "\t")), "handled after the release")
        XCTAssertFalse(keyboard(nil), "a window opening by itself")
        XCTAssertFalse(keyboard(try key(.keyDown, 48, "\t", at: 90)), "a Tab long before, still the last event")
        XCTAssertFalse(keyboard(try key(.keyDown, 36, "\r")))
        XCTAssertFalse(keyboard(try key(.keyDown, 49, " ")))
        XCTAssertFalse(keyboard(try key(.keyUp, 49, " ")))
        XCTAssertFalse(keyboard(try key(.keyDown, 40, "k", [.command, .shift])), "a shortcut that opens a window")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp, .rightMouseDown] {
            XCTAssertFalse(keyboard(try mouse(type)), "\(type)")
        }
    }

    /// Focus from Tab is kept and marked; any other arrival is given back, unmarked; focus leaving
    /// takes the mark with it.
    func testWhatAViewKeeps() throws {
        let tab = try key(.keyDown, 48, "\t")
        func settle(_ focused: Bool, _ event: NSEvent?) -> (keep: Bool, mark: Bool) {
            KeyboardFocus.settle(focused: focused, event: event, now: 100.5)
        }
        XCTAssertTrue(settle(true, tab) == (true, true))
        XCTAssertTrue(settle(true, try mouse(.leftMouseDown)) == (false, false))
        XCTAssertTrue(settle(true, nil) == (false, false))
        XCTAssertTrue(settle(false, tab) == (false, false))
    }
}

/// Test windows: events reach them as in the running app, through the app's event queue, so
/// `NSApp.currentEvent` is the event being handled, with the run loop turning between a press and
/// its release.
@MainActor
enum TestEvents {
    /// Delivers `event` through the queue to `window`.
    static func deliver(_ event: NSEvent, to window: NSWindow) {
        _ = NSApplication.shared
        NSApp.postEvent(event, atStart: false)
        while let next = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(1),
                                         inMode: .default, dequeue: true) {
            if next.type == event.type, abs(next.timestamp - event.timestamp) < 0.001 {
                window.sendEvent(next)
                break
            }
            NSApp.sendEvent(next)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    /// The event a window opens on, as a click on the menu bar item opens the popover: the app's
    /// current event is no longer whatever came before.
    static func opening() throws {
        _ = NSApplication.shared
        let event = try XCTUnwrap(NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
            subtype: 0, data1: 0, data2: 0))
        NSApp.postEvent(event, atStart: false)
        while let next = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(1),
                                         inMode: .default, dequeue: true) {
            NSApp.sendEvent(next)
            if next.type == .applicationDefined { break }
        }
    }

    static func press(_ code: UInt16, _ chars: String, in window: NSWindow) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            deliver(try XCTUnwrap(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: chars,
                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)), to: window)
        }
    }

    /// A click at `point`, in the window's coordinates.
    static func click(_ point: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            deliver(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)),
                    to: window)
        }
    }

    /// Lets the run loop turn for `seconds`, from a test that is async too.
    static func wait(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    static func tab(_ window: NSWindow) throws { try press(48, "\t", in: window) }
    static func space(_ window: NSWindow) throws { try press(49, " ", in: window) }
    static func returnKey(_ window: NSWindow) throws { try press(36, "\r", in: window) }
}
