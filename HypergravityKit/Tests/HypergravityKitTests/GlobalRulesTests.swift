import Foundation
import Testing
@testable import HypergravityKit

struct GlobalRulesTests {
    private func makeTempHome() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hg-global-rules-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func fileURLPointsToGeminiMarkdownInHome() {
        #expect(globalRulesFileURL(homeDirectory: "/Users/me").path == "/Users/me/.gemini/GEMINI.md")
    }

    @Test func missingFileLoadsAsEmptyAndSaveCreatesIt() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let url = globalRulesFileURL(homeDirectory: home.path)

        #expect(try loadGlobalRules(at: url) == "")

        try saveGlobalRules("be bold\n日本語で答える\n", to: url)
        #expect(try loadGlobalRules(at: url) == "be bold\n日本語で答える\n")
    }

    @Test func saveThroughSymlinkKeepsTheLinkAndWritesItsTarget() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let shared = home.appendingPathComponent("CLAUDE.md")
        try "old".write(to: shared, atomically: true, encoding: .utf8)
        let url = globalRulesFileURL(homeDirectory: home.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: shared)

        try saveGlobalRules("new", to: url)

        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: url.path) == shared.path)
        #expect(try String(contentsOf: shared, encoding: .utf8) == "new")
    }
}
