import Foundation
import Testing
@testable import HypergravityKit

@Suite
struct GitWorktreeTests {
    @Test func recentWorkspaceDirectoriesDeduplicatesAndPreservesOrder() {
        let sessions = [
            ACPSessionSummary(sessionId: "1", cwd: "/Users/me/wanderland", title: "A", updatedAt: nil),
            ACPSessionSummary(sessionId: "2", cwd: "/Users/me/gravity", title: "B", updatedAt: nil),
            ACPSessionSummary(sessionId: "3", cwd: "/Users/me/wanderland", title: "C", updatedAt: nil),
            ACPSessionSummary(sessionId: "4", cwd: "", title: "D", updatedAt: nil)
        ]

        #expect(
            recentWorkspaceDirectories(from: sessions, selectedPath: "/Users/me/gravity")
                == ["/Users/me/wanderland", "/Users/me/gravity"]
        )
        #expect(
            recentWorkspaceDirectories(from: sessions, selectedPath: "/Users/me/new-repo")
                == ["/Users/me/new-repo", "/Users/me/wanderland", "/Users/me/gravity"]
        )
    }

    @Test func recentWorkspaceDirectoriesNormalizesWorktreesToMainRepository() {
        let sessions = [
            ACPSessionSummary(sessionId: "1", cwd: "/Users/me/.hypergravity/worktrees/wanderland/amber-brook-0001", title: "A", updatedAt: nil),
            ACPSessionSummary(sessionId: "2", cwd: "/Users/me/wanderland", title: "B", updatedAt: nil)
        ]
        let roots = [
            "/Users/me/.hypergravity/worktrees/wanderland/amber-brook-0001": "/Users/me/wanderland"
        ]

        #expect(
            recentWorkspaceDirectories(
                from: sessions,
                selectedPath: "/Users/me/wanderland",
                resolvedRoots: roots
            ) == ["/Users/me/wanderland"]
        )
    }

    @Test func favoriteWorkspaceHelpersNormalizeDeduplicateSortAndToggle() {
        #expect(normalizeWorkspacePath(" /Users/me/repo/// ") == "/Users/me/repo")
        #expect(normalizeWorkspacePath("/") == "/")
        #expect(normalizeWorkspacePath("   ") == "")

        let initial = normalizedFavoriteWorkspaces([
            "/Users/me/star-players/",
            " ",
            "/Users/me/banananana",
            "/Users/me/hypergravity",
            "/Users/me/star-players"
        ])
        #expect(initial == [
            "/Users/me/banananana",
            "/Users/me/hypergravity",
            "/Users/me/star-players"
        ])

        // フォルダ名優先でアルファベット順（大文字小文字を区別しない自然順）、同名フォルダはフルパス順で並ぶ
        let sorted = normalizedFavoriteWorkspaces([
            "/Users/me/z-parent/Alpha",
            "/Users/me/b/app",
            "/Users/me/a/app",
            "/Users/me/a-parent/beta",
            "/Users/me/repo10",
            "/Users/me/repo2"
        ])
        #expect(sorted == [
            "/Users/me/z-parent/Alpha",
            "/Users/me/a/app",
            "/Users/me/b/app",
            "/Users/me/a-parent/beta",
            "/Users/me/repo2",
            "/Users/me/repo10"
        ])

        #expect(addFavoriteWorkspace("/Users/me/house-books/", to: initial) == [
            "/Users/me/banananana",
            "/Users/me/house-books",
            "/Users/me/hypergravity",
            "/Users/me/star-players"
        ])
        #expect(addFavoriteWorkspace("/Users/me/hypergravity/", to: initial) == initial)
        #expect(addFavoriteWorkspace("   ", to: initial) == initial)

        #expect(removeFavoriteWorkspace("/Users/me/hypergravity/", from: initial) == [
            "/Users/me/banananana",
            "/Users/me/star-players"
        ])
        #expect(removeFavoriteWorkspace("/Users/me/missing", from: initial) == initial)

        #expect(toggleFavoriteWorkspace("/Users/me/apple", in: initial) == [
            "/Users/me/apple",
            "/Users/me/banananana",
            "/Users/me/hypergravity",
            "/Users/me/star-players"
        ])
        #expect(toggleFavoriteWorkspace("/Users/me/banananana/", in: initial) == [
            "/Users/me/hypergravity",
            "/Users/me/star-players"
        ])
    }

    @Test func recentWorkspaceDirectoriesExcludesFavorites() {
        let sessions = [
            ACPSessionSummary(sessionId: "1", cwd: "/Users/me/fav-repo/", title: "A", updatedAt: nil),
            ACPSessionSummary(sessionId: "2", cwd: "/Users/me/other", title: "B", updatedAt: nil)
        ]

        #expect(
            recentWorkspaceDirectories(
                from: sessions,
                selectedPath: "/Users/me/fav-repo",
                excluding: ["/Users/me/fav-repo"]
            ) == ["/Users/me/other"]
        )
    }

    @Test @MainActor func favoriteWorkspacesPersistInUserDefaultsAndExcludeFromRecent() throws {
        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("hg-fav-\(UUID().uuidString)")
        let alphaURL = tempRoot.appendingPathComponent("alpha")
        let betaURL = tempRoot.appendingPathComponent("beta")
        try FileManager.default.createDirectory(at: alphaURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: betaURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let alpha = alphaURL.path
        let beta = betaURL.path

        let first = HypergravityStore(userDefaults: defaults)
        #expect(first.favoriteWorkspaces.isEmpty)

        first.selectWorkspaceDirectory(alpha)
        first.addFavoriteWorkspace(beta)
        first.addFavoriteWorkspace("\(alpha)/")
        #expect(first.favoriteWorkspaces == [alpha, beta])
        #expect(!first.recentWorkspaces.contains(alpha))

        defaults.set([beta, alpha], forKey: "Hypergravity.favoriteWorkspaces")
        let second = HypergravityStore(userDefaults: defaults)
        #expect(second.favoriteWorkspaces == [alpha, beta])

        second.toggleFavoriteWorkspace(alpha)
        #expect(second.favoriteWorkspaces == [beta])
        #expect(second.recentWorkspaces.contains(alpha))

        let third = HypergravityStore(userDefaults: defaults)
        #expect(third.favoriteWorkspaces == [beta])
    }

    @Test func worktreePureHelpersFormatNamesPathsAndManagedCheck() {
        let name = makeWorktreeName(seed: 0x0012_3456)
        #expect(name == "gold-grove-1234")
        #expect(makeWorktreeBranchName(worktreeName: name) == "hypergravity/gold-grove-1234")
        #expect(sanitizeWorktreeSlug("My Cool Repo!") == "My-Cool-Repo")
        #expect(sanitizeWorktreeSlug("   ") == "repo")

        let path = makeWorktreeDirectoryPath(
            baseDirectory: "/Users/me/.hypergravity/worktrees",
            repositoryRoot: "/Users/me/Hyper Gravity",
            worktreeName: name
        )
        #expect(path == "/Users/me/.hypergravity/worktrees/Hyper-Gravity/gold-grove-1234")
        #expect(isManagedWorktreePath(path, baseDirectory: "/Users/me/.hypergravity/worktrees") == true)
        #expect(isManagedWorktreePath("/Users/me/.hypergravity/worktrees-other/foo", baseDirectory: "/Users/me/.hypergravity/worktrees") == false)
        #expect(isManagedWorktreePath("/Users/me/Hyper Gravity", baseDirectory: "/Users/me/.hypergravity/worktrees") == false)
        #expect(managedWorktreeRepositorySlug(for: path, baseDirectory: "/Users/me/.hypergravity/worktrees") == "Hyper-Gravity")
        #expect(managedWorktreeRepositorySlug(for: "/Users/me/.hypergravity/worktrees/Hyper-Gravity/gold-grove-1234/sub", baseDirectory: "/Users/me/.hypergravity/worktrees") == "Hyper-Gravity")
        #expect(managedWorktreeRepositorySlug(for: "/Users/me/.hypergravity/worktrees/Hyper-Gravity", baseDirectory: "/Users/me/.hypergravity/worktrees") == nil)
        #expect(managedWorktreeRepositorySlug(for: "/Users/me/Hyper Gravity", baseDirectory: "/Users/me/.hypergravity/worktrees") == nil)
    }

    @Test func workspaceDisplayNamePrefersResolvedRepositoryRootAndFallsBackToManagedSlugOrFolder() {
        let baseDir = "/Users/me/.hypergravity/worktrees"
        let managedWorktree = "/Users/me/.hypergravity/worktrees/Hyper-Gravity/gold-grove-1234"
        let externalWorktree = "/Users/me/worktrees/feature-branch"

        // Resolved root takes precedence (preserves original folder name with spaces)
        #expect(
            workspaceDisplayName(
                for: managedWorktree,
                resolvedRoots: [managedWorktree: "/Users/me/Hyper Gravity"],
                worktreesBaseDirectory: baseDir
            ) == "Hyper Gravity"
        )

        // External linked worktree resolves to main repository folder name
        #expect(
            workspaceDisplayName(
                for: externalWorktree,
                resolvedRoots: [externalWorktree: "/Users/me/dev/wanderland"],
                worktreesBaseDirectory: baseDir
            ) == "wanderland"
        )

        // Managed worktree before resolution (or after worktree removal where resolvedRoot == cwd) uses repo slug
        #expect(
            workspaceDisplayName(
                for: managedWorktree,
                resolvedRoots: [:],
                worktreesBaseDirectory: baseDir
            ) == "Hyper-Gravity"
        )
        #expect(
            workspaceDisplayName(
                for: managedWorktree,
                resolvedRoots: [managedWorktree: managedWorktree],
                worktreesBaseDirectory: baseDir
            ) == "Hyper-Gravity"
        )

        // Regular project directory uses its folder name
        #expect(
            workspaceDisplayName(
                for: "/Users/me/dev/wanderland/",
                resolvedRoots: ["/Users/me/dev/wanderland": "/Users/me/dev/wanderland"],
                worktreesBaseDirectory: baseDir
            ) == "wanderland"
        )
        #expect(
            workspaceDisplayName(for: "   ", resolvedRoots: [:], worktreesBaseDirectory: baseDir) == ""
        )
    }

    @Test func parseGitWorkspaceInspectionDistinguishesMainCheckoutAndLinkedWorktree() {
        let mainCheckout = parseGitWorkspaceInspection(
            toplevel: "/Users/me/repo",
            gitDir: "/Users/me/repo/.git",
            gitCommonDir: "/Users/me/repo/.git",
            branch: "main\n"
        )
        #expect(mainCheckout.isGitRepository == true)
        #expect(mainCheckout.isLinkedWorktree == false)
        #expect(mainCheckout.mainRepositoryRoot == "/Users/me/repo")
        #expect(mainCheckout.currentBranch == "main")

        let linked = parseGitWorkspaceInspection(
            toplevel: "/Users/me/.hypergravity/worktrees/repo/swift-falcon-abcd",
            gitDir: "/Users/me/repo/.git/worktrees/swift-falcon-abcd",
            gitCommonDir: "/Users/me/repo/.git",
            branch: "hypergravity/swift-falcon-abcd"
        )
        #expect(linked.isGitRepository == true)
        #expect(linked.isLinkedWorktree == true)
        #expect(linked.mainRepositoryRoot == "/Users/me/repo")
        #expect(linked.currentBranch == "hypergravity/swift-falcon-abcd")

        let detached = parseGitWorkspaceInspection(
            toplevel: "/Users/me/repo",
            gitDir: "/Users/me/repo/.git",
            gitCommonDir: "/Users/me/repo/.git",
            branch: "HEAD"
        )
        #expect(detached.currentBranch == nil)
    }

    @Test func gitWorktreeEndToEndCreateInspectAndSafeCleanup() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-worktree-test-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tempRoot.appendingPathComponent("sample-repo", isDirectory: true)
        let nonGitDir = tempRoot.appendingPathComponent("plain-dir", isDirectory: true)
        let worktreesBase = tempRoot.appendingPathComponent("worktrees", isDirectory: true)

        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nonGitDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        func runGit(_ args: [String], in dir: URL) throws {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            proc.arguments = args
            proc.currentDirectoryURL = dir
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try proc.run()
            proc.waitUntilExit()
            #expect(proc.terminationStatus == 0)
        }

        // Non-git directory inspection and error
        let nonGitInfo = await inspectGitWorkspace(at: nonGitDir.path)
        #expect(nonGitInfo == .notGit)
        await #expect(throws: GitWorktreeError.notAGitRepository(nonGitDir.path)) {
            _ = try await createGitWorktree(for: nonGitDir.path, baseDirectory: worktreesBase.path)
        }

        // Initialize repo with one commit
        try runGit(["init"], in: repoDir)
        try runGit(["config", "user.email", "test@example.com"], in: repoDir)
        try runGit(["config", "user.name", "Test User"], in: repoDir)
        try Data("hello\n".utf8).write(to: repoDir.appendingPathComponent("README.md"))
        try runGit(["add", "README.md"], in: repoDir)
        try runGit(["commit", "-m", "Initial commit"], in: repoDir)

        let mainInfo = await inspectGitWorkspace(at: repoDir.path)
        #expect(mainInfo.isGitRepository == true)
        #expect(mainInfo.isLinkedWorktree == false)

        // Create worktree
        let worktree = try await createGitWorktree(for: repoDir.path, baseDirectory: worktreesBase.path)
        #expect(FileManager.default.fileExists(atPath: worktree.worktreePath))
        #expect(worktree.branchName.hasPrefix("hypergravity/"))

        let wtInfo = await inspectGitWorkspace(at: worktree.worktreePath)
        #expect(wtInfo.isGitRepository == true)
        #expect(wtInfo.isLinkedWorktree == true)
        #expect(wtInfo.currentBranch == worktree.branchName)
        #expect(wtInfo.mainRepositoryRoot == worktree.repositoryRoot)

        // Dirty worktree must NOT be removed
        let dirtyFile = URL(fileURLWithPath: worktree.worktreePath).appendingPathComponent("dirty.txt")
        try Data("unsaved".utf8).write(to: dirtyFile)
        await removeGitWorktreeIfClean(at: worktree.worktreePath, baseDirectory: worktreesBase.path)
        #expect(FileManager.default.fileExists(atPath: worktree.worktreePath))

        // Clean worktree IS removed
        try FileManager.default.removeItem(at: dirtyFile)
        await removeGitWorktreeIfClean(at: worktree.worktreePath, baseDirectory: worktreesBase.path)
        #expect(!FileManager.default.fileExists(atPath: worktree.worktreePath))
    }

    @Test func resolveWorktreeBaseRefPrefersRemoteDefaultBranchThenFallbacks() {
        #expect(
            resolveWorktreeBaseRef(
                remoteHeadRef: "refs/remotes/origin/develop\n",
                existingRefs: ["refs/remotes/origin/develop", "refs/remotes/origin/main", "refs/heads/main"]
            ) == "refs/remotes/origin/develop"
        )
        #expect(
            resolveWorktreeBaseRef(
                remoteHeadRef: nil,
                existingRefs: ["refs/remotes/origin/main", "refs/heads/main"]
            ) == "refs/remotes/origin/main"
        )
        #expect(
            resolveWorktreeBaseRef(
                remoteHeadRef: "refs/remotes/origin/deleted",
                existingRefs: ["refs/remotes/origin/master", "refs/heads/main"]
            ) == "refs/remotes/origin/master"
        )
        #expect(
            resolveWorktreeBaseRef(
                remoteHeadRef: nil,
                existingRefs: ["refs/heads/main", "refs/heads/master"]
            ) == "refs/heads/main"
        )
        #expect(
            resolveWorktreeBaseRef(
                remoteHeadRef: nil,
                existingRefs: ["refs/heads/master"]
            ) == "refs/heads/master"
        )
        #expect(
            resolveWorktreeBaseRef(
                remoteHeadRef: nil,
                existingRefs: []
            ) == "HEAD"
        )
    }

    @Test func createGitWorktreeFetchesOriginAndBranchesFromLatestRemoteMain() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-worktree-remote-\(UUID().uuidString)", isDirectory: true)
        let originBareDir = tempRoot.appendingPathComponent("origin.git", isDirectory: true)
        let upstreamCloneDir = tempRoot.appendingPathComponent("upstream", isDirectory: true)
        let localCloneDir = tempRoot.appendingPathComponent("local", isDirectory: true)
        let worktreesBase = tempRoot.appendingPathComponent("worktrees", isDirectory: true)

        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        @discardableResult
        func runGit(_ args: [String], in dir: URL) throws -> String {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            proc.arguments = args
            proc.currentDirectoryURL = dir
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = Pipe()
            try proc.run()
            proc.waitUntilExit()
            #expect(proc.terminationStatus == 0)
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Create bare origin with default branch `main`
        try runGit(["init", "--bare", "--initial-branch=main", originBareDir.path], in: tempRoot)

        // Push initial commit to origin/main
        try runGit(["clone", originBareDir.path, upstreamCloneDir.path], in: tempRoot)
        try runGit(["config", "user.email", "test@example.com"], in: upstreamCloneDir)
        try runGit(["config", "user.name", "Test User"], in: upstreamCloneDir)
        try Data("v1\n".utf8).write(to: upstreamCloneDir.appendingPathComponent("file.txt"))
        try runGit(["add", "file.txt"], in: upstreamCloneDir)
        try runGit(["commit", "-m", "v1"], in: upstreamCloneDir)
        try runGit(["push", "-u", "origin", "main"], in: upstreamCloneDir)

        // Clone locally and switch to a diverged feature branch
        try runGit(["clone", originBareDir.path, localCloneDir.path], in: tempRoot)
        try runGit(["config", "user.email", "test@example.com"], in: localCloneDir)
        try runGit(["config", "user.name", "Test User"], in: localCloneDir)
        try runGit(["checkout", "-b", "feature/local-only"], in: localCloneDir)
        try Data("local feature\n".utf8).write(to: localCloneDir.appendingPathComponent("feature.txt"))
        try runGit(["add", "feature.txt"], in: localCloneDir)
        try runGit(["commit", "-m", "local feature"], in: localCloneDir)

        // Advance origin/main from upstream without fetching in localCloneDir
        try Data("v2 from remote\n".utf8).write(to: upstreamCloneDir.appendingPathComponent("file.txt"))
        try runGit(["add", "file.txt"], in: upstreamCloneDir)
        try runGit(["commit", "-m", "v2 remote"], in: upstreamCloneDir)
        try runGit(["push", "origin", "main"], in: upstreamCloneDir)
        let latestRemoteCommit = try runGit(["rev-parse", "HEAD"], in: upstreamCloneDir)

        // Creating a worktree from localCloneDir should fetch origin and branch from latest origin/main
        let worktree = try await createGitWorktree(for: localCloneDir.path, baseDirectory: worktreesBase.path)
        let worktreeURL = URL(fileURLWithPath: worktree.worktreePath)
        let worktreeCommit = try runGit(["rev-parse", "HEAD"], in: worktreeURL)
        #expect(worktreeCommit == latestRemoteCommit)

        let content = try String(contentsOf: worktreeURL.appendingPathComponent("file.txt"), encoding: .utf8)
        #expect(content == "v2 from remote\n")
        #expect(!FileManager.default.fileExists(atPath: worktreeURL.appendingPathComponent("feature.txt").path))

        // New worktree branch must not track origin/main (--no-track)
        let upstreamCheck = Process()
        upstreamCheck.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        upstreamCheck.arguments = ["rev-parse", "--abbrev-ref", "@{upstream}"]
        upstreamCheck.currentDirectoryURL = worktreeURL
        upstreamCheck.standardOutput = Pipe()
        upstreamCheck.standardError = Pipe()
        try upstreamCheck.run()
        upstreamCheck.waitUntilExit()
        #expect(upstreamCheck.terminationStatus != 0)

        await removeGitWorktreeIfClean(at: worktree.worktreePath, baseDirectory: worktreesBase.path)

        // Unreachable origin should fail with gitCommandFailed on fetch
        try runGit(["remote", "set-url", "origin", "/nonexistent/origin.git"], in: localCloneDir)
        do {
            _ = try await createGitWorktree(for: localCloneDir.path, baseDirectory: worktreesBase.path)
            Issue.record("Expected createGitWorktree to throw when git fetch origin fails")
        } catch let error as GitWorktreeError {
            guard case .gitCommandFailed(let args, _, _) = error else {
                Issue.record("Unexpected GitWorktreeError: \(error)")
                return
            }
            #expect(args == ["fetch", "origin"])
        }
    }

    @Test func parseGitWorktreeBaseBranchesSeparatesLocalRemoteAndResolvesDefault() {
        let output = """
        refs/heads/feat/local-wip\tfeat/local-wip\t
        refs/remotes/origin/HEAD\torigin\trefs/remotes/origin/develop
        refs/remotes/origin/develop\torigin/develop\t
        refs/remotes/origin/main\torigin/main\t
        refs/heads/main\tmain\t
        refs/remotes/upstream/HEAD\tupstream\trefs/remotes/upstream/main
        refs/remotes/upstream/main\tupstream/main\t
        """

        let parsed = parseGitWorktreeBaseBranches(output)
        #expect(parsed.defaultBranch == GitBranchOption(
            refName: "refs/remotes/origin/develop",
            displayName: "origin/develop",
            kind: .remote
        ))
        #expect(parsed.localBranches == [
            GitBranchOption(refName: "refs/heads/feat/local-wip", displayName: "feat/local-wip", kind: .local),
            GitBranchOption(refName: "refs/heads/main", displayName: "main", kind: .local)
        ])
        #expect(parsed.remoteBranches == [
            GitBranchOption(refName: "refs/remotes/origin/develop", displayName: "origin/develop", kind: .remote),
            GitBranchOption(refName: "refs/remotes/origin/main", displayName: "origin/main", kind: .remote),
            GitBranchOption(refName: "refs/remotes/upstream/main", displayName: "upstream/main", kind: .remote)
        ])
        #expect(parsed.contains(refName: "refs/heads/feat/local-wip"))
        #expect(!parsed.contains(refName: "refs/remotes/origin/HEAD"))

        #expect(remoteNameForRef("refs/remotes/origin/feat/foo") == "origin")
        #expect(remoteNameForRef("refs/remotes/upstream/main") == "upstream")
        #expect(remoteNameForRef("refs/heads/main") == nil)
        #expect(displayNameForGitRef("refs/heads/feat/a") == "feat/a")
        #expect(displayNameForGitRef("refs/remotes/origin/feat/a") == "origin/feat/a")
    }

    @Test func resolveSelectedWorktreeBaseRefReturnsSavedOnlyWhenAvailable() {
        let branches = GitWorktreeBaseBranches(
            defaultBranch: GitBranchOption(refName: "refs/remotes/origin/main", displayName: "origin/main", kind: .remote),
            localBranches: [
                GitBranchOption(refName: "refs/heads/main", displayName: "main", kind: .local),
                GitBranchOption(refName: "refs/heads/develop", displayName: "develop", kind: .local)
            ],
            remoteBranches: [
                GitBranchOption(refName: "refs/remotes/origin/main", displayName: "origin/main", kind: .remote),
                GitBranchOption(refName: "refs/remotes/origin/release", displayName: "origin/release", kind: .remote)
            ]
        )

        #expect(
            resolveSelectedWorktreeBaseRef(
                saved: "refs/remotes/origin/release",
                availableBranches: branches
            ) == "refs/remotes/origin/release"
        )
        #expect(
            resolveSelectedWorktreeBaseRef(
                saved: "refs/heads/deleted",
                availableBranches: branches
            ) == nil
        )
        #expect(
            resolveSelectedWorktreeBaseRef(
                saved: nil,
                availableBranches: branches
            ) == nil
        )
        #expect(
            resolveSelectedWorktreeBaseRef(
                saved: "refs/heads/develop",
                availableBranches: .empty
            ) == nil
        )
    }

    @Test @MainActor func worktreeBaseBranchPersistsAndRestoresPerProject() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-base-branch-persist-\(UUID().uuidString)", isDirectory: true)
        let repoA = tempRoot.appendingPathComponent("repoA", isDirectory: true)
        let repoB = tempRoot.appendingPathComponent("repoB", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        func runGit(_ args: [String], in dir: URL) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = args
            p.currentDirectoryURL = dir
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            try p.run()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
        }

        func initRepo(_ dir: URL, extraBranch: String) throws {
            try runGit(["init", "-b", "main"], in: dir)
            try runGit(["config", "user.email", "test@example.com"], in: dir)
            try runGit(["config", "user.name", "Test User"], in: dir)
            try "hello\n".write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            try runGit(["add", "README.md"], in: dir)
            try runGit(["commit", "-m", "initial"], in: dir)
            try runGit(["branch", extraBranch], in: dir)
        }

        try initRepo(repoA, extraBranch: "develop")
        try initRepo(repoB, extraBranch: "staging")

        let suiteName = "HypergravityTests.baseBranch.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        func waitUntilBranchesLoaded(_ store: HypergravityStore, expectedBranch: String) async {
            for _ in 0..<100 {
                if store.selectedWorkspaceBranches.contains(refName: expectedBranch) {
                    return
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        let store = HypergravityStore(userDefaults: defaults)
        store.selectWorkspaceDirectory(repoA.path)
        await waitUntilBranchesLoaded(store, expectedBranch: "refs/heads/develop")
        #expect(store.selectedWorktreeBaseRef == nil)

        store.selectedWorktreeBaseRef = "refs/heads/develop"

        // Switch to repoB: no saved value yet -> nil
        store.selectWorkspaceDirectory(repoB.path)
        await waitUntilBranchesLoaded(store, expectedBranch: "refs/heads/staging")
        #expect(store.selectedWorktreeBaseRef == nil)

        store.selectedWorktreeBaseRef = "refs/heads/staging"

        // Switch back to repoA: restores "refs/heads/develop"
        store.selectWorkspaceDirectory(repoA.path)
        await waitUntilBranchesLoaded(store, expectedBranch: "refs/heads/develop")
        #expect(store.selectedWorktreeBaseRef == "refs/heads/develop")

        // New store instance with same UserDefaults (simulating app relaunch): restores repoA's saved branch
        let relaunchedStore = HypergravityStore(userDefaults: defaults)
        await waitUntilBranchesLoaded(relaunchedStore, expectedBranch: "refs/heads/develop")
        #expect(relaunchedStore.selectedWorktreeBaseRef == "refs/heads/develop")

        // Delete saved branch in repoA and refresh: falls back to nil
        try runGit(["branch", "-D", "develop"], in: repoA)
        relaunchedStore.startNewSessionDraft()
        for _ in 0..<100 {
            if !relaunchedStore.selectedWorkspaceBranches.contains(refName: "refs/heads/develop") {
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(relaunchedStore.selectedWorktreeBaseRef == nil)
    }

    @MainActor
    @Test func switchingGitWorkspacesKeepsCanCreateWorktreeTrueWhileInspecting() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-worktree-switch-\(UUID().uuidString)", isDirectory: true)
        let repoA = tempRoot.appendingPathComponent("repoA", isDirectory: true)
        let repoB = tempRoot.appendingPathComponent("repoB", isDirectory: true)
        let nonGitDir = tempRoot.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nonGitDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try runTestGit(["init"], in: repoA)
        try runTestGit(["init"], in: repoB)

        let suiteName = "HypergravityTests.switchWorktree.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        func waitUntil(_ condition: () -> Bool) async {
            for _ in 0..<100 {
                if condition() { return }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        let store = HypergravityStore(userDefaults: defaults)
        store.selectWorkspaceDirectory(repoA.path)
        await waitUntil { store.selectedWorkspaceGitInfo.isGitRepository }
        #expect(store.canCreateWorktreeForSelectedWorkspace == true)

        // Switching to another Git workspace should not drop canCreateWorktreeForSelectedWorkspace to false synchronously.
        store.selectWorkspaceDirectory(repoB.path)
        #expect(store.canCreateWorktreeForSelectedWorkspace == true)
        await waitUntil { store.selectedWorkspaceGitInfo.isGitRepository }
        #expect(store.canCreateWorktreeForSelectedWorkspace == true)

        // Switching to a non-Git workspace eventually updates canCreateWorktreeForSelectedWorkspace to false.
        store.selectWorkspaceDirectory(nonGitDir.path)
        await waitUntil { !store.canCreateWorktreeForSelectedWorkspace }
        #expect(store.canCreateWorktreeForSelectedWorkspace == false)
    }

    @Test func createGitWorktreeSupportsExplicitRemoteAndLocalBaseBranches() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-worktree-base-\(UUID().uuidString)", isDirectory: true)
        let bareOriginDir = tempRoot.appendingPathComponent("origin.git", isDirectory: true)
        let seedDir = tempRoot.appendingPathComponent("seed", isDirectory: true)
        let localCloneDir = tempRoot.appendingPathComponent("local", isDirectory: true)
        let worktreesBase = tempRoot.appendingPathComponent("worktrees", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        @discardableResult
        func runGit(_ args: [String], in dir: URL) throws -> String {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = args
            p.currentDirectoryURL = dir
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            try p.run()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
            let data = out.fileHandleForReading.readDataToEndOfFile()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        try FileManager.default.createDirectory(at: bareOriginDir, withIntermediateDirectories: true)
        try runGit(["init", "--bare", "-b", "main"], in: bareOriginDir)

        try FileManager.default.createDirectory(at: seedDir, withIntermediateDirectories: true)
        try runGit(["init", "-b", "main"], in: seedDir)
        try runGit(["config", "user.email", "test@example.com"], in: seedDir)
        try runGit(["config", "user.name", "Test User"], in: seedDir)
        try "main v1\n".write(to: seedDir.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "file.txt"], in: seedDir)
        try runGit(["commit", "-m", "main initial"], in: seedDir)
        try runGit(["remote", "add", "origin", bareOriginDir.path], in: seedDir)
        try runGit(["push", "-u", "origin", "main"], in: seedDir)

        // Create remote release branch
        try runGit(["checkout", "-b", "release"], in: seedDir)
        try "release v1\n".write(to: seedDir.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "file.txt"], in: seedDir)
        try runGit(["commit", "-m", "release v1"], in: seedDir)
        try runGit(["push", "-u", "origin", "release"], in: seedDir)

        // Clone locally and add a local-only branch
        try runGit(["clone", bareOriginDir.path, localCloneDir.path], in: tempRoot)
        try runGit(["config", "user.email", "test@example.com"], in: localCloneDir)
        try runGit(["config", "user.name", "Test User"], in: localCloneDir)
        try runGit(["checkout", "-b", "local-wip"], in: localCloneDir)
        try "local wip\n".write(to: localCloneDir.appendingPathComponent("wip.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "wip.txt"], in: localCloneDir)
        try runGit(["commit", "-m", "local wip"], in: localCloneDir)
        let localWipCommit = try runGit(["rev-parse", "HEAD"], in: localCloneDir)

        // List branches and verify both remote release and local-wip appear
        let listed = await listGitWorktreeBaseBranches(in: localCloneDir.path)
        #expect(listed.defaultBranch?.refName == "refs/remotes/origin/main")
        #expect(listed.remoteBranches.contains(where: { $0.refName == "refs/remotes/origin/release" }))
        #expect(listed.localBranches.contains(where: { $0.refName == "refs/heads/local-wip" }))

        // Advance origin/release after listing to verify explicit remote baseRef fetches latest
        try "release v2\n".write(to: seedDir.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "file.txt"], in: seedDir)
        try runGit(["commit", "-m", "release v2"], in: seedDir)
        try runGit(["push", "origin", "release"], in: seedDir)
        let latestReleaseCommit = try runGit(["rev-parse", "HEAD"], in: seedDir)

        let remoteWorktree = try await createGitWorktree(
            for: localCloneDir.path,
            baseRef: "refs/remotes/origin/release",
            baseDirectory: worktreesBase.path
        )
        let remoteWorktreeURL = URL(fileURLWithPath: remoteWorktree.worktreePath)
        #expect(try runGit(["rev-parse", "HEAD"], in: remoteWorktreeURL) == latestReleaseCommit)
        await removeGitWorktreeIfClean(at: remoteWorktree.worktreePath, baseDirectory: worktreesBase.path)

        // Explicit local baseRef works even if origin is unreachable
        try runGit(["remote", "set-url", "origin", "/nonexistent/origin.git"], in: localCloneDir)
        let localWorktree = try await createGitWorktree(
            for: localCloneDir.path,
            baseRef: "refs/heads/local-wip",
            baseDirectory: worktreesBase.path
        )
        let localWorktreeURL = URL(fileURLWithPath: localWorktree.worktreePath)
        #expect(try runGit(["rev-parse", "HEAD"], in: localWorktreeURL) == localWipCommit)
        #expect(FileManager.default.fileExists(atPath: localWorktreeURL.appendingPathComponent("wip.txt").path))
        await removeGitWorktreeIfClean(at: localWorktree.worktreePath, baseDirectory: worktreesBase.path)

        // Non-existent explicit baseRef reports gitCommandFailed (not noCommitsInRepository)
        do {
            _ = try await createGitWorktree(
                for: localCloneDir.path,
                baseRef: "refs/heads/does-not-exist",
                baseDirectory: worktreesBase.path
            )
            Issue.record("Expected createGitWorktree to throw for missing explicit baseRef")
        } catch let error as GitWorktreeError {
            guard case .gitCommandFailed(let args, _, _) = error else {
                Issue.record("Unexpected GitWorktreeError: \(error)")
                return
            }
            #expect(args == ["rev-parse", "--verify", "refs/heads/does-not-exist"])
        }
    }

    @Test func worktreeIncludePureHelpersParsePatternsAndValidatePaths() {
        let raw = """
        # Comment line

           \t
        /.env.local
        web/admin/.env*
        !web/admin/.env.skip
        ios/UGCMap/GoogleService-Info.plist
        **/*.secret
        \\#escaped-hash.env
        ../outside.txt
        /../outside.txt
        nested/../../outside.txt
        !../negated-outside.txt
        a/\\../escaped-traversal.txt
        """
        #expect(
            parseWorktreeIncludePatterns(raw) == [
                "/.env.local",
                "web/admin/.env*",
                "!web/admin/.env.skip",
                "ios/UGCMap/GoogleService-Info.plist",
                "**/*.secret",
                "\\#escaped-hash.env"
            ]
        )
        #expect(parseWorktreeIncludePatterns("# only comment\n\n   \n").isEmpty)

        #expect(isSafeWorktreeIncludeRelativePath(".env.local") == true)
        #expect(isSafeWorktreeIncludeRelativePath("ios/UGCMap/GoogleService-Info.plist") == true)
        #expect(isSafeWorktreeIncludeRelativePath("") == false)
        #expect(isSafeWorktreeIncludeRelativePath("/.env.local") == false)
        #expect(isSafeWorktreeIncludeRelativePath("../outside.txt") == false)
        #expect(isSafeWorktreeIncludeRelativePath("a/../b") == false)
        #expect(isSafeWorktreeIncludeRelativePath("./.env.local") == false)
        #expect(isSafeWorktreeIncludeRelativePath("a//b") == false)
        #expect(isSafeWorktreeIncludeRelativePath(".git") == false)
        #expect(isSafeWorktreeIncludeRelativePath(".git/config") == false)
        #expect(isSafeWorktreeIncludeRelativePath("bad\0path") == false)

        #expect(isPathWithinDirectory("/tmp/repo/.env.local", directory: "/tmp/repo") == true)
        #expect(isPathWithinDirectory("/tmp/repo", directory: "/tmp/repo") == false)
        #expect(isPathWithinDirectory("/tmp/repo-other/.env.local", directory: "/tmp/repo") == false)
        #expect(isPathWithinDirectory("/tmp/repo/../outside.txt", directory: "/tmp/repo") == false)
    }

    @Test func shouldExpandIgnoredDirectoryAndCollectCandidatePathspecs() {
        #expect(shouldExpandIgnoredDirectory("node_modules/", for: ["CLAUDE.local.md", "/.env.local", "web/admin/.env*"]) == false)
        #expect(shouldExpandIgnoredDirectory(".claude/worktrees/", for: ["CLAUDE.local.md", "AGENTS.override.md"]) == false)
        #expect(shouldExpandIgnoredDirectory("secrets/", for: ["secrets/api.key"]) == true)
        #expect(shouldExpandIgnoredDirectory("secrets/", for: ["secrets/"]) == true)
        #expect(shouldExpandIgnoredDirectory("secrets/", for: ["secrets"]) == true)
        #expect(shouldExpandIgnoredDirectory("secrets/", for: ["/secrets/**"]) == true)
        #expect(shouldExpandIgnoredDirectory("secrets/", for: ["**/secrets/api.key"]) == true)
        #expect(shouldExpandIgnoredDirectory("secrets/", for: ["!secrets/"]) == false)
        #expect(shouldExpandIgnoredDirectory("web/admin/tmp/", for: ["web/admin/tmp/cache.env"]) == true)
        #expect(shouldExpandIgnoredDirectory("web/admin/tmp/", for: ["web/*/tmp/cache.env"]) == true)
        #expect(shouldExpandIgnoredDirectory("web/api/", for: ["web/admin/tmp/cache.env"]) == false)

        let pathspecs = collectWorktreeIncludeCandidatePathspecs(
            ignoredEntries: [
                ".env.local",
                "node_modules/",
                "secrets/",
                ".git/config",
                "../outside.env",
                "web/admin/.env[local]"
            ],
            patterns: ["/.env.local", "secrets/api.key", "CLAUDE.local.md"]
        )
        #expect(pathspecs == [
            ":(literal).env.local",
            ":(literal)secrets",
            ":(literal)web/admin/.env[local]"
        ])
    }

    @Test func worktreeIncludeExpandsTargetedIgnoredDirectoryWhileSkippingUnrelatedIgnoredDirectories() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-worktreeinclude-dir-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tempRoot.appendingPathComponent("sample-repo", isDirectory: true)
        let worktreesBase = tempRoot.appendingPathComponent("worktrees", isDirectory: true)

        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try runTestGit(["init"], in: repoDir)
        try runTestGit(["config", "user.email", "test@example.com"], in: repoDir)
        try runTestGit(["config", "user.name", "Test User"], in: repoDir)

        try writeTestFile(
            ".gitignore",
            content: """
            secrets/
            node_modules/
            CLAUDE.local.md
            """,
            in: repoDir
        )
        try writeTestFile(
            ".worktreeinclude",
            content: """
            secrets/api.key
            CLAUDE.local.md
            """,
            in: repoDir
        )
        try runTestGit(["add", ".gitignore", ".worktreeinclude"], in: repoDir)
        try runTestGit(["commit", "-m", "Initial commit"], in: repoDir)

        try writeTestFile("secrets/api.key", content: "SECRET_KEY=1\n", in: repoDir)
        try writeTestFile("secrets/ignored.txt", content: "NOT_INCLUDED=1\n", in: repoDir)
        try writeTestFile("CLAUDE.local.md", content: "ROOT_CLAUDE=1\n", in: repoDir)
        try writeTestFile("node_modules/pkg/CLAUDE.local.md", content: "VENDOR_CLAUDE=1\n", in: repoDir)

        let worktree = try await createGitWorktree(for: repoDir.path, baseDirectory: worktreesBase.path)
        let wtURL = URL(fileURLWithPath: worktree.worktreePath)

        #expect(try String(contentsOf: wtURL.appendingPathComponent("secrets/api.key"), encoding: .utf8) == "SECRET_KEY=1\n")
        #expect(try String(contentsOf: wtURL.appendingPathComponent("CLAUDE.local.md"), encoding: .utf8) == "ROOT_CLAUDE=1\n")
        #expect(!FileManager.default.fileExists(atPath: wtURL.appendingPathComponent("secrets/ignored.txt").path))
        #expect(!FileManager.default.fileExists(atPath: wtURL.appendingPathComponent("node_modules/pkg/CLAUDE.local.md").path))
    }

    @Test func createGitWorktreeCopiesWorktreeIncludedIgnoredFiles() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-worktreeinclude-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tempRoot.appendingPathComponent("sample-repo", isDirectory: true)
        let worktreesBase = tempRoot.appendingPathComponent("worktrees", isDirectory: true)

        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try runTestGit(["init"], in: repoDir)
        try runTestGit(["config", "user.email", "test@example.com"], in: repoDir)
        try runTestGit(["config", "user.name", "Test User"], in: repoDir)

        try writeTestFile(
            ".gitignore",
            content: """
            .env.local
            web/admin/.env*
            !web/admin/.env.example
            ios/UGCMap/GoogleService-Info.plist
            **/*.secret
            """,
            in: repoDir
        )
        try writeTestFile("web/admin/.env.example", content: "TRACKED_EXAMPLE=1\n", in: repoDir)
        try writeTestFile(
            ".worktreeinclude",
            content: """
            # Local ignored files to carry into new worktrees

            /.env.local
            web/admin/.env*
            !web/admin/.env.skip
            ios/UGCMap/GoogleService-Info.plist
            **/*.secret
            *.untracked-only
            missing/does-not-exist.env
            """,
            in: repoDir
        )
        try runTestGit(["add", ".gitignore", "web/admin/.env.example", ".worktreeinclude"], in: repoDir)
        try runTestGit(["commit", "-m", "Initial commit"], in: repoDir)

        // Ignored local files that should be copied
        try writeTestFile(".env.local", content: "ROOT_LOCAL=1\n", in: repoDir)
        try writeTestFile("web/admin/.env.local", content: "ADMIN_LOCAL=1\n", in: repoDir)
        try writeTestFile("web/admin/.env.development", content: "ADMIN_DEV=1\n", in: repoDir)
        try writeTestFile("ios/UGCMap/GoogleService-Info.plist", content: "<plist>secret</plist>\n", in: repoDir)
        try writeTestFile("packages/api/keys/token.secret", content: "API_SECRET=1\n", in: repoDir)

        // Files that must NOT be copied
        try writeTestFile("sub/.env.local", content: "NESTED_LOCAL=1\n", in: repoDir)
        try writeTestFile("web/admin/.env.skip", content: "NEGATED=1\n", in: repoDir)
        try writeTestFile("notes.untracked-only", content: "NOT_IGNORED=1\n", in: repoDir)

        // Modify tracked file locally in source repo to verify it is not copied over the worktree checkout
        try writeTestFile("web/admin/.env.example", content: "MODIFIED_IN_SOURCE=1\n", in: repoDir)

        let worktree = try await createGitWorktree(for: repoDir.path, baseDirectory: worktreesBase.path)
        let wtURL = URL(fileURLWithPath: worktree.worktreePath)

        #expect(try String(contentsOf: wtURL.appendingPathComponent(".env.local"), encoding: .utf8) == "ROOT_LOCAL=1\n")
        #expect(try String(contentsOf: wtURL.appendingPathComponent("web/admin/.env.local"), encoding: .utf8) == "ADMIN_LOCAL=1\n")
        #expect(try String(contentsOf: wtURL.appendingPathComponent("web/admin/.env.development"), encoding: .utf8) == "ADMIN_DEV=1\n")
        #expect(
            try String(contentsOf: wtURL.appendingPathComponent("ios/UGCMap/GoogleService-Info.plist"), encoding: .utf8)
                == "<plist>secret</plist>\n"
        )
        #expect(
            try String(contentsOf: wtURL.appendingPathComponent("packages/api/keys/token.secret"), encoding: .utf8)
                == "API_SECRET=1\n"
        )

        // Git-tracked file keeps committed content and is not overwritten
        #expect(try String(contentsOf: wtURL.appendingPathComponent("web/admin/.env.example"), encoding: .utf8) == "TRACKED_EXAMPLE=1\n")

        // Root-anchored /.env.local does not match sub/.env.local; negated and non-ignored files are skipped
        #expect(!FileManager.default.fileExists(atPath: wtURL.appendingPathComponent("sub/.env.local").path))
        #expect(!FileManager.default.fileExists(atPath: wtURL.appendingPathComponent("web/admin/.env.skip").path))
        #expect(!FileManager.default.fileExists(atPath: wtURL.appendingPathComponent("notes.untracked-only").path))
    }

    @Test func worktreeIncludePreservesExistingDestinationFilesAndHandlesNoMatches() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-worktreeinclude-existing-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tempRoot.appendingPathComponent("sample-repo", isDirectory: true)
        let destDir = tempRoot.appendingPathComponent("dest-worktree", isDirectory: true)
        let worktreesBase = tempRoot.appendingPathComponent("worktrees", isDirectory: true)

        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try runTestGit(["init"], in: repoDir)
        try runTestGit(["config", "user.email", "test@example.com"], in: repoDir)
        try runTestGit(["config", "user.name", "Test User"], in: repoDir)
        try Data(".env.local\n".utf8).write(to: repoDir.appendingPathComponent(".gitignore"))
        try Data("nonexistent/*.env\n".utf8).write(to: repoDir.appendingPathComponent(".worktreeinclude"))
        try runTestGit(["add", ".gitignore", ".worktreeinclude"], in: repoDir)
        try runTestGit(["commit", "-m", "Initial commit"], in: repoDir)

        // No matching files -> succeeds without error
        let worktree = try await createGitWorktree(for: repoDir.path, baseDirectory: worktreesBase.path)
        #expect(FileManager.default.fileExists(atPath: worktree.worktreePath))

        // Existing destination file must not be overwritten
        try Data("/.env.local\n".utf8).write(to: repoDir.appendingPathComponent(".worktreeinclude"))
        try Data("FROM_SOURCE\n".utf8).write(to: repoDir.appendingPathComponent(".env.local"))
        try Data("ALREADY_PRESENT\n".utf8).write(to: destDir.appendingPathComponent(".env.local"))

        await copyWorktreeIncludedFiles(from: repoDir.path, to: destDir.path)
        #expect(try String(contentsOf: destDir.appendingPathComponent(".env.local"), encoding: .utf8) == "ALREADY_PRESENT\n")
    }

    @Test func worktreeIncludeRejectsUnsafePathsSymlinksAndContinuesOnCopyFailure() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-worktreeinclude-security-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tempRoot.appendingPathComponent("sample-repo", isDirectory: true)
        let destDir = tempRoot.appendingPathComponent("dest-worktree", isDirectory: true)
        let outsideFile = tempRoot.appendingPathComponent("outside-secret.txt")
        let worktreesBase = tempRoot.appendingPathComponent("worktrees", isDirectory: true)

        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try Data("OUTSIDE_SECRET\n".utf8).write(to: outsideFile)

        try runTestGit(["init"], in: repoDir)
        try runTestGit(["config", "user.email", "test@example.com"], in: repoDir)
        try runTestGit(["config", "user.name", "Test User"], in: repoDir)
        try Data("*.env\nblocked/\n".utf8).write(to: repoDir.appendingPathComponent(".gitignore"))
        try Data(
            """
            ../outside-secret.txt
            escape-link.env
            blocked/nested.env
            valid.env
            """.utf8
        ).write(to: repoDir.appendingPathComponent(".worktreeinclude"))
        try runTestGit(["add", ".gitignore", ".worktreeinclude"], in: repoDir)
        try runTestGit(["commit", "-m", "Initial commit"], in: repoDir)

        try FileManager.default.createSymbolicLink(
            at: repoDir.appendingPathComponent("escape-link.env"),
            withDestinationURL: outsideFile
        )
        let blockedDir = repoDir.appendingPathComponent("blocked", isDirectory: true)
        try FileManager.default.createDirectory(at: blockedDir, withIntermediateDirectories: true)
        try Data("BLOCKED\n".utf8).write(to: blockedDir.appendingPathComponent("nested.env"))
        try Data("VALID=1\n".utf8).write(to: repoDir.appendingPathComponent("valid.env"))

        // End-to-end worktree creation rejects traversal & outside symlink, copies valid file
        let worktree = try await createGitWorktree(for: repoDir.path, baseDirectory: worktreesBase.path)
        let wtURL = URL(fileURLWithPath: worktree.worktreePath)
        #expect(!FileManager.default.fileExists(atPath: wtURL.appendingPathComponent("escape-link.env").path))
        #expect(!FileManager.default.fileExists(atPath: wtURL.appendingPathComponent("outside-secret.txt").path))
        #expect(try String(contentsOf: wtURL.appendingPathComponent("valid.env"), encoding: .utf8) == "VALID=1\n")

        // Individual copy failure (destination parent path occupied by a regular file) logs warning and continues
        try Data("occupies directory path\n".utf8).write(to: destDir.appendingPathComponent("blocked"))
        await copyWorktreeIncludedFiles(from: repoDir.path, to: destDir.path)
        #expect(!FileManager.default.fileExists(atPath: destDir.appendingPathComponent("escape-link.env").path))
        #expect(try String(contentsOf: destDir.appendingPathComponent("valid.env"), encoding: .utf8) == "VALID=1\n")
    }

    @Test func parseGitDirPointerAndResolveMainRepositoryRootPureHelpers() {
        #expect(
            parseGitDirPointer(
                "gitdir: /Users/me/repo/.git/worktrees/wt-1\n",
                relativeTo: "/Users/me/worktrees/wt-1"
            ) == "/Users/me/repo/.git/worktrees/wt-1"
        )
        #expect(
            parseGitDirPointer(
                "gitdir: ../../repo/.git/worktrees/wt-1\n",
                relativeTo: "/Users/me/worktrees/wt-1"
            ) == "/Users/me/repo/.git/worktrees/wt-1"
        )
        #expect(parseGitDirPointer("invalid", relativeTo: "/tmp") == nil)
        #expect(parseGitDirPointer("gitdir:   ", relativeTo: "/tmp") == nil)

        #expect(
            resolveMainRepositoryRoot(
                gitDir: "/Users/me/repo/.git/worktrees/wt-1",
                commonDirContent: "../..\n"
            ) == "/Users/me/repo"
        )
        #expect(
            resolveMainRepositoryRoot(
                gitDir: "/Users/me/repo/.git/worktrees/wt-1",
                commonDirContent: "/Users/me/repo/.git\n"
            ) == "/Users/me/repo"
        )
        #expect(
            resolveMainRepositoryRoot(
                gitDir: "/Users/me/repo/.git",
                commonDirContent: "."
            ) == nil
        )
        #expect(
            resolveMainRepositoryRoot(
                gitDir: "/Users/me/bare.git/worktrees/wt-1",
                commonDirContent: "../.."
            ) == nil
        )
    }

    @Test func resolveLinkedWorktreeMainRepositoryRootWithoutSpawningGit() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hg-resolve-root-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tempRoot.appendingPathComponent("main-repo", isDirectory: true)
        let worktreesBase = tempRoot.appendingPathComponent("worktrees", isDirectory: true)
        let plainDir = tempRoot.appendingPathComponent("not-git", isDirectory: true)
        let submoduleDir = tempRoot.appendingPathComponent("submodule-like", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: submoduleDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try runTestGit(["init", "-b", "main"], in: repoDir)
        try runTestGit(["config", "user.email", "test@example.com"], in: repoDir)
        try runTestGit(["config", "user.name", "Test"], in: repoDir)
        try Data("hello\n".utf8).write(to: repoDir.appendingPathComponent("README.md"))
        try runTestGit(["add", "README.md"], in: repoDir)
        try runTestGit(["commit", "-m", "Initial commit"], in: repoDir)

        let worktree = try await createGitWorktree(for: repoDir.path, baseDirectory: worktreesBase.path)
        let nestedDir = URL(fileURLWithPath: worktree.worktreePath, isDirectory: true)
            .appendingPathComponent("sub/dir", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        // Submodule-like .git file points to a gitdir without a commondir file
        let fakeModuleGitDir = tempRoot.appendingPathComponent("modules/sub", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeModuleGitDir, withIntermediateDirectories: true)
        try Data("gitdir: \(fakeModuleGitDir.path)\n".utf8)
            .write(to: submoduleDir.appendingPathComponent(".git"))

        let expectedMainRoot = repoDir.resolvingSymlinksInPath().standardizedFileURL.path
        #expect(resolveLinkedWorktreeMainRepositoryRoot(at: worktree.worktreePath) == expectedMainRoot)
        #expect(resolveLinkedWorktreeMainRepositoryRoot(at: nestedDir.path) == expectedMainRoot)
        #expect(resolveLinkedWorktreeMainRepositoryRoot(at: repoDir.path) == nil)
        #expect(resolveLinkedWorktreeMainRepositoryRoot(at: plainDir.path) == nil)
        #expect(resolveLinkedWorktreeMainRepositoryRoot(at: submoduleDir.path) == nil)
        #expect(resolveLinkedWorktreeMainRepositoryRoot(at: tempRoot.appendingPathComponent("missing").path) == nil)
    }

    @Test func isGitRemoteFetchFreshRespectsTTLBoundary() {
        let base = ContinuousClock().now
        let ttl: Duration = .seconds(30)

        #expect(isGitRemoteFetchFresh(lastSucceededAt: nil, now: base, freshDuration: ttl) == false)
        #expect(isGitRemoteFetchFresh(lastSucceededAt: base, now: base.advanced(by: .seconds(0)), freshDuration: ttl) == true)
        #expect(isGitRemoteFetchFresh(lastSucceededAt: base, now: base.advanced(by: .seconds(29)), freshDuration: ttl) == true)
        #expect(isGitRemoteFetchFresh(lastSucceededAt: base, now: base.advanced(by: .seconds(30)), freshDuration: ttl) == false)
        #expect(isGitRemoteFetchFresh(lastSucceededAt: base, now: base.advanced(by: .seconds(45)), freshDuration: ttl) == false)
    }

    @Test func gitRemotePrefetcherSkipsRedundantFetchAndFallsBackOnFailure() async throws {
        let fixture = try makeRemoteAheadFixture(prefix: "hypergravity-prefetch")
        defer { try? FileManager.default.removeItem(at: fixture.tempRoot) }

        let prefetcher = GitRemotePrefetcher()
        let prefetched = await prefetcher.prefetch(repositoryRoot: fixture.localCloneDir.path, remoteName: "origin")
        #expect(prefetched == true)
        // Fresh hit returns false without re-fetching
        let freshHit = await prefetcher.prefetch(repositoryRoot: fixture.localCloneDir.path, remoteName: "origin")
        #expect(freshHit == false)

        // Break origin URL after prefetch; createGitWorktree should skip redundant fetch and still use v2
        try runTestGit(["remote", "set-url", "origin", "/nonexistent/origin.git"], in: fixture.localCloneDir)
        let worktree = try await createGitWorktree(
            for: fixture.localCloneDir.path,
            baseDirectory: fixture.worktreesBase.path,
            remotePrefetcher: prefetcher
        )
        let content = try String(
            contentsOf: URL(fileURLWithPath: worktree.worktreePath).appendingPathComponent("file.txt"),
            encoding: .utf8
        )
        #expect(content == "v2\n")
        await removeGitWorktreeIfClean(at: worktree.worktreePath, baseDirectory: fixture.worktreesBase.path)

        // With a fresh prefetcher against broken origin, prefetch fails quietly and createGitWorktree surfaces the fetch error
        let failingPrefetcher = GitRemotePrefetcher()
        let failedPrefetch = await failingPrefetcher.prefetch(repositoryRoot: fixture.localCloneDir.path, remoteName: "origin")
        #expect(failedPrefetch == false)

        do {
            _ = try await createGitWorktree(
                for: fixture.localCloneDir.path,
                baseDirectory: fixture.worktreesBase.path,
                remotePrefetcher: failingPrefetcher
            )
            Issue.record("Expected createGitWorktree to fall back to git fetch and throw")
        } catch let error as GitWorktreeError {
            guard case .gitCommandFailed(let args, _, _) = error else {
                Issue.record("Unexpected GitWorktreeError: \(error)")
                return
            }
            #expect(args == ["fetch", "origin"])
        }
    }

    @Test func createGitWorktreeSkipsFetchWhenFetchRemoteIsFalse() async throws {
        let fixture = try makeRemoteAheadFixture(prefix: "hypergravity-skip-fetch")
        defer { try? FileManager.default.removeItem(at: fixture.tempRoot) }

        func createAndReadFile(fetchRemote: Bool) async throws -> String {
            let worktree = try await createGitWorktree(
                for: fixture.localCloneDir.path,
                fetchRemote: fetchRemote,
                baseDirectory: fixture.worktreesBase.path
            )
            let content = try String(
                contentsOf: URL(fileURLWithPath: worktree.worktreePath).appendingPathComponent("file.txt"),
                encoding: .utf8
            )
            await removeGitWorktreeIfClean(at: worktree.worktreePath, baseDirectory: fixture.worktreesBase.path)
            return content
        }

        // With fetchRemote == false, worktree uses local origin/main (v1) without fetching v2
        #expect(try await createAndReadFile(fetchRemote: false) == "v1\n")

        // Even with a broken origin URL, fetchRemote == false succeeds without touching remote
        try runTestGit(["remote", "set-url", "origin", "/nonexistent/origin.git"], in: fixture.localCloneDir)
        #expect(try await createAndReadFile(fetchRemote: false) == "v1\n")

        // Restore origin URL and verify fetchRemote == true fetches v2
        try runTestGit(["remote", "set-url", "origin", fixture.originBareDir.path], in: fixture.localCloneDir)
        #expect(try await createAndReadFile(fetchRemote: true) == "v2\n")
    }

    @MainActor
    @Test func storePersistsFetchRemoteForWorktreePerDirectory() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-fetch-pref-\(UUID().uuidString)", isDirectory: true)
        let dirA = tempRoot.appendingPathComponent("repo-a", isDirectory: true)
        let dirB = tempRoot.appendingPathComponent("repo-b", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let suiteName = "HypergravityTests.fetchRemote.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        store.selectWorkspaceDirectory(dirA.path)
        #expect(store.fetchRemoteForWorktree == true)

        store.fetchRemoteForWorktree = false
        #expect(store.fetchRemoteForWorktree == false)

        // Switch to dirB: defaults to true independently of dirA
        store.selectWorkspaceDirectory(dirB.path)
        #expect(store.fetchRemoteForWorktree == true)

        // Switch back to dirA: restores false
        store.selectWorkspaceDirectory(dirA.path)
        #expect(store.fetchRemoteForWorktree == false)

        // Simulate relaunch with same UserDefaults: restores per-directory settings
        let relaunchedStore = HypergravityStore(userDefaults: defaults)
        #expect(relaunchedStore.fetchRemoteForWorktree == false)
        relaunchedStore.selectWorkspaceDirectory(dirB.path)
        #expect(relaunchedStore.fetchRemoteForWorktree == true)

        // Toggling back to true persists across relaunch
        relaunchedStore.selectWorkspaceDirectory(dirA.path)
        relaunchedStore.fetchRemoteForWorktree = true
        let secondRelaunch = HypergravityStore(userDefaults: defaults)
        #expect(secondRelaunch.fetchRemoteForWorktree == true)
    }

    private func makeRemoteAheadFixture(
        prefix: String
    ) throws -> (tempRoot: URL, originBareDir: URL, localCloneDir: URL, worktreesBase: URL) {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        let originBareDir = tempRoot.appendingPathComponent("origin.git", isDirectory: true)
        let upstreamCloneDir = tempRoot.appendingPathComponent("upstream", isDirectory: true)
        let localCloneDir = tempRoot.appendingPathComponent("local", isDirectory: true)
        let worktreesBase = tempRoot.appendingPathComponent("worktrees", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        try runTestGit(["init", "--bare", "--initial-branch=main", originBareDir.path], in: tempRoot)
        try runTestGit(["clone", originBareDir.path, upstreamCloneDir.path], in: tempRoot)
        try runTestGit(["config", "user.email", "test@example.com"], in: upstreamCloneDir)
        try runTestGit(["config", "user.name", "Test User"], in: upstreamCloneDir)
        try writeTestFile("file.txt", content: "v1\n", in: upstreamCloneDir)
        try runTestGit(["add", "file.txt"], in: upstreamCloneDir)
        try runTestGit(["commit", "-m", "v1"], in: upstreamCloneDir)
        try runTestGit(["push", "-u", "origin", "main"], in: upstreamCloneDir)

        try runTestGit(["clone", originBareDir.path, localCloneDir.path], in: tempRoot)

        // Advance origin/main remotely
        try writeTestFile("file.txt", content: "v2\n", in: upstreamCloneDir)
        try runTestGit(["add", "file.txt"], in: upstreamCloneDir)
        try runTestGit(["commit", "-m", "v2"], in: upstreamCloneDir)
        try runTestGit(["push", "origin", "main"], in: upstreamCloneDir)

        return (tempRoot, originBareDir, localCloneDir, worktreesBase)
    }

    @Test func filtersUnusedManagedWorktreePaths() {
        let base = "/Users/example/.hypergravity/worktrees"
        let activeWt = "\(base)/repo/active-wt"
        let activeSubdirWt = "\(base)/repo/active-subdir-wt"
        let archivedWt = "\(base)/repo/archived-wt"
        let orphanWt = "\(base)/repo/orphan-wt"
        let unmanagedPath = "/Users/example/other/repo"

        let result = filterUnusedManagedWorktreePaths(
            managedPaths: [orphanWt, activeWt, activeSubdirWt, archivedWt, unmanagedPath, orphanWt],
            activeSessionCwds: [activeWt, "\(activeSubdirWt)/Sources"],
            archivedSessionCwds: [archivedWt],
            baseDirectory: base
        )

        #expect(result.count == 2)
        #expect(result[0].path == archivedWt)
        #expect(result[0].reason == .archivedSession)
        #expect(result[1].path == orphanWt)
        #expect(result[1].reason == .orphaned)
    }

    @Test func inspectsAndRemovesUnusedManagedWorktreesWithCleanAndForceModes() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-unused-wt-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tempRoot.appendingPathComponent("sample-repo", isDirectory: true)
        let worktreesBase = tempRoot.appendingPathComponent("worktrees", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try runTestGit(["init"], in: repoDir)
        try runTestGit(["config", "user.email", "test@example.com"], in: repoDir)
        try runTestGit(["config", "user.name", "Test User"], in: repoDir)
        try writeTestFile("README.md", content: "hello\n", in: repoDir)
        try runTestGit(["add", "README.md"], in: repoDir)
        try runTestGit(["commit", "-m", "Initial commit"], in: repoDir)

        let activeWt = try await createGitWorktree(for: repoDir.path, baseDirectory: worktreesBase.path)
        let archivedCleanWt = try await createGitWorktree(for: repoDir.path, baseDirectory: worktreesBase.path)
        let orphanDirtyWt = try await createGitWorktree(for: repoDir.path, baseDirectory: worktreesBase.path)

        try writeTestFile("uncommitted.txt", content: "dirty\n", in: URL(fileURLWithPath: orphanDirtyWt.worktreePath))

        let candidates = await inspectUnusedManagedWorktrees(
            activeSessionCwds: [activeWt.worktreePath],
            archivedSessionCwds: [archivedCleanWt.worktreePath],
            baseDirectory: worktreesBase.path
        )

        let archivedCleanCanonical = URL(fileURLWithPath: archivedCleanWt.worktreePath).resolvingSymlinksInPath().standardizedFileURL.path
        let orphanDirtyCanonical = URL(fileURLWithPath: orphanDirtyWt.worktreePath).resolvingSymlinksInPath().standardizedFileURL.path
        #expect(candidates.count == 2)
        let cleanCandidate = try #require(candidates.first(where: { $0.path == archivedCleanCanonical }))
        let dirtyCandidate = try #require(candidates.first(where: { $0.path == orphanDirtyCanonical }))
        #expect(cleanCandidate.status == .clean)
        #expect(cleanCandidate.reason == .archivedSession)
        #expect(cleanCandidate.sizeBytes > 0)
        #expect(dirtyCandidate.status == .dirty)
        #expect(dirtyCandidate.reason == .orphaned)
        #expect(dirtyCandidate.sizeBytes > 0)

        let safeSummary = await removeManagedWorktrees(
            candidates,
            includeDirty: false,
            baseDirectory: worktreesBase.path
        )
        #expect(safeSummary == WorktreeRemovalSummary(
            removedCount: 1,
            removedBytes: cleanCandidate.sizeBytes,
            skippedDirtyCount: 1,
            failedCount: 0
        ))
        #expect(!FileManager.default.fileExists(atPath: archivedCleanWt.worktreePath))
        #expect(FileManager.default.fileExists(atPath: orphanDirtyWt.worktreePath))
        #expect(FileManager.default.fileExists(atPath: activeWt.worktreePath))

        let forceSummary = await removeManagedWorktrees(
            [dirtyCandidate],
            includeDirty: true,
            baseDirectory: worktreesBase.path
        )
        #expect(forceSummary == WorktreeRemovalSummary(
            removedCount: 1,
            removedBytes: dirtyCandidate.sizeBytes,
            skippedDirtyCount: 0,
            failedCount: 0
        ))
        #expect(!FileManager.default.fileExists(atPath: orphanDirtyWt.worktreePath))
        #expect(FileManager.default.fileExists(atPath: activeWt.worktreePath))
    }

    @Test func parsesDuKilobytesOutputAndFormatsByteCounts() {
        #expect(parseDuKilobytesOutput("1024\t/Users/example/.hypergravity/worktrees/repo/wt\n") == 1_048_576)
        #expect(parseDuKilobytesOutput("  0   /tmp/empty\n") == 0)
        #expect(parseDuKilobytesOutput("") == nil)
        #expect(parseDuKilobytesOutput("not-a-number\t/tmp") == nil)
        #expect(formatStorageByteCount(0) == "0 B")
        #expect(formatStorageByteCount(-10) == "0 B")
        #expect(!formatStorageByteCount(2_500_000_000).isEmpty)
    }

    private func writeTestFile(_ relativePath: String, content: String, in dir: URL) throws {
        let url = dir.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }

    private func runTestGit(_ args: [String], in dir: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = args
        proc.currentDirectoryURL = dir
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)
    }
}
