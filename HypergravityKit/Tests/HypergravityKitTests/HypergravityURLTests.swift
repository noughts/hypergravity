import Foundation
import Testing
@testable import HypergravityKit

struct HypergravityURLTests {
    @Test func parsesMinimalNewSessionURLWithDefaults() throws {
        let url = try #require(URL(string: "hypergravity://new-session"))
        let action = parseHypergravityURL(url)

        #expect(
            action == .newSession(
                NewSessionLaunchRequest(
                    workspace: nil,
                    useWorktree: true,
                    baseBranch: nil,
                    prompt: nil,
                    focus: false
                )
            )
        )
    }

    @Test func parsesAllNewSessionParametersIncludingEncodedJapanesePrompt() throws {
        var components = URLComponents(string: "hypergravity://new-session")!
        components.queryItems = [
            URLQueryItem(name: "workspace", value: "/tmp/example-repo/"),
            URLQueryItem(name: "worktree", value: "0"),
            URLQueryItem(name: "baseBranch", value: "origin/main"),
            URLQueryItem(name: "prompt", value: "別のバグを修正してください\n詳細: Foo.swift"),
            URLQueryItem(name: "focus", value: "1"),
        ]
        let url = try #require(components.url)

        let action = parseHypergravityURL(url)
        #expect(
            action == .newSession(
                NewSessionLaunchRequest(
                    workspace: "/tmp/example-repo",
                    useWorktree: false,
                    baseBranch: "origin/main",
                    prompt: "別のバグを修正してください\n詳細: Foo.swift",
                    focus: true
                )
            )
        )
    }

    @Test func supportsSnakeCaseBaseBranchAndCaseInsensitiveSchemeAndBooleans() throws {
        let url = try #require(
            URL(string: "HYPERGRAVITY://New-Session?worktree=false&base_branch=develop&focus=YES&prompt=%20%20")
        )

        let action = parseHypergravityURL(url)
        #expect(
            action == .newSession(
                NewSessionLaunchRequest(
                    workspace: nil,
                    useWorktree: false,
                    baseBranch: "develop",
                    prompt: nil,
                    focus: true
                )
            )
        )
    }

    @Test func expandsTildeInWorkspacePath() throws {
        let url = try #require(URL(string: "hypergravity://new-session?workspace=~/src/repo"))
        guard case .newSession(let request) = parseHypergravityURL(url) else {
            Issue.record("Expected newSession action")
            return
        }

        let expected = normalizeWorkspacePath((("~/src/repo") as NSString).expandingTildeInPath)
        #expect(request.workspace == expected)
    }

    @Test func parsesArchiveSessionURLWithExplicitSnakeCaseOrOmittedSessionId() throws {
        let explicit = try #require(URL(string: "hypergravity://archive-session?sessionId=abc-123"))
        #expect(parseHypergravityURL(explicit) == .archiveSession(ArchiveSessionRequest(sessionId: "abc-123")))

        let snakeCase = try #require(URL(string: "HYPERGRAVITY://Archive-Session?session_id=def-456"))
        #expect(parseHypergravityURL(snakeCase) == .archiveSession(ArchiveSessionRequest(sessionId: "def-456")))

        let omitted = try #require(URL(string: "hypergravity://archive-session"))
        #expect(parseHypergravityURL(omitted) == .archiveSession(ArchiveSessionRequest(sessionId: nil)))

        let blank = try #require(URL(string: "hypergravity://archive-session?sessionId=%20%20"))
        #expect(parseHypergravityURL(blank) == .archiveSession(ArchiveSessionRequest(sessionId: nil)))
    }

    @Test func rejectsUnrelatedSchemesAndHosts() throws {
        #expect(parseHypergravityURL(try #require(URL(string: "https://new-session"))) == nil)
        #expect(parseHypergravityURL(try #require(URL(string: "hypergravity://open-settings"))) == nil)
    }

    @MainActor
    @Test func archiveSessionFromRequestArchivesTargetOrActiveSession() async throws {
        let suiteName = "HypergravityURLTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        let first = ACPSessionSummary(sessionId: "s-1", cwd: "/tmp/repo", title: "First", updatedAt: nil)
        let second = ACPSessionSummary(sessionId: "s-2", cwd: "/tmp/repo", title: "Second", updatedAt: nil)
        store.sessions = [first, second]
        store.activeSessionId = "s-1"

        // Explicit sessionId archives that session without disturbing the active session.
        await store.archiveSession(from: ArchiveSessionRequest(sessionId: "s-2"))
        #expect(store.archivedSessionIds.contains("s-2"))
        #expect(!store.archivedSessionIds.contains("s-1"))
        #expect(store.activeSessionId == "s-1")

        // Omitted sessionId archives the currently active session.
        await store.archiveSession(from: ArchiveSessionRequest(sessionId: nil))
        #expect(store.archivedSessionIds.contains("s-1"))
        #expect(store.activeSessionId == nil)
    }
}
