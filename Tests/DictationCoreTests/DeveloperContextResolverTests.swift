import XCTest
import os

@testable import DictationCore

final class DeveloperContextResolverTests: XCTestCase {
    private let home = "/Users/tester"

    private func resolver(repositories: Set<String>) -> DeveloperContextResolver {
        DeveloperContextResolver(homeDirectory: home) { repositories.contains($0) }
    }

    // MARK: Protected locations

    func testPrivacyProtectedFoldersAndVolumesAreProtected() {
        for path in ["/Users/tester/Desktop/app", "/Users/tester/Documents", "/Users/tester/Downloads/x/y",
                     "/Users/tester/Library/Mobile Documents/com~apple~CloudDocs/repo", "/Users/tester/Library/Application Support/Code",
                     "/Volumes/External/repo"] {
            XCTAssertTrue(DeveloperContextResolver.isProtectedLocation(path, homeDirectory: home), path)
        }
        for path in ["/Users/tester/Projects/app", "/Users/tester/DesktopApps/app", "/opt/src/repo"] {
            XCTAssertFalse(DeveloperContextResolver.isProtectedLocation(path, homeDirectory: home), path)
        }
    }

    func testRepositoryRootIsNeverSearchedInsideProtectedFolders() {
        let asked = OSAllocatedUnfairLock<[String]>(initialState: [])
        let resolver = DeveloperContextResolver(homeDirectory: home) { path in
            asked.withLock { $0.append(path) }
            return true
        }
        XCTAssertNil(resolver.repositoryRoot(containing: "/Users/tester/Documents/repo/Sources"))
        XCTAssertNil(resolver.repositoryRoot(containing: "/Volumes/Backup/repo"))
        XCTAssertEqual(asked.withLock { $0 }, [])
    }

    func testRepositoryRootWalksUpButStopsAtHome() {
        let resolver = resolver(repositories: ["/Users/tester/Projects/app"])
        XCTAssertEqual(resolver.repositoryRoot(containing: "/Users/tester/Projects/app/Sources/Core"), "/Users/tester/Projects/app")
        XCTAssertNil(resolver.repositoryRoot(containing: "/Users/tester/Projects/other"))
        XCTAssertNil(self.resolver(repositories: [home]).repositoryRoot(containing: "/Users/tester/notes"))
    }

    // MARK: Title hints

    func testTitleHintsFindAbsoluteHomeAndElidedPaths() {
        XCTAssertEqual(DeveloperContextResolver.pathHints(inTitle: "tester@mini:~/Projects/app", homeDirectory: home),
                       [.absolute("/Users/tester/Projects/app")])
        XCTAssertEqual(DeveloperContextResolver.pathHints(inTitle: "vim /opt/src/repo/main.c", homeDirectory: home),
                       [.absolute("/opt/src/repo/main.c")])
        // Ghostty and other terminals elide long tab titles with a horizontal ellipsis or a two-dot leader.
        XCTAssertEqual(DeveloperContextResolver.pathHints(inTitle: "…/local-dictation/Sources", homeDirectory: home),
                       [.elidedSuffix("local-dictation/Sources")])
        XCTAssertEqual(DeveloperContextResolver.pathHints(inTitle: "‥/app", homeDirectory: home), [.elidedSuffix("app")])
        XCTAssertEqual(DeveloperContextResolver.pathHints(inTitle: "TextPane.swift — local-dictation", homeDirectory: home), [])
    }

    // MARK: Resolution

    func testDocumentPathResolvesItsRepository() {
        let resolution = resolver(repositories: ["/Users/tester/Projects/app"]).resolve(
            documentPaths: ["/Users/tester/Projects/app/Sources/main.swift"], titles: [], processDirectories: [])
        XCTAssertEqual(resolution, .resolved(root: "/Users/tester/Projects/app"))
    }

    func testElidedTitlePicksTheMatchingProcessDirectory() {
        let resolution = resolver(repositories: ["/Users/tester/Projects/app", "/Users/tester/Projects/web"]).resolve(
            documentPaths: [], titles: ["…/Projects/app"],
            processDirectories: ["/Users/tester/Projects/web", "/Users/tester/Projects/app"])
        XCTAssertEqual(resolution, .resolved(root: "/Users/tester/Projects/app"))
    }

    func testMultiTabTerminalWithTwoRepositoriesFailsClosed() {
        let resolution = resolver(repositories: ["/Users/tester/Projects/app", "/Users/tester/Projects/web"]).resolve(
            documentPaths: [], titles: ["Warp"], processDirectories: ["/Users/tester/Projects/app/Sources", "/Users/tester/Projects/web"])
        XCTAssertEqual(resolution, .ambiguous)
    }

