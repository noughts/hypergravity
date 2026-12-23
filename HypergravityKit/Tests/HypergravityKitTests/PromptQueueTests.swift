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

    @MainActor
    @Test
    func enqueueOrDispatchPromptQueuesWhenSessionIsActivelyRunning() throws {
        let suiteName = "HypergravityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        store.loadedSessions["sess-running"] = SessionState(
            sessionId: "sess-running",
            cwd: "/tmp/repo",
            title: "Running",
            updatedAt: nil,
            isRunning: true
        )

        let prompt = "Follow-up instruction while running"
        store.enqueueOrDispatchPrompt(sessionId: "sess-running", text: prompt)

        #expect(store.queuedPromptsBySession["sess-running"]?.map(\.text) == [prompt])
    }

    @Test
    func usageUpdateAfterAgentMessageEntersBackgroundTaskWaitingState() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var state = SessionState(
            sessionId: "sess-bg",
            cwd: "/tmp/repo",
            timeline: [
                .userMessage(id: "u-1", text: "閉じていいかな？", timestamp: base),
            ],
            isRunning: true
        )

        #expect(state.isActivelyRunning)
        #expect(!state.isWaitingForBackgroundTasks)

        // ツール実行前の usageUpdate（末尾が agentThought）では待機状態にならない
        state = applySessionUpdate(.agentThoughtChunk("Checking status"), to: state, receivedAt: base.addingTimeInterval(1))
        state = applySessionUpdate(.usageUpdate(ACPUsage(used: 100, size: 1000)), to: state, receivedAt: base.addingTimeInterval(2))
        #expect(state.isActivelyRunning)
        #expect(!state.isWaitingForBackgroundTasks)

        // テキスト応答の後の usageUpdate でバックグラウンドタスク待機状態に入る
        state = applySessionUpdate(.agentMessageChunk("はい、閉じて大丈夫です！"), to: state, receivedAt: base.addingTimeInterval(3))
        #expect(state.isActivelyRunning)
        #expect(!state.isWaitingForBackgroundTasks)

        state = applySessionUpdate(.usageUpdate(ACPUsage(used: 200, size: 1000)), to: state, receivedAt: base.addingTimeInterval(4))
        #expect(state.isRunning)
        #expect(state.isWaitingForBackgroundTasks)
        #expect(!state.isActivelyRunning)
        #expect(thinkingStartedAt(for: state) == nil)

        // メタデータ更新では待機状態を維持する
        state = applySessionUpdate(.sessionInfoUpdate(title: "Updated Title", updatedAt: nil), to: state, receivedAt: base.addingTimeInterval(5))
        #expect(state.isWaitingForBackgroundTasks)
        #expect(!state.isActivelyRunning)

        // バックグラウンドタスク完了などの reactive wakeup で再びアクティブ実行に戻る
        let completedCall = ToolCallState(
            toolCallId: "call-1",
            name: "run_command",
            title: "Download simulator",
            kind: "execute",
            status: .completed,
            outputText: nil
        )
        state = applySessionUpdate(.toolCallUpdate(completedCall), to: state, receivedAt: base.addingTimeInterval(10))
        #expect(state.isRunning)
        #expect(!state.isWaitingForBackgroundTasks)
        #expect(state.isActivelyRunning)

        // isRunning が false になると待機状態も自動で解除される
        state = applySessionUpdate(.agentMessageChunk("完了しました"), to: state, receivedAt: base.addingTimeInterval(11))
        state = applySessionUpdate(.usageUpdate(ACPUsage(used: 300, size: 1000)), to: state, receivedAt: base.addingTimeInterval(12))
        #expect(state.isWaitingForBackgroundTasks)

        state = state.updating(isRunning: false)
        #expect(!state.isRunning)
        #expect(!state.isWaitingForBackgroundTasks)
        #expect(!state.isActivelyRunning)
    }

    @Test
    func usageUpdateDoesNotEnterWaitingStateWhenSessionIsNotRunning() {
        var state = SessionState(
            sessionId: "sess-replay",
            cwd: "/tmp/repo",
            isRunning: false
        )
        state = applySessionUpdate(.agentMessageChunk("Replayed reply"), to: state)
        state = applySessionUpdate(.usageUpdate(ACPUsage(used: 150, size: 1000)), to: state)
        #expect(!state.isRunning)
        #expect(!state.isWaitingForBackgroundTasks)
        #expect(!state.isActivelyRunning)
    }

    @Test
    func hasPendingInteractionReflectsPendingPermissionsAndElicitations() {
        let base = SessionState(sessionId: "sess-1", cwd: "/tmp/repo")
        #expect(!base.hasPendingInteraction)

        let permission = ACPPermissionRequest(
            requestID: .int(1),
            sessionId: "sess-1",
            toolCallId: "call-1",
            toolName: "run_command",
            title: "Run command",
            argsText: "",
            options: []
        )
        #expect(base.updating(pendingPermissions: [permission]).hasPendingInteraction)

        let elicitation = ACPElicitationRequest(
            requestID: .int(2),
            sessionId: "sess-1",
            message: "Proceed?",
            fields: []
        )
        #expect(base.updating(pendingElicitations: [elicitation]).hasPendingInteraction)
    }

    @MainActor
    @Test
    func enqueueOrDispatchPromptQueuesWhenSessionHasPendingElicitationEvenIfWaitingForBackgroundTasks() throws {
        let suiteName = "HypergravityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        let elicitation = ACPElicitationRequest(
            requestID: .int(42),
            sessionId: "sess-elicit",
            message: "How should we proceed?",
            fields: []
        )
        store.loadedSessions["sess-elicit"] = SessionState(
            sessionId: "sess-elicit",
            cwd: "/tmp/repo",
            title: "Question Pending",
            updatedAt: nil,
            pendingElicitations: [elicitation],
            isRunning: true,
            isWaitingForBackgroundTasks: true
        )

        let prompt = "PR #6539 updated:\n- Merge conflicts detected"
        store.enqueueOrDispatchPrompt(sessionId: "sess-elicit", text: prompt)

        #expect(store.queuedPromptsBySession["sess-elicit"]?.map(\.text) == [prompt])
    }

    @Test
    func mergeRecalledQueuedPromptPreservesTextAndImages() {
        let img1 = ACPImageContent(id: "i1", data: Data([1]), mimeType: "image/png")
        let img2 = ACPImageContent(id: "i2", data: Data([2]), mimeType: "image/png")

        let intoEmpty = mergeRecalledQueuedPrompt(
            QueuedPrompt(text: "Queued", images: [img1]),
            intoText: "   ",
            images: []
        )
        #expect(intoEmpty.text == "Queued")
        #expect(intoEmpty.images == [img1])

        let mediaOnly = mergeRecalledQueuedPrompt(
            QueuedPrompt(text: "", images: [img1]),
            intoText: "Draft",
            images: [img2]
        )
        #expect(mediaOnly.text == "Draft")
        #expect(mediaOnly.images == [img1, img2])

        let bothText = mergeRecalledQueuedPrompt(
            QueuedPrompt(text: "First", images: [img1]),
            intoText: "Second",
            images: [img2]
        )
        #expect(bothText.text == "First\nSecond")
        #expect(bothText.images == [img1, img2])
    }

    @MainActor
    @Test
    func recallQueuedPromptMovesTextAndImagesBackToComposer() throws {
        let suiteName = "HypergravityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        let img1 = ACPImageContent(id: "img-1", data: Data([0xAA]), mimeType: "image/png")
        let img2 = ACPImageContent(id: "img-2", data: Data([0xBB]), mimeType: "image/png")
        let item1 = QueuedPrompt(text: "Queued text", images: [img1])
        let item2 = QueuedPrompt(text: "Stay queued")

        store.activeSessionId = "sess-1"
        store.queuedPromptsBySession["sess-1"] = [item1, item2]
        store.composerText = "Draft"
        store.composerImages = [img2]

        store.recallQueuedPrompt(id: item1.id)
        #expect(store.activeQueuedPrompts == [item2])
        #expect(store.composerText == "Queued text\nDraft")
        #expect(store.composerImages == [img1, img2])
    }
}
