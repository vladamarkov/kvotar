import XCTest
import SwiftUI
import KvotarCore
@testable import KvotarUI

/// The popover's footer as it is drawn (docs/spec/popover.md, "Links to History"): `History ›`,
/// the word on the left and one chevron on the right, nothing else. Read from the picture: the
/// columns that hold ink form exactly two runs, the first as wide as the word alone and the second
/// as wide as one chevron alone, so a missing or doubled word or chevron fails.
@MainActor
final class PopoverFooterRenderTests: XCTestCase {

    private static let width: CGFloat = 340

    /// The runs of columns with ink, as pixel ranges; gaps up to `merge` pixels join a run (the
    /// spaces between letters).
    private func inkRuns(_ view: some View, width: CGFloat, height: CGFloat, dark: Bool) throws -> [ClosedRange<Int>] {
        let hosting = NSHostingView(rootView: AnyView(view.frame(width: width, height: height)))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.layoutIfNeeded()
        defer { window.contentView = nil }
        let rep = try PlanCheckSnapshots.settled(hosting)
        let scale = CGFloat(rep.pixelsWide) / width
        func rgb(_ x: Int, _ y: Int) -> (Double, Double, Double) {
            let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) ?? .clear
            return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
        }
        // The ground is the picture's most common colour.
        var counts: [Int: Int] = [:]
        for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
            for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                let c = rgb(x, y)
                counts[Int(c.0 * 63) << 12 | Int(c.1 * 63) << 6 | Int(c.2 * 63), default: 0] += 1
            }
        }
        let key = counts.max { $0.value < $1.value }?.key ?? 0
        let ground = (Double(key >> 12 & 63) / 63, Double(key >> 6 & 63) / 63, Double(key & 63) / 63)
        func distance(_ x: Int, _ y: Int) -> Double {
            let c = rgb(x, y)
            return abs(c.0 - ground.0) + abs(c.1 - ground.1) + abs(c.2 - ground.2)
        }
        var strongest = 0.0
        var column = [Double](repeating: 0, count: rep.pixelsWide)
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh { column[x] = max(column[x], distance(x, y)) }
            strongest = max(strongest, column[x])
        }
        XCTAssertGreaterThan(strongest, 0.2, "something is drawn")
        let threshold = strongest * 0.3
        let merge = Int(3 * scale)
        var runs: [ClosedRange<Int>] = []
        for x in 0..<rep.pixelsWide where column[x] > threshold {
            if let last = runs.last, x - last.upperBound <= merge {
                runs[runs.count - 1] = last.lowerBound...x
            } else {
                runs.append(x...x)
            }
        }
        return runs
    }

    private func width(of run: ClosedRange<Int>) -> Int { run.upperBound - run.lowerBound }

    func testTheFooterIsTheWordAndOneChevron() throws {
        XCTAssertEqual(DisplayFormatter.historyLinkLabel, "History", "the footer's word")
        for dark in [false, true] {
            let drawn = PopoverFooterView().environmentObject(AppViewModel())
            let height = NSHostingView(rootView: drawn.frame(width: Self.width)).fittingSize.height
            XCTAssertGreaterThan(height, 10)
            let footer = try inkRuns(drawn, width: Self.width, height: height, dark: dark)
            let word = try inkRuns(Text(DisplayFormatter.historyLinkLabel).font(.caption2)
                                    .foregroundStyle(.black).frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(Color.white),
                                   width: 120, height: 40, dark: dark)
            let chevron = try inkRuns(Image(systemName: "chevron.right").font(.caption2)
                                       .foregroundStyle(.black).frame(maxWidth: .infinity, maxHeight: .infinity)
                                       .background(Color.white),
                                      width: 40, height: 40, dark: dark)
            XCTAssertEqual(word.count, 1, "the word alone is one run")
            XCTAssertEqual(chevron.count, 1, "one chevron alone is one run")
            XCTAssertEqual(footer.count, 2, "the word, then one chevron: \(footer)")
            guard footer.count == 2, let w = word.first, let c = chevron.first else { continue }
            XCTAssertEqual(width(of: footer[0]), width(of: w), accuracy: 3, "the word once")
            XCTAssertEqual(width(of: footer[1]), width(of: c), accuracy: 3, "one chevron")
            XCTAssertLessThan(footer[0].upperBound, footer[1].lowerBound)
        }
    }
}