    func testEditorWithTwoWorktreesFailsClosed() {
        let worktrees: Set<String> = ["/Users/tester/.t3/worktrees/app/one", "/Users/tester/.t3/worktrees/app/two"]
        let resolution = resolver(repositories: worktrees).resolve(
            documentPaths: [], titles: ["T3 Code"], processDirectories: Array(worktrees).sorted())
        XCTAssertEqual(resolution, .ambiguous)
    }

    func testPlainWindowTitleMustNameExactlyOneCandidateDirectory() {
        let roots = [home + "/Projects/agent", home + "/Projects/agent-tools"]
        let resolver = resolver(repositories: Set(roots))
        func resolve(_ title: String) -> DeveloperContextResolver.Resolution {
            resolver.resolve(documentPaths: [], titles: [title], processDirectories: roots.map { $0 + "/Sources" })
        }
        XCTAssertEqual(resolve("Notes.swift — AGENT-tools — Cursor"), .resolved(root: roots[1]))
        XCTAssertEqual(resolve("agent | T3 Code"), .resolved(root: roots[0]))
        XCTAssertEqual(resolve("agent and agent-tools"), .ambiguous)
        XCTAssertEqual(resolve("agent-tools-v2"), .ambiguous)
        XCTAssertEqual(resolve("current worktree"), .ambiguous)
        let sameName = [home + "/Projects/agent", home + "/worktrees/agent"]
        XCTAssertEqual(self.resolver(repositories: Set(sameName)).resolve(documentPaths: [], titles: ["agent"],
                                                                          processDirectories: sameName), .ambiguous)
    }

    func testTwoDirectoriesInOneRepositoryResolve() {
        let resolution = resolver(repositories: ["/Users/tester/Projects/app"]).resolve(
            documentPaths: [], titles: [], processDirectories: ["/Users/tester/Projects/app", "/Users/tester/Projects/app/Tests", "/", home])
        XCTAssertEqual(resolution, .resolved(root: "/Users/tester/Projects/app"))
    }

    func testProtectedRepositoryIsUnresolved() {
        let resolution = resolver(repositories: ["/Users/tester/Documents/app"]).resolve(
            documentPaths: ["/Users/tester/Documents/app/main.swift"], titles: [], processDirectories: ["/Users/tester/Documents/app"])
        XCTAssertEqual(resolution, .unresolved)
    }

    // MARK: Git files

    func testBranchNameComesFromHead() {
        XCTAssertEqual(DeveloperContextResolver.branchName(fromHead: "ref: refs/heads/t3/context-harvesting\n"), "t3/context-harvesting")
        XCTAssertNil(DeveloperContextResolver.branchName(fromHead: "eb0dba3c0ffee\n"))
    }

    func testWorktreeFilePointsToItsGitDirectory() {
        XCTAssertEqual(DeveloperContextResolver.gitDirectory(fromWorktreeFile: "gitdir: /Users/tester/Projects/app/.git/worktrees/one\n",
                                                            repositoryRoot: "/Users/tester/w/one"),
                       "/Users/tester/Projects/app/.git/worktrees/one")
        XCTAssertEqual(DeveloperContextResolver.gitDirectory(fromWorktreeFile: "gitdir: ../app/.git/worktrees/one", repositoryRoot: "/Users/tester/w/one"),
                       "/Users/tester/w/app/.git/worktrees/one")
        XCTAssertNil(DeveloperContextResolver.gitDirectory(fromWorktreeFile: "nonsense", repositoryRoot: "/x"))
    }

    // MARK: Text window

    func testTextWindowSurroundsTheInsertionPoint() {
        XCTAssertEqual(ContextTextWindow.range(characterCount: 5_000, selection: 2_000..<2_010, readsTail: false), 1_200..<2_210)
        XCTAssertEqual(ContextTextWindow.range(characterCount: 300, selection: 100..<100, readsTail: false), 0..<300)
        XCTAssertNil(ContextTextWindow.range(characterCount: 0, selection: nil, readsTail: false))
    }

    func testGhosttyAndUnreadableSelectionsReadTheTail() {
        XCTAssertTrue(ContextTextWindow.readsTail(bundleIdentifier: "com.mitchellh.ghostty"))
        XCTAssertFalse(ContextTextWindow.readsTail(bundleIdentifier: "com.apple.Terminal"))
        XCTAssertEqual(ContextTextWindow.range(characterCount: 90_000, selection: 0..<90_000, readsTail: true), 89_000..<90_000)
        // A stale selection past the end of the text is not trusted.
        XCTAssertEqual(ContextTextWindow.range(characterCount: 2_000, selection: 5_000..<5_000, readsTail: false), 1_000..<2_000)
    }
}
