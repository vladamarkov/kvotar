import XCTest
@testable import KvotarCore

/// The text-only grouping rules ([local usage](docs/spec/local-usage.md#worktrees)): a Claude
/// built-in worktree belongs to its repository, and every path is normalised as text. None of
/// these paths exist on disk.
final class ProjectGroupingTests: XCTestCase {

    private let repo = "/Users/v/Documents/programming/kvotar"

    func testAClaudeBuiltInWorktreeAndItsSubfoldersGroupUnderTheRepo() {
        XCTAssertEqual(ProjectGrouping.canonical(repo + "/.claude/worktrees/feature-a"), repo)
        XCTAssertEqual(ProjectGrouping.canonical(repo + "/.claude/worktrees/feature-a/Packages/X"),
                       repo)
        XCTAssertEqual(ProjectGrouping.canonical(repo + "/.claude/worktrees/feature-a/"), repo)
        // The first `.claude/worktrees` wins.
        XCTAssertEqual(ProjectGrouping.canonical(
            repo + "/.claude/worktrees/a/.claude/worktrees/b"), repo)
    }

    func testLookAlikeFoldersStayTheirOwnRows() {
        for path in [repo + "/.claude/worktreesX/a",
                     repo + "/worktrees/a",
                     repo + "/claude/worktrees/a",
                     repo + "/.claude/worktrees",
                     repo + "/.claude",
                     "/Users/v/Documents/worktrees",
                     "/Users/v/Documents/worktrees/.claudeX/worktrees/a",
                     repo + "-worktrees/a"] {
            XCTAssertEqual(ProjectGrouping.canonical(path), path, path)
        }
    }

    func testAWorktreeWhoseRepoIsNotAProjectIsNoProject() {
        XCTAssertNil(ProjectGrouping.canonical("/Users/v/.claude/worktrees/a"))
        XCTAssertNil(ProjectGrouping.canonical("/private/tmp/r/.claude/worktrees/a"))
        XCTAssertNil(ProjectGrouping.canonical("/.claude/worktrees/a"))
    }

    func testGroupingIsTextualOnPathsThatDoNotExist() {
        let missing = "/Users/nobody-\(UUID().uuidString)/proj"
        XCTAssertEqual(ProjectGrouping.canonical(missing), missing)
        XCTAssertEqual(ProjectGrouping.canonical(missing + "//sub/./x/../"), missing + "/sub")
        XCTAssertEqual(ProjectGrouping.canonical(missing + "/a/b/../../"), missing)
        XCTAssertEqual(ProjectGrouping.canonical("/../" + "opt/work"), "/opt/work")
        // `/tmp` and `/private/tmp` are both temp trees, compared as text.
        XCTAssertTrue(ProjectGrouping.isNonProject("/tmp/x"))
        XCTAssertTrue(ProjectGrouping.isNonProject("/private/tmp/x"))
        XCTAssertTrue(ProjectGrouping.isNonProject("/private/tmp/../tmp/x"))
        XCTAssertFalse(ProjectGrouping.isNonProject("/private/tmpx/y"))
        XCTAssertNil(ProjectGrouping.canonical("/Users/v/a/.."))
    }

    func testNormalisedKeepsRelativePathsRelative() {
        XCTAssertEqual(ProjectGrouping.normalized("a/./b//c/"), "a/b/c")
        XCTAssertEqual(ProjectGrouping.normalized("../a"), "../a")
        XCTAssertEqual(ProjectGrouping.normalized("/"), "/")
        XCTAssertEqual(ProjectGrouping.normalized("/.."), "/")
    }
}
