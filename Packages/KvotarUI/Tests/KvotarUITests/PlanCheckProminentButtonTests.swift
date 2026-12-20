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

    /// The window's state as SwiftUI is told it. Not every macOS takes the switched window's word
    /// from a process that is never active, so the test tells SwiftUI too, as the window would.
    private final class Activity: ObservableObject {
        @Published var state: ControlActiveState = .key
    }

    private struct Told<Content: View>: View {
        @ObservedObject var activity: Activity
        let content: Content
        var body: some View { content.environment(\.controlActiveState, activity.state) }
    }

    private struct Shown {
        let hosting: NSView
        /// A patch of Kvotar's card fill beside the box, drawn the same way: the colour the
        /// inactive button's fill is compared with.
        let card: NSView
        let window: SwitchedWindow
        let activity: Activity
        let inset: CGFloat

        func set(key: Bool) {
            activity.state = key ? .key : .inactive
            window.set(key: key)
        }
    }

    /// The button alone in a `What to do` box, in a window that was key and is now inactive, the
    /// way the running app goes when another app comes in front.
    private func shownKeyThenInactive(defaultAction: Bool, dark: Bool) throws -> Shown {
        let inset: CGFloat = 12
        let activity = Activity()
        let button = Button("Compare plans") {}
            .planCheckProminent(defaultAction: defaultAction)
            .controlSize(defaultAction ? .regular : .large)
            .fixedSize()
            .padding(inset)
            .background(Theme.sectionFill)
        let hosting = NSHostingView(rootView: Told(activity: activity, content: button))
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
        let card = NSHostingView(rootView: Theme.card)
        card.frame = NSRect(x: hosting.frame.maxX, y: 0, width: 16, height: 16)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: card.frame.maxX, height: hosting.frame.height))
        content.addSubview(hosting)
        content.addSubview(card)
        let window = SwitchedWindow(contentRect: content.frame.offsetBy(dx: -20_000, dy: -20_000),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = content
        let shown = Shown(hosting: hosting, card: card, window: window, activity: activity, inset: inset)
        shown.set(key: true)
        window.orderFront(nil)
        settle()
        keyAccent = try drawn(shown).accent
        shown.set(key: false)
        settle()
        return shown
    }

    /// The share of the accent in the button while its window was key, before it went inactive.
    private var keyAccent = 0.0

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }

    /// The system styles hand the button to AppKit, which draws the bezel from the real window's
    /// and app's state while SwiftUI picks the label's colour from its own: a white label on the
    /// inactive white bezel. Swapping to `.bordered` at the change (c14-5) put a new AppKit button
    /// in the inactive window, drawn as an empty gap. While inactive, SwiftUI draws it alone in
    /// Kvotar's colours, read here from the pixels: the card fill behind the label, and the
    /// system's prominent look again once the window is key.
    func testInactiveButtonsAreDrawnBySwiftUIAlone() throws {
        for dark in [false, true] {
            for defaultAction in [false, true] {
                let shown = try shownKeyThenInactive(defaultAction: defaultAction, dark: dark)
                defer { shown.window.orderOut(nil); shown.window.contentView = nil }
                XCTAssertGreaterThan(keyAccent, 0.5,
                                     "dark \(dark), defaultAction \(defaultAction): while key, the accent fill behind the label, as before")
                let card = try Self.mostCommon(Self.pixels(shown.card, edge: 2))
                let inactive = try drawn(shown)
                XCTAssertTrue(Self.near(inactive.fill, card),
                              "dark \(dark), defaultAction \(defaultAction): Kvotar's card fill while inactive, \(inactive.fill)")
                XCTAssertEqual(inactive.accent, 0, "dark \(dark), defaultAction \(defaultAction): no accent while inactive")
                shown.set(key: true)
                settle()
                XCTAssertGreaterThan(try drawn(shown).accent, 0.5,
                                     "dark \(dark), defaultAction \(defaultAction): the system's look again once key")
            }
        }
    }

    /// The label against the button's own fill, read from the drawn pixels: at least 4.5:1, light
    /// and dark, for the window's buttons and the sheets' default buttons.
    func testInactiveLabelsAreReadable() throws {
        for dark in [false, true] {
            for defaultAction in [false, true] {
                let shown = try shownKeyThenInactive(defaultAction: defaultAction, dark: dark)
                defer { shown.window.orderOut(nil); shown.window.contentView = nil }
                let ratio = try drawn(shown).contrast
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "dark \(dark), defaultAction \(defaultAction)")
            }
        }
    }

    // MARK: Reading the pixels

    private typealias RGB = (r: Int, g: Int, b: Int)

    private struct Drawn {
        /// The most common colour inside the button.
        let fill: RGB
        /// The label against that fill: the pixel that differs most from it.
        let contrast: Double
        /// The share of the button's pixels in the system's accent colour.
        let accent: Double
    }

    /// The pixels of `view` as drawn, at the screen's scale, `edge` points in from each side.
    private static func pixels(_ view: NSView, edge: CGFloat) throws -> [RGB] {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let inset = Int(edge * scale)
        var pixels: [RGB] = []
        for y in inset..<(rep.pixelsHigh - inset) {
            for x in inset..<(rep.pixelsWide - inset) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                pixels.append((r: Int((c.redComponent * 255).rounded()), g: Int((c.greenComponent * 255).rounded()),
                               b: Int((c.blueComponent * 255).rounded())))
            }
        }
        return pixels
    }

    private static func mostCommon(_ pixels: [RGB]) throws -> RGB {
        var counts: [Int: Int] = [:]
        for p in pixels { counts[(p.r << 16) | (p.g << 8) | p.b, default: 0] += 1 }
        let key = try XCTUnwrap(counts.max { $0.value < $1.value }?.key)
        return (r: (key >> 16) & 0xFF, g: (key >> 8) & 0xFF, b: key & 0xFF)
    }

    /// The button as drawn, inside its padding and a few points in from its edge.
    private func drawn(_ shown: Shown) throws -> Drawn {
        let pixels = try Self.pixels(shown.hosting, edge: shown.inset + 4)
        let accent = try XCTUnwrap(Self.srgb(.controlAccentColor, in: shown.window))
        let fill = try Self.mostCommon(pixels)
        let lf = Self.luminance(fill)
        let contrast = pixels.map { let l = Self.luminance($0); return (max(l, lf) + 0.05) / (min(l, lf) + 0.05) }.max() ?? 1
        let share = Double(pixels.filter { Self.isAccent($0, accent) }.count) / Double(max(pixels.count, 1))
        return Drawn(fill: fill, contrast: contrast, accent: share)
    }

    /// A strong colour of the accent's hue, where an inactive button is white or grey.
    private static func isAccent(_ pixel: RGB, _ accent: RGB) -> Bool {
        func hs(_ c: RGB) -> (h: CGFloat, s: CGFloat) {
            let color = NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255,
                                blue: CGFloat(c.b) / 255, alpha: 1)
            return (color.hueComponent * 360, color.saturationComponent)
        }
        let p = hs(pixel), a = hs(accent)
        let apart = abs(p.h - a.h)
        return p.s >= 0.3 && min(apart, 360 - apart) <= 30
    }

    private static func srgb(_ color: NSColor, in window: NSWindow) -> RGB? {
        var resolved: NSColor?
        window.effectiveAppearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) }
        guard let c = resolved else { return nil }
        return (Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()),
                Int((c.blueComponent * 255).rounded()))
    }

    private static func near(_ a: RGB, _ b: RGB) -> Bool {
        abs(a.r - b.r) <= 3 && abs(a.g - b.g) <= 3 && abs(a.b - b.b) <= 3
    }

    private static func luminance(_ p: RGB) -> Double {
        func channel(_ v: Int) -> Double {
            let c = Double(v) / 255
            return c <= 0.039_28 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(p.r) + 0.7152 * channel(p.g) + 0.0722 * channel(p.b)
    }
}
