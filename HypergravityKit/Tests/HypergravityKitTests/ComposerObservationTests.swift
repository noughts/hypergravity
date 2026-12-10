import Foundation
import Observation
import os
import SwiftUI
import Testing
@testable import HypergravityKit

@Suite("ComposerObservationTests")
struct ComposerObservationTests {
    @MainActor
    @Test func contentViewBodyDoesNotTrackComposerText() {
        let defaults = UserDefaults(suiteName: "HypergravityObsTest.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        let sessionId = "obs-session-1"

        store.connectionState = .ready(
            serverName: "Antigravity ACP Server",
            serverVersion: "1.5.27",
            promptCapabilities: ACPPromptCapabilities(image: true)
        )
        store.loadedSessions[sessionId] = SessionState(
            sessionId: sessionId,
            cwd: "/tmp/obs-workspace",
            title: "Observation Test",
            updatedAt: "2026-12-10T04:00:00Z"
        )
        store.activeSessionId = sessionId

        let view = ContentView(store: store)
        let invalidated = OSAllocatedUnfairLock(initialState: false)

        withObservationTracking {
            _ = view.body
        } onChange: {
            invalidated.withLock { $0 = true }
        }

        store.composerText = "hello"
        #expect(!invalidated.withLock { $0 })
    }

    @MainActor
    @Test func filteredSlashCommandsDoesNotTrackLoadedSessionsForNormalText() {
        let defaults = UserDefaults(suiteName: "HypergravityObsTest.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        let sessionId = "obs-session-2"

        store.loadedSessions[sessionId] = SessionState(
            sessionId: sessionId,
            cwd: "/tmp/obs-workspace",
            title: "Slash Command Test",
            updatedAt: "2026-12-10T04:00:00Z",
            availableCommands: [
                ACPSlashCommand(name: "compact", description: "Compact conversation")
            ]
        )
        store.activeSessionId = sessionId
        store.composerText = "normal prompt"

        let invalidated = OSAllocatedUnfairLock(initialState: false)
        let commands = withObservationTracking {
            store.filteredSlashCommands
        } onChange: {
            invalidated.withLock { $0 = true }
        }

        #expect(commands.isEmpty)
        store.loadedSessions[sessionId] = SessionState(
            sessionId: sessionId,
            cwd: "/tmp/obs-workspace",
            title: "Slash Command Test",
            updatedAt: "2026-12-10T04:00:00Z",
            timeline: [.agentMessage(id: "a1", text: "streaming chunk")],
            availableCommands: [
                ACPSlashCommand(name: "compact", description: "Compact conversation")
            ]
        )
        #expect(!invalidated.withLock { $0 })

        store.composerText = "/com"
        #expect(store.filteredSlashCommands.map(\.name) == ["compact"])
    }
}
