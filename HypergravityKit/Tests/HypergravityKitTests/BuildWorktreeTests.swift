import Foundation
import Testing
@testable import HypergravityKit

struct BuildWorktreeTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hg-build-worktree-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func parsesWorktreeNameFromGitFileContents() {
        let contents = "gitdir: /Users/dev/hypergravity/.git/worktrees/lively-cedar-6b53\n"
        #expect(worktreeName(fromGitFileContents: contents) == "lively-cedar-6b53")
    }

    @Test func ignoresSubmoduleAndInvalidGitFileContents() {
        #expect(worktreeName(fromGitFileContents: "gitdir: ../.git/modules/sub\n") == nil)
        #expect(worktreeName(fromGitFileContents: "") == nil)
        #expect(worktreeName(fromGitFileContents: "not-a-gitdir") == nil)
    }

    @Test func extractsWorktreeNameFromHypergravitySourcePath() {
        let path = "/Users/dev/.hypergravity/worktrees/hypergravity/lively-cedar-6b53/HypergravityKit/Sources/HypergravityKit/BuildWorktree.swift"
        #expect(worktreeName(fromSourceFilePath: path) == "lively-cedar-6b53")

        let mainPath = "/Users/dev/hypergravity/HypergravityKit/Sources/HypergravityKit/BuildWorktree.swift"
        #expect(worktreeName(fromSourceFilePath: mainPath) == nil)
    }

    @Test func detectsLinkedWorktreeFromFileSystem() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let dotGitFile = root.appendingPathComponent(".git")
        try "gitdir: /Users/dev/hypergravity/.git/worktrees/feature-wt\n"
            .write(to: dotGitFile, atomically: true, encoding: .utf8)

        let sourceFile = root
            .appendingPathComponent("HypergravityKit/Sources/HypergravityKit/BuildWorktree.swift")
        try FileManager.default.createDirectory(
            at: sourceFile.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        #expect(detectBuildWorktreeName(sourceFilePath: sourceFile.path) == "feature-wt")
    }

    @Test func returnsNilForMainRepositoryWithDotGitDirectory() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let dotGitDir = root.appendingPathComponent(".git", isDirectory: true)
        try FileManager.default.createDirectory(at: dotGitDir, withIntermediateDirectories: true)

        let sourceFile = root
            .appendingPathComponent("HypergravityKit/Sources/HypergravityKit/BuildWorktree.swift")
        try FileManager.default.createDirectory(
            at: sourceFile.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        #expect(detectBuildWorktreeName(sourceFilePath: sourceFile.path) == nil)
    }

    @Test func fallsBackToPathWhenNoDotGitExists() {
        let missingPath = "/nonexistent/.hypergravity/worktrees/hypergravity/fallback-wt/Sources/File.swift"
        #expect(detectBuildWorktreeName(sourceFilePath: missingPath) == "fallback-wt")
    }
}
