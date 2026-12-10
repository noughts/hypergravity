import AppKit
import Foundation
import Testing
@testable import HypergravityKit

@Suite
struct LiveAgyAndEnvironmentTests {
    @Test func mergeSearchPathsPreservesLoginShellOrderAndIncludesMacPortsFallback() {
        let merged = mergeSearchPaths(
            loginShellPath: "/opt/local/bin:/Users/test/.cargo/bin:/usr/bin",
            currentPath: "/usr/bin:/custom/bin",
            homeDirectory: "/Users/test"
        )
        #expect(merged == "/opt/local/bin:/Users/test/.cargo/bin:/usr/bin:/custom/bin:/Users/test/.local/bin:/opt/homebrew/bin:/usr/local/bin:/bin")

        let fallbackOnly = mergeSearchPaths(
            loginShellPath: nil,
            currentPath: nil,
            homeDirectory: "/Users/test"
        )
        #expect(fallbackOnly == "/Users/test/.local/bin:/opt/homebrew/bin:/opt/local/bin:/usr/local/bin:/usr/bin:/bin")
    }

    @Test func parseMarkedNullSeparatedEnvironmentIgnoresNoiseAndPreservesSpecialValues() {
        let marker = "__HYPERGRAVITY_ENV__"
        var data = Data("welcome banner\n\(marker)".utf8)
        data.append(Data("PATH=/opt/local/bin:/usr/bin".utf8))
        data.append(0x00)
        data.append(Data("GEMINI_API_KEY=abc=def==123".utf8))
        data.append(0x00)
        data.append(Data("MULTILINE=line1\nline2".utf8))
        data.append(0x00)
        data.append(Data("EMPTY_VALUE=".utf8))
        data.append(0x00)
        data.append(Data("MALFORMED_WITHOUT_EQUALS".utf8))
        data.append(0x00)
        data.append(Data("\(marker)\ntrailing\n".utf8))

        let parsed = parseMarkedNullSeparatedEnvironment(data, marker: marker)
        #expect(parsed == [
            "PATH": "/opt/local/bin:/usr/bin",
            "GEMINI_API_KEY": "abc=def==123",
            "MULTILINE": "line1\nline2",
            "EMPTY_VALUE": ""
        ])

        #expect(parseMarkedNullSeparatedEnvironment(Data("no markers here".utf8), marker: marker) == nil)
        #expect(parseMarkedNullSeparatedEnvironment(Data("\(marker)\(marker)".utf8), marker: marker) == nil)
    }

    @Test func mergeShellEnvironmentSupplementsMissingKeysAndMergesPath() {
        let merged = mergeShellEnvironment(
            current: [
                "HOME": "/Users/test",
                "PATH": "/usr/bin:/custom/bin",
                "EXISTING": "from-current"
            ],
            shell: [
                "PATH": "/opt/local/bin:/usr/bin",
                "GEMINI_API_KEY": "secret-from-shell",
                "EXISTING": "from-shell",
                "SHLVL": "2",
                "_": "/usr/bin/env",
                "PWD": "/Users/test",
                "OLDPWD": "/"
            ],
            homeDirectory: "/Users/test"
        )

        #expect(merged["HOME"] == "/Users/test")
        #expect(merged["GEMINI_API_KEY"] == "secret-from-shell")
        #expect(merged["EXISTING"] == "from-current")
        #expect(merged["SHLVL"] == nil)
        #expect(merged["_"] == nil)
        #expect(merged["PWD"] == nil)
        #expect(merged["OLDPWD"] == nil)
        #expect(merged["PATH"] == "/opt/local/bin:/usr/bin:/custom/bin:/Users/test/.local/bin:/opt/homebrew/bin:/usr/local/bin:/bin")

        let withoutShell = mergeShellEnvironment(
            current: ["HOME": "/Users/test"],
            shell: nil,
            homeDirectory: "/Users/test"
        )
        #expect(withoutShell["HOME"] == "/Users/test")
        #expect(withoutShell["PATH"] == "/Users/test/.local/bin:/opt/homebrew/bin:/opt/local/bin:/usr/local/bin:/usr/bin:/bin")
    }

    @Test func resolveShellEnvironmentReturnsNonEmptyPath() async {
        let env = await resolveShellEnvironment(shell: "/bin/zsh")
        #expect(env != nil)
        #expect(env?["PATH"]?.contains("/usr/bin") == true)
    }

    @Test func isAuthenticationRequiredErrorMatchesOnlyACPAuthRequiredCode() {
        #expect(isAuthenticationRequiredError(ACPClientError.rpcError(ACPRPCError(code: -32000, message: "Authentication required"))) == true)
        #expect(isAuthenticationRequiredError(ACPClientError.rpcError(ACPRPCError(code: -32002, message: "Not found"))) == false)
        #expect(isAuthenticationRequiredError(ACPClientError.processNotRunning) == false)
    }

    @Test(.enabled(if: liveAgyTestsEnabled), .timeLimit(.minutes(1)))
    func acpProcessClientEndToEndRoundTrip() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let agyPath = resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) else {
            return
        }

        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 16,
            pixelsHigh: 16,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 16 * 4,
            bitsPerPixel: 32
        ))
        if let ptr = bitmap.bitmapData {
            for i in 0..<(16 * 16) {
                ptr[i * 4 + 0] = 255
                ptr[i * 4 + 1] = 0
                ptr[i * 4 + 2] = 0
                ptr[i * 4 + 3] = 255
            }
        }
        let pngData = try #require(bitmap.representation(using: .png, properties: [:]))
        let redImage = ACPImageContent(data: pngData, mimeType: "image/png", filename: "red.png")

        let client = ACPProcessClient(executablePath: agyPath, arguments: agyACPArguments(skipPermissions: false))
        try await client.start()

        let initResult = try await client.initialize()
        #expect(!initResult.serverName.isEmpty)
        #expect(initResult.promptCapabilities.image == true)

        let created = try await client.newSession(cwd: "/tmp")
        #expect(!created.sessionId.isEmpty)
        #expect(!created.configOptions.isEmpty)

        let collectorTask = Task<(String, Bool), Never> {
            var collected = ""
            var sawTimestamp = false
            for await envelope in client.events {
                switch envelope.event {
                case .sessionUpdate(let sid, let update, let receivedAt):
                    if sid == created.sessionId,
                       case .agentMessageChunk(let chunk) = update {
                        collected += chunk
                        if receivedAt != nil {
                            sawTimestamp = true
                        }
                    }
                case .permissionRequest(let req):
                    if let option = req.options.first {
                        try? await client.respondToPermission(requestID: req.requestID, optionId: option.optionId)
                    }
                case .elicitationRequest(let req):
                    try? await client.respondToElicitation(requestID: req.requestID, response: .decline)
                case .terminated:
                    break
                }
            }
            return (collected, sawTimestamp)
        }

        try await client.sendPrompt(sessionId: created.sessionId, text: "Reply with just the single word: pong")
        try await client.sendPrompt(
            sessionId: created.sessionId,
            text: "What color is this image? Reply in one English word.",
            images: [redImage]
        )
        await client.stop()
        let (collectedText, sawTimestamp) = await collectorTask.value

        #expect(collectedText.lowercased().contains("pong"))
        #expect(collectedText.lowercased().contains("red"))
        #expect(sawTimestamp == true)

        try await client.deleteConversation(sessionId: created.sessionId)
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func loadSessionRestoresConfigOptionsAfterReconnect() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        // 1. thought_level=low でセッションを作り、プロンプトを 1 回送ってから切断する（アプリ終了相当）
        let first = HypergravityStore()
        await first.connect()
        guard case .ready = first.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }
        first.startNewSessionDraft()
        first.setConfigOption(configId: "thought_level", value: "low")
        guard let sessionId = await first.createNewSession(cwd: "/tmp") else {
            Issue.record("Expected session to be created")
            return
        }
        first.composerText = "reply with just OK"
        first.sendCurrentPrompt()
        let isTurnFinished = {
            let session = first.loadedSessions[sessionId]
            let hasReply = session?.timeline.contains { if case .agentMessage = $0 { true } else { false } } ?? false
            return hasReply && session?.isRunning == false
        }
        var waited = 0
        while !isTurnFinished() && waited < 600 {
            try await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        first.disconnect()

        // 2. 新しいプロセスで再接続し、同じセッションを開く（アプリ再起動相当）
        let second = HypergravityStore()
        defer { second.disconnect() }
        await second.connect()
        await second.refreshSessions()
        guard let summary = second.sessions.first(where: { $0.sessionId == sessionId }) else {
            Issue.record("Expected session to be listed after reconnect")
            return
        }
        if second.loadedSessions[sessionId] == nil {
            await second.selectSession(summary)
        }
        let values = configValues(of: second.loadedSessions[sessionId]?.configOptions ?? [])
        #expect(values["thought_level"] == "low")

        await second.deleteSession(summary)
    }

    @Test func reconcileSessionSummariesPrependsUnlistedCreatedSessionsAndPromotesListedOnes() {
        let existing = ACPSessionSummary(
            sessionId: "existing-1",
            cwd: "/repo/a",
            title: "Existing",
            updatedAt: "2026-12-09T10:00:00Z"
        )
        let loadedPendingNewer = SessionState(sessionId: "new-2", cwd: "/repo/c", title: "New Conversation")
        let loadedPendingOlder = SessionState(sessionId: "new-1", cwd: "/repo/b", title: "Draft Title")
        let loadedRemovedExternally = SessionState(sessionId: "gone-1", cwd: "/repo/d", title: "Removed Elsewhere")
        let loadedSessions: [String: SessionState] = [
            loadedPendingNewer.sessionId: loadedPendingNewer,
            loadedPendingOlder.sessionId: loadedPendingOlder,
            loadedRemovedExternally.sessionId: loadedRemovedExternally
        ]

        // まだ session/list に載っていない新規セッションだけ先頭に並び、pending でない未掲載セッションは残らない
        let beforeListed = reconcileSessionSummaries(
            listed: [existing],
            pendingIds: ["new-2", "new-1", "new-2"],
            loadedSessions: loadedSessions,
            deletedIds: []
        )
        #expect(beforeListed.sessions.map(\.sessionId) == ["new-2", "new-1", "existing-1"])
        #expect(beforeListed.sessions[0].cwd == "/repo/c")
        #expect(beforeListed.sessions[1].title == "Draft Title")
        #expect(beforeListed.remainingPendingIds == ["new-2", "new-1"])

        // ACP の session/list に載ったセッションは ACP 側の情報を採用し、pending から卒業する
        let promoted = ACPSessionSummary(
            sessionId: "new-1",
            cwd: "/repo/b",
            title: "Server Title",
            updatedAt: "2026-12-09T11:00:00Z"
        )
        let afterListed = reconcileSessionSummaries(
            listed: [promoted, existing],
            pendingIds: beforeListed.remainingPendingIds,
            loadedSessions: loadedSessions,
            deletedIds: []
        )
        #expect(afterListed.sessions.map(\.sessionId) == ["new-2", "new-1", "existing-1"])
        #expect(afterListed.sessions[1] == promoted)
        #expect(afterListed.remainingPendingIds == ["new-2"])

        // 削除済みセッションは listed からも pending からも除外される
        let afterDelete = reconcileSessionSummaries(
            listed: [promoted, existing],
            pendingIds: ["new-2", "new-1"],
            loadedSessions: loadedSessions,
            deletedIds: ["new-2", "new-1"]
        )
        #expect(afterDelete.sessions.map(\.sessionId) == ["existing-1"])
        #expect(afterDelete.remainingPendingIds.isEmpty)
    }

    @Test func applySessionInfoUpdateToSummariesUpdatesExistingOrPrependsLoadedSession() {
        let existing = ACPSessionSummary(
            sessionId: "s-1",
            cwd: "/repo/a",
            title: "New Conversation",
            updatedAt: "2026-12-09T10:00:00Z"
        )
        let updatedExisting = applySessionInfoUpdateToSummaries(
            sessionId: "s-1",
            title: "Generated Title",
            to: [existing],
            loadedSession: nil,
            deletedIds: []
        )
        #expect(updatedExisting == [
            ACPSessionSummary(
                sessionId: "s-1",
                cwd: "/repo/a",
                title: "Generated Title",
                updatedAt: "2026-12-09T10:00:00Z"
            )
        ])

        // 一覧にまだ無い loadedSession は先頭に追加される
        let loaded = SessionState(sessionId: "s-2", cwd: "/repo/b", title: "New Conversation")
        let prepended = applySessionInfoUpdateToSummaries(
            sessionId: "s-2",
            title: "Fresh Title",
            to: [existing],
            loadedSession: loaded,
            deletedIds: []
        )
        #expect(prepended.map(\.sessionId) == ["s-2", "s-1"])
        #expect(prepended[0].title == "Fresh Title")
        #expect(prepended[0].cwd == "/repo/b")

        // 空タイトルや削除済みセッションは無視される
        #expect(
            applySessionInfoUpdateToSummaries(
                sessionId: "s-1",
                title: "   ",
                to: [existing],
                loadedSession: nil,
                deletedIds: []
            ) == [existing]
        )
        #expect(
            applySessionInfoUpdateToSummaries(
                sessionId: "s-2",
                title: "Ignored",
                to: [existing],
                loadedSession: loaded,
                deletedIds: ["s-2"]
            ) == [existing]
        )
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func newlyCreatedSessionAppearsInSessionListImmediatelyAndSurvivesRefresh() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        defer { store.disconnect() }
        await store.connect()
        guard case .ready = store.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }

        store.startNewSessionDraft()
        guard let sessionId = await store.createNewSession(cwd: "/tmp") else {
            Issue.record("Expected session to be created")
            return
        }

        // session/new 直後（プロンプト送信前）でも一覧の先頭に表示される
        #expect(store.sessions.first?.sessionId == sessionId)
        #expect(store.sessions.first?.cwd == "/tmp")

        // refreshSessions を呼んでも一覧から消えない
        await store.refreshSessions()
        #expect(store.sessions.first?.sessionId == sessionId)
        #expect(store.sessions.filter { $0.sessionId == sessionId }.count == 1)

        // 1 ターン実行後は重複せずに ACP 側のタイトルで一覧に表示される
        store.composerText = "reply with just OK"
        store.sendCurrentPrompt()
        let isTurnFinished = {
            let session = store.loadedSessions[sessionId]
            let hasReply = session?.timeline.contains { if case .agentMessage = $0 { true } else { false } } ?? false
            return hasReply && session?.isRunning == false
        }
        var waited = 0
        while !isTurnFinished() && waited < 600 {
            try await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        await store.refreshSessions()
        let matching = store.sessions.filter { $0.sessionId == sessionId }
        #expect(matching.count == 1)
        if let summary = matching.first {
            #expect(!summary.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            await store.deleteSession(summary)
        } else {
            await store.deleteSession(ACPSessionSummary(sessionId: sessionId, cwd: "/tmp", title: "", updatedAt: nil))
        }
        #expect(!store.sessions.contains { $0.sessionId == sessionId })
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func deletedSessionStaysOutOfSessionListAfterRefresh() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        let store = HypergravityStore()
        defer { store.disconnect() }
        await store.connect()
        guard case .ready = store.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }
        store.startNewSessionDraft()
        guard let sessionId = await store.createNewSession(cwd: "/tmp") else {
            Issue.record("Expected session to be created")
            return
        }
        // タイトル付きで session/list に載るよう、1 ターン実行する
        store.composerText = "reply with just OK"
        store.sendCurrentPrompt()
        let isTurnFinished = {
            let session = store.loadedSessions[sessionId]
            let hasReply = session?.timeline.contains { if case .agentMessage = $0 { true } else { false } } ?? false
            return hasReply && session?.isRunning == false
        }
        var waited = 0
        while !isTurnFinished() && waited < 600 {
            try await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        await store.refreshSessions()
        guard let summary = store.sessions.first(where: { $0.sessionId == sessionId }) else {
            Issue.record("Expected session to be listed")
            return
        }

        await store.deleteSession(summary)
        await store.refreshSessions()

        #expect(!store.sessions.contains { $0.sessionId == sessionId })
        #expect(store.loadedSessions[sessionId] == nil)
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func newSessionAppliesDraftConfigOptionsIncludingInheritedAndModelDependentValues() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        defer { store.disconnect() }

        await store.connect()
        guard case .ready = store.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }

        var createdSessionIds: [String] = []
        defer {
            let ids = createdSessionIds
            if !ids.isEmpty, let agyPath = resolveAgyExecutablePath(
                environment: env,
                homeDirectory: home,
                isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
            ) {
                let cleanupClient = ACPProcessClient(executablePath: agyPath, arguments: agyACPArguments(skipPermissions: false))
                Task {
                    for sid in ids {
                        try? await cleanupClient.deleteConversation(sessionId: sid)
                    }
                }
            }
        }

        // 1. Start a new draft, explicitly override model and mode, and create session.
        store.startNewSessionDraft()
        store.setConfigOption(configId: "model", value: "gemini-4-neon")
        store.setConfigOption(configId: "mode", value: "auto")
        await store.createNewSession(cwd: "/tmp")

        guard let firstSession = store.activeSession else {
            Issue.record("Expected firstSession to be created")
            return
        }
        createdSessionIds.append(firstSession.sessionId)

        let firstValues = Dictionary(uniqueKeysWithValues: firstSession.configOptions.map { ($0.id, $0.currentValue) })
        #expect(firstValues["model"] == "gemini-4-neon")
        #expect(firstValues["mode"] == "auto")

        // 2. Start another draft (inherits model=gemini-4-neon, mode=auto visually without touching them),
        //    only change thought_level to model-dependent "xhigh", and create session.
        store.startNewSessionDraft()
        store.setConfigOption(configId: "thought_level", value: "xhigh")
        await store.createNewSession(cwd: "/tmp")

        guard let secondSession = store.activeSession else {
            Issue.record("Expected secondSession to be created")
            return
        }
        createdSessionIds.append(secondSession.sessionId)

        let secondValues = Dictionary(uniqueKeysWithValues: secondSession.configOptions.map { ($0.id, $0.currentValue) })
        #expect(secondValues["model"] == "gemini-4-neon")
        #expect(secondValues["thought_level"] == "xhigh")
        #expect(secondValues["mode"] == "auto")

        // Clean up synchronously before test returns
        for sid in createdSessionIds {
            if let summary = store.sessions.first(where: { $0.sessionId == sid }) {
                await store.deleteSession(summary)
            } else {
                let dummy = ACPSessionSummary(sessionId: sid, cwd: "/tmp", title: "", updatedAt: nil)
                await store.deleteSession(dummy)
            }
        }
        createdSessionIds.removeAll()
    }
}
