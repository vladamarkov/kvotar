import XCTest
import SwiftUI
@testable import KvotarUI

/// The window's and its sheets' prominent buttons (`Compare plans`, `Write to your admin`, each
/// sheet's default button) are drawn prominent only while their window is active. In an inactive
/// window (another app in front) they take Kvotar's own quiet look, drawn by SwiftUI alone, with a
/// label readable against its own fill, never a white label on a white button or an empty gap.
@MainActor
final class PlanCheckProminentButtonTests: XCTestCase {

    func testProminentOnlyWhileActive() {
        XCTAssertTrue(PlanCheckProminence.prominent(.key))
        XCTAssertTrue(PlanCheckProminence.prominent(.active), "the window under one of its sheets")
        XCTAssertFalse(PlanCheckProminence.prominent(.inactive), "another app in front")
    }

    /// Every prominent button in the window and its sheets goes through the one modifier.
    func testEveryProminentButtonFollowsTheWindow() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/KvotarUI/Views/PlanCheck")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        var uses = 0
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            uses += source.components(separatedBy: ".planCheckProminent(").count - 1
            for raw in [".buttonStyle(.borderedProminent)", ".keyboardShortcut(.defaultAction)"] {
                let count = source.components(separatedBy: raw).count - 1
                // The modifier itself applies each once.
                let allowed = source.contains("struct PlanCheckProminentModifier") ? 1 : 0
                XCTAssertEqual(count, allowed, "\(file.lastPathComponent): \(raw)")
            }
        }
        XCTAssertEqual(uses, 6, "Compare plans or Write to your admin twice in the window, four sheet buttons")
    }

    // MARK: Going from key to inactive

    /// A window that says it is key, or not, as the test sets it, and tells SwiftUI through the
    /// same notifications AppKit sends. The test process can never be the active app, so no real
    /// window of it ever becomes key.
    private final class SwitchedWindow: NSWindow {
        private var key = false
        override var isKeyWindow: Bool { key }
        override var isMainWindow: Bool { key }
        override var canBecomeKey: Bool { true }
        func set(key: Bool) {
            self.key = key
            for name in key ? [NSWindow.didBecomeMainNotification, NSWindow.didBecomeKeyNotification]
                            : [NSWindow.didResignMainNotification, NSWindow.didResignKeyNotification] {
                NotificationCenter.default.post(name: name, object: self)
            }
            if key { becomeKey(); becomeMain() } else { resignKey(); resignMain() }
        }
    }

    private struct Shown {
        let hosting: NSView
        let window: SwitchedWindow
        let inset: CGFloat
    }

    /// The button alone in a `What to do` box, in a window that was key and is now inactive, the
    /// way the running app goes when another app comes in front.
    private func shownKeyThenInactive(defaultAction: Bool, disabled: Bool = false, dark: Bool) -> Shown {
        let inset: CGFloat = 12
        let button = Button("Compare plans") {}
            .planCheckProminent(defaultAction: defaultAction)
            .controlSize(defaultAction ? .regular : .large)
            .disabled(disabled)
            .fixedSize()
            .padding(inset)
            .background(Theme.sectionFill)
        let hosting = NSHostingView(rootView: button)
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
        let window = SwitchedWindow(contentRect: hosting.frame.offsetBy(dx: -20_000, dy: -20_000),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.set(key: true)
        window.orderFront(nil)
        settle()
        XCTAssertTrue(hasAppKitButton(hosting), "while key, the system's own prominent button, as before")
        window.set(key: false)
        settle()
        return Shown(hosting: hosting, window: window, inset: inset)
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }

    /// Whether AppKit draws a button here. AppKit draws its bezel and SwiftUI its label, each from
    /// its own idea of the window's state.
    private func hasAppKitButton(_ view: NSView) -> Bool {
        view is NSButton || view.subviews.contains { hasAppKitButton($0) }
    }

    /// The system styles hand the button to AppKit, which draws the bezel from the real window's
    /// and app's state while SwiftUI picks the label's colour from its own: a white label on the
    /// inactive white bezel. Swapping to `.bordered` at the change (c14-5) put a new AppKit button
    /// in the inactive window, drawn as an empty gap. While inactive, SwiftUI draws it alone.
    func testInactiveButtonsAreDrawnBySwiftUIAlone() {
        for defaultAction in [false, true] {
            let shown = shownKeyThenInactive(defaultAction: defaultAction, dark: false)
            defer { shown.window.orderOut(nil); shown.window.contentView = nil }
            XCTAssertFalse(hasAppKitButton(shown.hosting), "defaultAction \(defaultAction): no AppKit button while inactive")
            shown.window.set(key: true)
            settle()
            XCTAssertTrue(hasAppKitButton(shown.hosting), "defaultAction \(defaultAction): the system's look again once key")
        }
    }

    /// The label against the button's own fill, read from the drawn pixels: at least 4.5:1, light
    /// and dark, for the window's buttons and the sheets' default buttons.
    func testInactiveLabelsAreReadable() throws {
        for dark in [false, true] {
            for defaultAction in [false, true] {
                let shown = shownKeyThenInactive(defaultAction: defaultAction, dark: dark)
                defer { shown.window.orderOut(nil); shown.window.contentView = nil }
                let ratio = try labelContrast(shown)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "dark \(dark), defaultAction \(defaultAction)")
            }
        }
    }

    /// The button's fill is the most common colour inside it; its label is the pixel that differs
    /// most from that fill.
    private func labelContrast(_ shown: Shown) throws -> Double {
        let hosting = shown.hosting
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / hosting.bounds.width
        let edge = Int((shown.inset + 4) * scale)
        var counts: [Int: Int] = [:]
        var pixels: [Double] = []
        for y in edge..<(rep.pixelsHigh - edge) {
            for x in edge..<(rep.pixelsWide - edge) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let r = Int(c.redComponent * 255), g = Int(c.greenComponent * 255), b = Int(c.blueComponent * 255)
                counts[(r << 16) | (g << 8) | b, default: 0] += 1
                pixels.append(Self.luminance(r, g, b))
            }
        }
        let fill = try XCTUnwrap(counts.max { $0.value < $1.value }?.key)
        let lf = Self.luminance((fill >> 16) & 0xFF, (fill >> 8) & 0xFF, fill & 0xFF)
        return pixels.map { (max($0, lf) + 0.05) / (min($0, lf) + 0.05) }.max() ?? 1
    }

    private static func luminance(_ r: Int, _ g: Int, _ b: Int) -> Double {
        func channel(_ v: Int) -> Double {
            let c = Double(v) / 255
            return c <= 0.039_28 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }
}
