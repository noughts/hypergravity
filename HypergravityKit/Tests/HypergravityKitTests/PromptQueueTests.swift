import Foundation
import Testing
@testable import HypergravityKit

struct PromptQueueTests {
    @MainActor
    @Test
    func storeManagesActiveQueuedPromptsAndRemoval() throws {
        let suiteName = "HypergravityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        let item1 = QueuedPrompt(text: "First follow-up")
        let item2 = QueuedPrompt(text: "Second follow-up")

        store.activeSessionId = "sess-1"
        store.queuedPromptsBySession["sess-1"] = [item1, item2]
        #expect(store.activeQueuedPrompts == [item1, item2])

        store.removeQueuedPrompt(id: item1.id)
        #expect(store.activeQueuedPrompts == [item2])

        store.removeQueuedPrompt(id: item2.id)
        #expect(store.activeQueuedPrompts.isEmpty)
        #expect(store.queuedPromptsBySession["sess-1"] == nil)
    }

    @MainActor
    @Test
    func steerNextQueuedPromptDoesNothingWithoutClientAndPreservesQueue() throws {
        let suiteName = "HypergravityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        let item = QueuedPrompt(text: "Queued instruction")
        store.activeSessionId = "sess-1"
        store.queuedPromptsBySession["sess-1"] = [item]

        store.steerNextQueuedPrompt()
        #expect(store.activeQueuedPrompts == [item])
    }

    @MainActor
    @Test
    func sendPromptToSessionDoesNothingWithoutClientAndPreservesComposerDraft() throws {
        let suiteName = "HypergravityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        store.loadedSessions["sess-1"] = SessionState(
            sessionId: "sess-1",
            cwd: "/tmp/repo",
            title: "Test",
            updatedAt: nil,
            isRunning: true
        )
        store.composerText = "Draft message"

        store.sendPrompt("Create a PR and merge it.", to: "sess-1")
        #expect(store.queuedPromptsBySession["sess-1"] == nil)
        #expect(store.composerText == "Draft message")
    }
}
