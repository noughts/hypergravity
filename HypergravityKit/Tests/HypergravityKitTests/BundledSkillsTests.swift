import Foundation
import Testing
@testable import HypergravityKit

struct BundledSkillsTests {
    private func makeTempHome() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hg-bundled-skills-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func skillPathsResolveUnderGeminiConfigSkills() throws {
        let skill = try #require(hypergravityBundledSkills.first)
        #expect(
            globalSkillsDirectoryURL(homeDirectory: "/Users/me").path
                == "/Users/me/.gemini/config/skills"
        )
        #expect(
            bundledSkillFileURL(for: skill, homeDirectory: "/Users/me").path
                == "/Users/me/.gemini/config/skills/\(skill.id)/SKILL.md"
        )
    }

    @Test func togglingSkillCreatesAndRemovesSkillFile() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let skill = try #require(hypergravityBundledSkills.first)
        let fileURL = bundledSkillFileURL(for: skill, homeDirectory: home.path)
        let dirURL = bundledSkillDirectoryURL(for: skill, homeDirectory: home.path)

        #expect(!isBundledSkillEnabled(skill, homeDirectory: home.path))

        try setBundledSkillEnabled(true, for: skill, homeDirectory: home.path)
        #expect(isBundledSkillEnabled(skill, homeDirectory: home.path))
        let content = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(content.contains("name: \(skill.id)"))
        #expect(content.contains("description:"))
        #expect(content.contains("hypergravity://new-session"))
        #expect(content.contains("hypergravity://archive-session"))

        try setBundledSkillEnabled(false, for: skill, homeDirectory: home.path)
        #expect(!isBundledSkillEnabled(skill, homeDirectory: home.path))
        #expect(!FileManager.default.fileExists(atPath: dirURL.path))

        // Disabling an already-disabled skill is a no-op.
        try setBundledSkillEnabled(false, for: skill, homeDirectory: home.path)
        #expect(!isBundledSkillEnabled(skill, homeDirectory: home.path))
    }
}
