import Foundation
import Testing
import Translation
@testable import HypergravityKit

@Suite
struct ToolCallTimelineTests {
    @Test func parseToolCallExtractsLocationsAndPreservesOnUpdate() {
        let createJSON = """
        {
          "jsonrpc": "2.0",
          "method": "session/update",
          "params": {
            "sessionId": "s-1",
            "update": {
              "sessionUpdate": "tool_call",
              "toolCallId": "call-1",
              "name": "edit_file",
              "title": "Edit store",
              "kind": "edit",
              "status": "in_progress",
              "locations": [
                {"path": "/repo/Hypergravity/HypergravityStore.swift", "line": 12}
              ]
            }
          }
        }
        """
        guard case .sessionUpdate(_, let createUpdate) = parseACPMessage(from: Data(createJSON.utf8)) else {
            Issue.record("Expected sessionUpdate")
            return
        }

        var state = SessionState(sessionId: "s-1", cwd: "/repo")
        state = applySessionUpdate(createUpdate, to: state)
        if case .toolCall(let created, _) = state.timeline.first {
            #expect(created.locations == ["/repo/Hypergravity/HypergravityStore.swift"])
        } else {
            Issue.record("Expected toolCall item")
        }

        let updateJSON = """
        {
          "jsonrpc": "2.0",
          "method": "session/update",
          "params": {
            "sessionId": "s-1",
            "update": {
              "sessionUpdate": "tool_call_update",
              "toolCallId": "call-1",
              "status": "completed"
            }
          }
        }
        """
        guard case .sessionUpdate(_, let completedUpdate) = parseACPMessage(from: Data(updateJSON.utf8)) else {
            Issue.record("Expected sessionUpdate")
            return
        }

        state = applySessionUpdate(completedUpdate, to: state)
        if case .toolCall(let merged, _) = state.timeline.first {
            #expect(merged.status == .completed)
            #expect(merged.locations == ["/repo/Hypergravity/HypergravityStore.swift"])
        } else {
            Issue.record("Expected merged toolCall item")
        }
    }

    @Test func groupTimelineItemsGroupsConsecutiveToolCalls() {
        let tool1 = ToolCallState(toolCallId: "t1", name: "read", title: "Read A", kind: "read", status: .completed, outputText: nil)
        let tool2 = ToolCallState(toolCallId: "t2", name: "exec", title: "Run test", kind: "execute", status: .completed, outputText: nil)
        let tool3 = ToolCallState(toolCallId: "t3", name: "edit", title: "Edit B", kind: "edit", status: .inProgress, outputText: nil)

        let items: [TimelineItem] = [
            .userMessage(id: "u1", text: "Hi"),
            .toolCall(tool1),
            .toolCall(tool2),
            .agentMessage(id: "a1", text: "Middle"),
            .toolCall(tool3)
        ]

        let grouped = groupTimelineItems(items)
        #expect(grouped == [
            .item(.userMessage(id: "u1", text: "Hi")),
            .toolCallGroup(id: "tool-group-t1", toolCalls: [tool1, tool2]),
            .item(.agentMessage(id: "a1", text: "Middle")),
            .toolCallGroup(id: "tool-group-t3", toolCalls: [tool3])
        ])
    }

    @Test func groupTimelineItemsFiltersThoughtsWhenHidden() {
        let tool1 = ToolCallState(toolCallId: "t1", name: "read", title: "Read A", kind: "read", status: .completed, outputText: nil)
        let tool2 = ToolCallState(toolCallId: "t2", name: "edit", title: "Edit B", kind: "edit", status: .completed, outputText: nil)

        let items: [TimelineItem] = [
            .userMessage(id: "u1", text: "Hi"),
            .agentThought(id: "th1", text: "Planning"),
            .toolCall(tool1),
            .agentThought(id: "th2", text: "Next step"),
            .toolCall(tool2),
            .agentMessage(id: "a1", text: "Done")
        ]

        let hiddenGrouped = groupTimelineItems(items, showThoughts: false)
        #expect(hiddenGrouped == [
            .item(.userMessage(id: "u1", text: "Hi")),
            .toolCallGroup(id: "tool-group-t1", toolCalls: [tool1, tool2]),
            .item(.agentMessage(id: "a1", text: "Done"))
        ])

        let shownGrouped = groupTimelineItems(items, showThoughts: true)
        #expect(shownGrouped == [
            .item(.userMessage(id: "u1", text: "Hi")),
            .item(.agentThought(id: "th1", text: "Planning")),
            .toolCallGroup(id: "tool-group-t1", toolCalls: [tool1]),
            .item(.agentThought(id: "th2", text: "Next step")),
            .toolCallGroup(id: "tool-group-t2", toolCalls: [tool2]),
            .item(.agentMessage(id: "a1", text: "Done"))
        ])
    }

    @Test func groupTimelineItemsHidesOnlyTrailingStreamingAgentMessage() {
        let tool = ToolCallState(toolCallId: "t1", name: "read", title: "Read A", kind: "read", status: .inProgress, outputText: nil)

        // 末尾が agentMessage かつ実行中のときはその 1 件だけ非表示になる
        let streamingItems: [TimelineItem] = [
            .userMessage(id: "u1", text: "Hi"),
            .agentThought(id: "th1", text: "Thinking"),
            .agentMessage(id: "a1", text: "Partial response")
        ]
        #expect(
            groupTimelineItems(streamingItems, showThoughts: true, hideStreamingTrailingAgentMessage: true) == [
                .item(.userMessage(id: "u1", text: "Hi")),
                .item(.agentThought(id: "th1", text: "Thinking"))
            ]
        )
        // 完了時（hideStreamingTrailingAgentMessage == false）はそのまま表示される
        #expect(
            groupTimelineItems(streamingItems, showThoughts: true, hideStreamingTrailingAgentMessage: false) == [
                .item(.userMessage(id: "u1", text: "Hi")),
                .item(.agentThought(id: "th1", text: "Thinking")),
                .item(.agentMessage(id: "a1", text: "Partial response"))
            ]
        )

        // 直後に toolCall や agentThought が届いたら、直前の agentMessage も末尾も両方表示される
        let withTool: [TimelineItem] = streamingItems + [.toolCall(tool)]
        #expect(
            groupTimelineItems(withTool, showThoughts: true, hideStreamingTrailingAgentMessage: true) == [
                .item(.userMessage(id: "u1", text: "Hi")),
                .item(.agentThought(id: "th1", text: "Thinking")),
                .item(.agentMessage(id: "a1", text: "Partial response")),
                .toolCallGroup(id: "tool-group-t1", toolCalls: [tool])
            ]
        )

        // showThoughts == false でもフィルタ前の末尾（agentThought）で判定するため、確定済み agentMessage は隠れない
        let withHiddenTrailingThought: [TimelineItem] = streamingItems + [.agentThought(id: "th2", text: "Next")]
        #expect(
            groupTimelineItems(withHiddenTrailingThought, showThoughts: false, hideStreamingTrailingAgentMessage: true) == [
                .item(.userMessage(id: "u1", text: "Hi")),
                .item(.agentMessage(id: "a1", text: "Partial response"))
            ]
        )
    }

    @Test @MainActor func showThoughtsAndShowFileDiffsDefaultToTrueAndPersist() {
        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = HypergravityStore(userDefaults: defaults)
        #expect(first.showThoughts == true)
        #expect(first.showFileDiffs == true)

        first.showThoughts = false
        first.showFileDiffs = false

        let second = HypergravityStore(userDefaults: defaults)
        #expect(second.showThoughts == false)
        #expect(second.showFileDiffs == false)

        second.showThoughts = true
        second.showFileDiffs = true

        let third = HypergravityStore(userDefaults: defaults)
        #expect(third.showThoughts == true)
        #expect(third.showFileDiffs == true)
    }

    @Test func thoughtSourceLanguageReturnsDetectedLanguageOnlyWhenItDiffersFromTarget() {
        let japanese = Locale.Language(identifier: "ja-JP")
        let english = "I need to inspect the reducer before changing how thought chunks are merged."
        #expect(thoughtSourceLanguage(english, differentFrom: japanese)?.languageCode == "en")
        #expect(thoughtSourceLanguage(english, differentFrom: Locale.Language(identifier: "en-US")) == nil)
        #expect(thoughtSourceLanguage("思考チャンクの結合方法を変える前にリデューサーを確認する。", differentFrom: japanese) == nil)
        #expect(thoughtSourceLanguage("", differentFrom: japanese) == nil)
    }

    @Test func thoughtLinesDropBlankLines() {
        #expect(thoughtLines("**Plan**\n\nFirst step:\n- read\n  \n- edit\n") == ["**Plan**", "First step:", "- read", "- edit"])
        #expect(thoughtLines(" \n\n ") == [])
    }

    @Test func translationSourceSkipsOnlyCodeSpans() {
        let source = translationSource("Open `Store.swift` **now**")
        let skipped = source.runs.filter { $0.translation.skipsTranslation == true }.map { String(source[$0.range].characters) }
        #expect(String(source.characters) == "Open Store.swift now")
        #expect(skipped == ["Store.swift"])
    }

    @Test func translatedThoughtPartsReplacesTranslatedLinesAndDropsTrailingBlankLines() {
        let text = "Planning\n\nReading files\n\n  \n"
        let translated = translatedThoughtParts(text, translations: ["Reading files": AttributedString("ファイルを読む")])
        #expect(translated.title == nil)
        #expect(translated.body.map { String($0.characters) } == "Planning\n\nファイルを読む")

        let original = translatedThoughtParts(text, translations: [:])
        #expect(original.title == nil)
        #expect(original.body.map { String($0.characters) } == "Planning\n\nReading files")
    }

    @Test func translatedThoughtPartsSplitsHeadingAndBodyWithTranslations() {
        let text = "**Checking `foo.swift`**\n\nReading files\n\nSecond paragraph"
        let translations: [String: AttributedString] = [
            "**Checking `foo.swift`**": inlineMarkdown("**`foo.swift` を確認中**"),
            "Reading files": AttributedString("ファイルを読む"),
        ]

        let translated = translatedThoughtParts(text, translations: translations)
        #expect(translated.title.map { String($0.characters) } == "foo.swift を確認中")
        #expect(translated.body.map { String($0.characters) } == "ファイルを読む\n\nSecond paragraph")
        // ヘッダー側で一律のウェイトを当てるため strong emphasis は外し、code は維持する
        let titleRuns = translated.title.map { Array($0.runs) } ?? []
        #expect(titleRuns.allSatisfy { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) != true })
        #expect(titleRuns.contains { $0.inlinePresentationIntent?.contains(.code) == true })

        let original = translatedThoughtParts(text, translations: [:])
        #expect(original.title.map { String($0.characters) } == "Checking foo.swift")
        #expect(original.body.map { String($0.characters) } == "Reading files\n\nSecond paragraph")
        let originalTitleRuns = original.title.map { Array($0.runs) } ?? []
        #expect(originalTitleRuns.contains { $0.inlinePresentationIntent?.contains(.code) == true })
    }

    @Test func translatedThoughtPartsHandlesEdgeCases() {
        // タイトルのみ
        let titleOnly = translatedThoughtParts("\n**Planning**\n  \n", translations: [:])
        #expect(titleOnly.title.map { String($0.characters) } == "Planning")
        #expect(titleOnly.body == nil)

        // 見出しなし
        let bodyOnly = translatedThoughtParts("Just checking files.", translations: [:])
        #expect(bodyOnly.title == nil)
        #expect(bodyOnly.body.map { String($0.characters) } == "Just checking files.")

        // 途中に ** がある行は見出しにしない
        let multipleBold = translatedThoughtParts("**A** and **B**\n\nNext line", translations: [:])
        #expect(multipleBold.title == nil)
        #expect(multipleBold.body.map { String($0.characters) } == "A and B\n\nNext line")

        // 空白のみ
        let empty = translatedThoughtParts(" \n \n ", translations: [:])
        #expect(empty.title == nil)
        #expect(empty.body == nil)
    }

    @Test func normalizingTranslatedInlineCodeStripsCodeIntentFromSurroundingSpaces() {
        var translated = AttributedString("ネイティブ ")
        var codeRun = AttributedString(" .alignmentGuide ")
        codeRun.inlinePresentationIntent = .code
        translated.append(codeRun)
        translated.append(AttributedString("モディファイア"))

        let normalized = translatedThoughtParts("raw", translations: ["raw": translated]).body ?? AttributedString()
        #expect(String(normalized.characters) == "ネイティブ  .alignmentGuide モディファイア")

        let codeTexts = normalized.runs
            .filter { $0.inlinePresentationIntent?.contains(.code) == true }
            .map { String(normalized[$0.range].characters) }
        #expect(codeTexts == [".alignmentGuide"])

        // 空白だけのコードランはそのまま残す
        var spacesOnly = AttributedString(" ")
        spacesOnly.inlinePresentationIntent = .code
        let normalizedSpaces = normalizingTranslatedInlineCode(spacesOnly)
        #expect(normalizedSpaces.runs.first?.inlinePresentationIntent == .code)
    }

    @Test @MainActor func thoughtTranslationCacheSeparatesByTextStrategyAndTargetAndIgnoresEmpty() {
        let cache = ThoughtTranslationCache()
        let text = "Planning\n\nReading files"
        let japanese = Locale.Language(identifier: "ja-JP")
        let french = Locale.Language(identifier: "fr-FR")
        let highFidelityTranslations = ["Planning": AttributedString("計画中")]
        let lowLatencyTranslations = ["Planning": AttributedString("プランニング")]

        #expect(cache.translations(for: text, strategy: .highFidelity, target: japanese) == nil)

        cache.store([:], for: text, strategy: .highFidelity, target: japanese)
        #expect(cache.translations(for: text, strategy: .highFidelity, target: japanese) == nil)

        cache.store(highFidelityTranslations, for: text, strategy: .highFidelity, target: japanese)
        cache.store(lowLatencyTranslations, for: text, strategy: .lowLatency, target: japanese)

        #expect(cache.translations(for: text, strategy: .highFidelity, target: japanese) == highFidelityTranslations)
        #expect(cache.translations(for: text, strategy: .lowLatency, target: japanese) == lowLatencyTranslations)
        #expect(cache.translations(for: text, strategy: .highFidelity, target: french) == nil)
        #expect(cache.translations(for: "Other", strategy: .highFidelity, target: japanese) == nil)
    }

    @Test func thoughtTranslationQueueSerializesSessionsAndDeduplicatesRequests() {
        let english = Locale.Language(identifier: "en-US")
        let french = Locale.Language(identifier: "fr-FR")
        let japanese = Locale.Language(identifier: "ja-JP")

        let en1 = ThoughtTranslationRequest(text: "First", source: english, target: japanese, strategy: .highFidelity)
        let en2 = ThoughtTranslationRequest(text: "Second", source: english, target: japanese, strategy: .highFidelity)
        let fr1 = ThoughtTranslationRequest(text: "Bonjour", source: french, target: japanese, strategy: .highFidelity)

        var queue = ThoughtTranslationQueue()
        #expect(queue.enqueue(en1) == en1.sessionKey)
        // 重複追加やアクティブ中の追加では新しいセッションを開始しない
        #expect(queue.enqueue(en1) == nil)
        #expect(queue.enqueue(fr1) == nil)
        #expect(queue.enqueue(en2) == nil)

        // 実行中キー（en）のリクエストを順に消費し、実行中の重複追加も弾く
        #expect(queue.takeNext(for: en1.sessionKey) == en1)
        #expect(queue.enqueue(en1) == nil)
        #expect(queue.takeNext(for: en1.sessionKey) == en2)
        #expect(queue.takeNext(for: en1.sessionKey) == nil)

        // en セッション終了時に残っている fr セッションへ切り替わる
        #expect(queue.finishSession(for: en1.sessionKey) == fr1.sessionKey)
        #expect(queue.takeNext(for: fr1.sessionKey) == fr1)
        #expect(queue.takeNext(for: fr1.sessionKey) == nil)
        #expect(queue.finishSession(for: fr1.sessionKey) == nil)
        #expect(queue.activeKey == nil)
    }

    @Test func thoughtTranslationQueueDropPendingAndReset() {
        let english = Locale.Language(identifier: "en-US")
        let french = Locale.Language(identifier: "fr-FR")
        let japanese = Locale.Language(identifier: "ja-JP")

        let en1 = ThoughtTranslationRequest(text: "First", source: english, target: japanese, strategy: .highFidelity)
        let en2 = ThoughtTranslationRequest(text: "Second", source: english, target: japanese, strategy: .highFidelity)
        let fr1 = ThoughtTranslationRequest(text: "Bonjour", source: french, target: japanese, strategy: .lowLatency)

        var queue = ThoughtTranslationQueue()
        _ = queue.enqueue(en1)
        _ = queue.enqueue(en2)
        _ = queue.enqueue(fr1)

        _ = queue.takeNext(for: en1.sessionKey)
        queue.dropPending(for: en1.sessionKey)
        #expect(queue.finishSession(for: en1.sessionKey) == fr1.sessionKey)

        queue.reset()
        #expect(queue.pending.isEmpty)
        #expect(queue.activeKey == nil)
        #expect(queue.inFlight == nil)
    }

    @Test func thoughtTranslationQueuePrioritizesNewAndPromotesExistingPendingRequests() {
        let english = Locale.Language(identifier: "en-US")
        let japanese = Locale.Language(identifier: "ja-JP")

        let bg1 = ThoughtTranslationRequest(text: "Background 1", source: english, target: japanese, strategy: .highFidelity)
        let bg2 = ThoughtTranslationRequest(text: "Background 2", source: english, target: japanese, strategy: .highFidelity)
        let bg3 = ThoughtTranslationRequest(text: "Background 3", source: english, target: japanese, strategy: .highFidelity)
        let fg = ThoughtTranslationRequest(text: "Foreground", source: english, target: japanese, strategy: .highFidelity)

        var queue = ThoughtTranslationQueue()
        _ = queue.enqueue(bg1)
        _ = queue.enqueue(bg2)
        _ = queue.enqueue(bg3)

        // 実行中（inFlight）を 1 件取り出したあと、優先リクエストは先頭へ差し込まれる
        #expect(queue.takeNext(for: bg1.sessionKey) == bg1)
        #expect(queue.enqueue(fg, prioritize: true) == nil)
        // 既に待機中のリクエストを優先指定すると先頭へ繰り上がる
        #expect(queue.enqueue(bg3, prioritize: true) == nil)
        // 実行中リクエストへの優先指定は無視される
        #expect(queue.enqueue(bg1, prioritize: true) == nil)

        #expect(queue.takeNext(for: bg1.sessionKey) == bg3)
        #expect(queue.takeNext(for: bg1.sessionKey) == fg)
        #expect(queue.takeNext(for: bg1.sessionKey) == bg2)
        #expect(queue.takeNext(for: bg1.sessionKey) == nil)
    }

    @Test func thoughtTranslationQueueContainsOrPromoteChecksInFlightAndPromotesPending() {
        let english = Locale.Language(identifier: "en-US")
        let japanese = Locale.Language(identifier: "ja-JP")

        let r1 = ThoughtTranslationRequest(text: "One", source: english, target: japanese, strategy: .highFidelity)
        let r2 = ThoughtTranslationRequest(text: "Two", source: english, target: japanese, strategy: .highFidelity)
        let r3 = ThoughtTranslationRequest(text: "Three", source: english, target: japanese, strategy: .highFidelity)

        var queue = ThoughtTranslationQueue()
        _ = queue.enqueue(r1)
        _ = queue.enqueue(r2)
        _ = queue.enqueue(r3)
        _ = queue.takeNext(for: r1.sessionKey)

        // 実行中（inFlight）は検出される
        let foundInFlight = queue.containsOrPromote(text: "One", strategy: .highFidelity, target: japanese, prioritize: true)
        #expect(foundInFlight)
        // 別方式・未登録は false
        let foundDifferentStrategy = queue.containsOrPromote(text: "Two", strategy: .lowLatency, target: japanese, prioritize: true)
        let foundMissing = queue.containsOrPromote(text: "Missing", strategy: .highFidelity, target: japanese, prioritize: true)
        #expect(!foundDifferentStrategy)
        #expect(!foundMissing)
        // 待機中の r3 を prioritize: true で照会すると先頭へ繰り上がる
        let promotedPending = queue.containsOrPromote(text: "Three", strategy: .highFidelity, target: japanese, prioritize: true)
        #expect(promotedPending)
        #expect(queue.takeNext(for: r1.sessionKey) == r3)
        #expect(queue.takeNext(for: r1.sessionKey) == r2)
    }

    @Test func liveThoughtPretranslationTargetsFiltersReplaysAndPrioritizesActiveSession() {
        let now = Date()
        let batch: [ACPEventEnvelope] = [
            // session/load リプレイ（receivedAt == nil）は除外
            ACPEventEnvelope(sequence: 1, event: .sessionUpdate(sessionId: "s-active", update: .agentThoughtChunk("Replayed thought"), receivedAt: nil)),
            // 未ロードセッションは除外
            ACPEventEnvelope(sequence: 2, event: .sessionUpdate(sessionId: "s-unloaded", update: .agentThoughtChunk("Unloaded thought"), receivedAt: now)),
            // 空チャンク・思考以外は除外
            ACPEventEnvelope(sequence: 3, event: .sessionUpdate(sessionId: "s-active", update: .agentThoughtChunk(""), receivedAt: now)),
            ACPEventEnvelope(sequence: 4, event: .sessionUpdate(sessionId: "s-active", update: .agentMessageChunk("Normal message"), receivedAt: now)),
            // 非アクティブセッションのライブ思考は prioritize: false
            ACPEventEnvelope(sequence: 5, event: .sessionUpdate(sessionId: "s-bg", update: .agentThoughtChunk("Background thought"), receivedAt: now)),
            // アクティブセッションのライブ思考は prioritize: true
            ACPEventEnvelope(sequence: 6, event: .sessionUpdate(sessionId: "s-active", update: .agentThoughtChunk("Active thought"), receivedAt: now)),
            // 同一テキストがアクティブでも届いたら重複を増やさず prioritize: true に昇格
            ACPEventEnvelope(sequence: 7, event: .sessionUpdate(sessionId: "s-active", update: .agentThoughtChunk("Background thought"), receivedAt: now)),
        ]

        let targets = liveThoughtPretranslationTargets(
            from: batch,
            loadedSessionIds: ["s-active", "s-bg"],
            activeSessionId: "s-active"
        )
        #expect(targets == [
            ThoughtPretranslationTarget(text: "Background thought", prioritize: true),
            ThoughtPretranslationTarget(text: "Active thought", prioritize: true),
        ])

        let bgOnly = liveThoughtPretranslationTargets(
            from: [
                ACPEventEnvelope(sequence: 8, event: .sessionUpdate(sessionId: "s-bg", update: .agentThoughtChunk("Only background"), receivedAt: now))
            ],
            loadedSessionIds: ["s-active", "s-bg"],
            activeSessionId: "s-active"
        )
        #expect(bgOnly == [
            ThoughtPretranslationTarget(text: "Only background", prioritize: false),
        ])
    }

    @Test @MainActor func thoughtTranslationCoordinatorDefersUntilAttachedAndSkipsCached() {
        let cache = ThoughtTranslationCache()
        let coordinator = ThoughtTranslationCoordinator(cache: cache)
        let english = Locale.Language(identifier: "en-US")
        let japanese = Locale.Language(identifier: "ja-JP")

        let cached = ThoughtTranslationRequest(text: "Cached", source: english, target: japanese, strategy: .highFidelity)
        let uncached = ThoughtTranslationRequest(text: "Uncached", source: english, target: japanese, strategy: .highFidelity)
        cache.store(["Cached": AttributedString("キャッシュ済み")], for: cached.text, strategy: cached.strategy, target: japanese)

        // アタッチ前にキャッシュ済みリクエストを積んでも configuration は立たない
        coordinator.enqueue(cached)
        #expect(coordinator.configuration == nil)

        // アタッチ前に未キャッシュリクエストを積むと、アタッチ後に configuration が立つ
        coordinator.enqueue(uncached)
        #expect(coordinator.configuration == nil)

        coordinator.setAttached(true)
        let firstConfiguration = coordinator.configuration
        #expect(firstConfiguration?.source == english)
        #expect(firstConfiguration?.target == japanese)
        #expect(firstConfiguration?.preferredStrategy == .highFidelity)

        // デタッチすると configuration がクリアされる
        coordinator.setAttached(false)
        #expect(coordinator.configuration == nil)

        // 再アタッチ後に同じ言語ペア・方式を enqueue しても、前回とは version が進んだ設定になる
        coordinator.setAttached(true)
        coordinator.enqueue(uncached)
        #expect(coordinator.configuration != firstConfiguration)
        #expect(coordinator.configuration?.version == 1)
    }

    @Test @MainActor func thoughtTranslationCacheEntryIsolatesUpdatesAndCachesRenderedText() {
        let cache = ThoughtTranslationCache()
        let japanese = Locale.Language(identifier: "ja-JP")
        let entryA = cache.entry(for: "Hello **world**", strategy: .highFidelity, target: japanese)

        nonisolated(unsafe) var didInvalidateEntryA = false
        withObservationTracking {
            _ = entryA.hasTranslations
            _ = entryA.renderedThought(showsOriginal: false)
        } onChange: {
            didInvalidateEntryA = true
        }

        // 別ブロックの翻訳を保存しても entryA の監視は無効化されない
        cache.store(["Other": AttributedString("別ブロック")], for: "Other", strategy: .highFidelity, target: japanese)
        #expect(!didInvalidateEntryA)

        // entryA 自身の翻訳を保存すると無効化され、訳文と原文を切り替えられる
        cache.store(["Hello **world**": AttributedString("こんにちは世界")], for: "Hello **world**", strategy: .highFidelity, target: japanese)
        #expect(didInvalidateEntryA)
        #expect(entryA.hasTranslations)
        #expect(entryA.renderedThought(showsOriginal: false).body.map { String($0.characters) } == "こんにちは世界")
        #expect(entryA.renderedThought(showsOriginal: true).body.map { String($0.characters) } == "Hello world")
    }

    @Test func nextTranslationConfigurationInvalidatesMatchingKeyAndResetsOnChange() {
        let english = Locale.Language(identifier: "en-US")
        let french = Locale.Language(identifier: "fr-FR")
        let japanese = Locale.Language(identifier: "ja-JP")

        let enHigh = ThoughtTranslationSessionKey(source: english, target: japanese, strategy: .highFidelity)
        let enLow = ThoughtTranslationSessionKey(source: english, target: japanese, strategy: .lowLatency)
        let frHigh = ThoughtTranslationSessionKey(source: french, target: japanese, strategy: .highFidelity)

        let first = nextTranslationConfiguration(for: enHigh, previous: nil)
        #expect(first.version == 0)

        let second = nextTranslationConfiguration(for: enHigh, previous: first)
        #expect(second != first)
        #expect(second.version == 1)

        // 方式が変われば新しい Configuration を作る
        let changedStrategy = nextTranslationConfiguration(for: enLow, previous: second)
        #expect(changedStrategy.preferredStrategy == .lowLatency)
        #expect(changedStrategy.version == 0)

        // 言語が変われば新しい Configuration を作る
        let changedLanguage = nextTranslationConfiguration(for: frHigh, previous: changedStrategy)
        #expect(changedLanguage.source == french)
        #expect(changedLanguage.version == 0)
    }

    @Test func summarizeToolCallGroupAggregatesByKindAndPrioritizesActive() {
        let calls = [
            ToolCallState(
                toolCallId: "t1",
                name: "read_file",
                title: "Read 1",
                kind: "read",
                status: .completed,
                locations: ["/repo/A.swift"],
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t2",
                name: "search",
                title: "Search",
                kind: "search",
                status: .completed,
                locations: ["/repo/B.swift"],
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t3",
                name: "edit_file",
                title: "Edit store",
                kind: "edit",
                status: .inProgress,
                locations: ["/repo/HypergravityStore.swift"],
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t4",
                name: "mcp_a",
                title: "MCP A",
                kind: "other",
                status: .completed,
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t5",
                name: "mcp_b",
                title: "MCP B",
                kind: "_custom",
                status: .completed,
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t6",
                name: "run_command",
                title: "xcodebuild",
                kind: "execute",
                status: .completed,
                outputText: nil
            ),
            ToolCallState(
                toolCallId: "t7",
                name: "run_command",
                title: "swift test",
                kind: "execute",
                status: .completed,
                outputText: nil
            )
        ]

        let segments = summarizeToolCallGroup(calls)
        #expect(segments.map(\.text) == [
            "Editing HypergravityStore.swift",
            "Explored 2 files",
            "2 tools",
            "Ran 2 commands"
        ])
        #expect(segments[0].isActive == true)
        #expect(segments[1].isActive == false)
    }

    @Test func toolCallGroupStatusReflectsActiveOrLastToolStatus() {
        func makeCall(id: String, status: ToolCallStatus) -> ToolCallState {
            ToolCallState(
                toolCallId: id,
                name: "run_command",
                title: "Command \(id)",
                kind: "execute",
                status: status,
                outputText: nil
            )
        }

        #expect(toolCallGroupStatus([]) == .completed)
        #expect(toolCallGroupStatus([
            makeCall(id: "t1", status: .failed),
            makeCall(id: "t2", status: .completed),
        ]) == .completed)
        #expect(toolCallGroupStatus([
            makeCall(id: "t1", status: .completed),
            makeCall(id: "t2", status: .failed),
        ]) == .failed)
        #expect(toolCallGroupStatus([
            makeCall(id: "t1", status: .failed),
            makeCall(id: "t2", status: .failed),
        ]) == .failed)
        #expect(toolCallGroupStatus([
            makeCall(id: "t1", status: .inProgress),
            makeCall(id: "t2", status: .failed),
        ]) == .active)
        #expect(toolCallGroupStatus([
            makeCall(id: "t1", status: .failed),
            makeCall(id: "t2", status: .pending),
        ]) == .active)
    }

    @Test func applySessionUpdateRecordsToolCallStartAndCompletionTimes() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(0.3)
        let t2 = t0.addingTimeInterval(0.8)
        var state = SessionState(sessionId: "s-duration", cwd: "/tmp")

        state = applySessionUpdate(
            .toolCall(ToolCallState(
                toolCallId: "t1",
                name: "read_file",
                title: "Read",
                kind: "read",
                status: .inProgress,
                outputText: nil
            )),
            to: state,
            receivedAt: t0
        )
        state = applySessionUpdate(
            .toolCallUpdate(ToolCallState(
                toolCallId: "t1",
                name: "",
                title: "",
                kind: nil,
                status: .completed,
                outputText: "ok"
            )),
            to: state,
            receivedAt: t1
        )
        state = applySessionUpdate(
            .toolCall(ToolCallState(
                toolCallId: "t2",
                name: "run_command",
                title: "Run",
                kind: "execute",
                status: .inProgress,
                outputText: nil
            )),
            to: state,
            receivedAt: t1
        )
        state = applySessionUpdate(
            .toolCallUpdate(ToolCallState(
                toolCallId: "t2",
                name: "",
                title: "",
                kind: nil,
                status: .completed,
                outputText: "done"
            )),
            to: state,
            receivedAt: t2
        )

        let calls: [ToolCallState] = state.timeline.compactMap { item in
            if case .toolCall(let call, _) = item { return call }
            return nil
        }
        #expect(calls.count == 2)
        #expect(calls[0].startedAt == t0)
        #expect(calls[0].completedAt == t1)
        #expect(calls[1].startedAt == t1)
        #expect(calls[1].completedAt == t2)

        let duration = toolCallGroupDuration(calls)
        #expect(duration != nil)
        #expect(abs((duration ?? 0) - 0.8) < 0.0001)

        // リプレイ（receivedAt == nil）では時刻を持たない
        var replayed = SessionState(sessionId: "s-replay", cwd: "/tmp")
        replayed = applySessionUpdate(
            .toolCall(ToolCallState(
                toolCallId: "r1",
                name: "read_file",
                title: "Read",
                kind: "read",
                status: .completed,
                outputText: "ok"
            )),
            to: replayed,
            receivedAt: nil
        )
        let replayedCalls: [ToolCallState] = replayed.timeline.compactMap { item in
            if case .toolCall(let call, _) = item { return call }
            return nil
        }
        #expect(replayedCalls.first?.startedAt == nil)
        #expect(replayedCalls.first?.completedAt == nil)
        #expect(toolCallGroupDuration(replayedCalls) == nil)
    }

    @Test func toolCallDurationHandlesActiveAndBoundaryCases() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let finished = ToolCallState(
            toolCallId: "c1",
            name: "read_file",
            title: "Read",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base,
            completedAt: base.addingTimeInterval(0.4)
        )
        let failed = ToolCallState(
            toolCallId: "c2",
            name: "run_command",
            title: "Run",
            kind: "execute",
            status: .failed,
            outputText: nil,
            startedAt: base.addingTimeInterval(0.1),
            completedAt: base.addingTimeInterval(0.9)
        )
        let running = ToolCallState(
            toolCallId: "c3",
            name: "run_command",
            title: "Running",
            kind: "execute",
            status: .inProgress,
            outputText: nil,
            startedAt: base,
            completedAt: base.addingTimeInterval(1.0)
        )
        let instant = ToolCallState(
            toolCallId: "c4",
            name: "read_file",
            title: "Instant",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base,
            completedAt: base
        )
        let replayed = ToolCallState(
            toolCallId: "c5",
            name: "read_file",
            title: "Replayed",
            kind: "read",
            status: .completed,
            outputText: nil
        )

        #expect(abs((toolCallDuration(finished) ?? 0) - 0.4) < 0.0001)
        #expect(abs((toolCallDuration(failed) ?? 0) - 0.8) < 0.0001)
        #expect(toolCallDuration(running) == nil)
        #expect(toolCallDuration(instant) == nil)
        #expect(toolCallDuration(replayed) == nil)
    }

    @Test func toolCallGroupDurationHandlesActiveAndBoundaryCases() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let finished = ToolCallState(
            toolCallId: "c1",
            name: "read_file",
            title: "Read",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base,
            completedAt: base.addingTimeInterval(0.4)
        )
        let failed = ToolCallState(
            toolCallId: "c2",
            name: "run_command",
            title: "Run",
            kind: "execute",
            status: .failed,
            outputText: nil,
            startedAt: base.addingTimeInterval(0.1),
            completedAt: base.addingTimeInterval(0.9)
        )
        let running = ToolCallState(
            toolCallId: "c3",
            name: "run_command",
            title: "Running",
            kind: "execute",
            status: .inProgress,
            outputText: nil,
            startedAt: base.addingTimeInterval(0.9),
            completedAt: nil
        )
        let instant = ToolCallState(
            toolCallId: "c4",
            name: "read_file",
            title: "Instant",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base,
            completedAt: base
        )

        #expect(toolCallGroupDuration([]) == nil)
        #expect(toolCallGroupDuration([finished, running]) == nil)
        #expect(toolCallGroupDuration([instant]) == nil)
        let duration = toolCallGroupDuration([finished, failed])
        #expect(duration != nil)
        #expect(abs((duration ?? 0) - 0.9) < 0.0001)
    }

    @Test func toolCallGroupRowsInsertsThinkingBetweenNonOverlappingTurns() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let command = ToolCallState(
            toolCallId: "t1",
            name: "run_command",
            title: "git status",
            kind: "execute",
            status: .completed,
            outputText: nil,
            startedAt: base,
            completedAt: base.addingTimeInterval(0.4)
        )
        let read1 = ToolCallState(
            toolCallId: "t2",
            name: "read_file",
            title: "package.json",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base.addingTimeInterval(4.8),
            completedAt: base.addingTimeInterval(4.8)
        )
        let read2 = ToolCallState(
            toolCallId: "t3",
            name: "read_file",
            title: "regionXpLookup.test.ts",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base.addingTimeInterval(4.8),
            completedAt: base.addingTimeInterval(4.8)
        )

        let rows = toolCallGroupRows([command, read1, read2])
        #expect(rows.count == 4)
        #expect(rows[0] == .toolCall(command))
        if case .thinking(let id, let duration) = rows[1] {
            #expect(id == "thinking-t2")
            #expect(abs(duration - 4.4) < 0.0001)
        } else {
            Issue.record("Expected thinking row between command and read1")
        }
        #expect(rows[2] == .toolCall(read1))
        #expect(rows[3] == .toolCall(read2))
    }

    @Test func toolCallGroupRowsSkipsThinkingForTinyGapsOverlapsActiveAndReplayedCalls() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let first = ToolCallState(
            toolCallId: "g1",
            name: "read_file",
            title: "A",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base,
            completedAt: base.addingTimeInterval(2.0)
        )
        let overlapping = ToolCallState(
            toolCallId: "g2",
            name: "read_file",
            title: "B",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base.addingTimeInterval(0.5),
            completedAt: base.addingTimeInterval(0.8)
        )
        let tinyGap = ToolCallState(
            toolCallId: "g3",
            name: "read_file",
            title: "C",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base.addingTimeInterval(2.05),
            completedAt: base.addingTimeInterval(2.1)
        )
        let runningAfterGap = ToolCallState(
            toolCallId: "g4",
            name: "run_command",
            title: "D",
            kind: "execute",
            status: .inProgress,
            outputText: nil,
            startedAt: base.addingTimeInterval(3.6),
            completedAt: nil
        )
        let whileRunning = ToolCallState(
            toolCallId: "g5",
            name: "read_file",
            title: "E",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base.addingTimeInterval(5.0),
            completedAt: base.addingTimeInterval(5.1)
        )

        let rows = toolCallGroupRows([first, overlapping, tinyGap, runningAfterGap, whileRunning])
        #expect(rows.count == 6)
        #expect(rows[0] == .toolCall(first))
        #expect(rows[1] == .toolCall(overlapping))
        #expect(rows[2] == .toolCall(tinyGap))
        if case .thinking(_, let duration) = rows[3] {
            #expect(abs(duration - 1.5) < 0.0001)
        } else {
            Issue.record("Expected thinking row before runningAfterGap")
        }
        #expect(rows[4] == .toolCall(runningAfterGap))
        #expect(rows[5] == .toolCall(whileRunning))

        let replayed1 = ToolCallState(toolCallId: "r1", name: "read_file", title: "R1", kind: "read", status: .completed, outputText: nil)
        let replayed2 = ToolCallState(toolCallId: "r2", name: "read_file", title: "R2", kind: "read", status: .completed, outputText: nil)
        #expect(toolCallGroupRows([replayed1, replayed2]) == [.toolCall(replayed1), .toolCall(replayed2)])
    }

    @Test func formatToolCallDurationFormatsSecondsMinutesAndHours() {
        #expect(formatToolCallDuration(-1.0) == "0.0s")
        #expect(formatToolCallDuration(0.04) == "0.0s")
        #expect(formatToolCallDuration(0.05) == "0.1s")
        #expect(formatToolCallDuration(0.8) == "0.8s")
        #expect(formatToolCallDuration(12.34) == "12.3s")
        #expect(formatToolCallDuration(59.94) == "59.9s")
        #expect(formatToolCallDuration(59.96) == "1m")
        #expect(formatToolCallDuration(60.0) == "1m")
        #expect(formatToolCallDuration(85.2) == "1m 25s")
        #expect(formatToolCallDuration(3600.0) == "1h")
        #expect(formatToolCallDuration(3725.0) == "1h 2m")
    }

    @Test func formatLiveDurationUsesTenthsUnderTenSecondsAndWholeSecondsAfter() {
        #expect(formatLiveDuration(-1.0) == "0.0s")
        #expect(formatLiveDuration(0.05) == "0.1s")
        #expect(formatLiveDuration(9.94) == "9.9s")
        #expect(formatLiveDuration(9.96) == "10s")
        #expect(formatLiveDuration(10.0) == "10s")
        #expect(formatLiveDuration(12.4) == "12s")
        #expect(formatLiveDuration(59.4) == "59s")
        #expect(formatLiveDuration(60.0) == "1m")
        #expect(formatLiveDuration(85.2) == "1m 25s")
        #expect(formatLiveDuration(3725.0) == "1h 2m")
    }

    @Test func nextLiveDurationTickDateSwitchesFromTenthsToWholeSecondsAtTenSeconds() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        let t0 = nextLiveDurationTickDate(after: start.addingTimeInterval(-0.5), startDate: start)
        #expect(abs(t0.timeIntervalSince(start)) < 1e-6)

        let t1 = nextLiveDurationTickDate(after: start, startDate: start)
        #expect(abs(t1.timeIntervalSince(start) - 0.1) < 1e-6)

        let t2 = nextLiveDurationTickDate(after: start.addingTimeInterval(9.85), startDate: start)
        #expect(abs(t2.timeIntervalSince(start) - 9.9) < 1e-6)

        let t3 = nextLiveDurationTickDate(after: start.addingTimeInterval(9.9), startDate: start)
        #expect(abs(t3.timeIntervalSince(start) - 10.0) < 1e-6)

        let t4 = nextLiveDurationTickDate(after: start.addingTimeInterval(10.0), startDate: start)
        #expect(abs(t4.timeIntervalSince(start) - 11.0) < 1e-6)

        let t5 = nextLiveDurationTickDate(after: start.addingTimeInterval(10.4), startDate: start)
        #expect(abs(t5.timeIntervalSince(start) - 11.0) < 1e-6)

        let lowFreq = nextLiveDurationTickDate(
            after: start.addingTimeInterval(0.2),
            startDate: start,
            lowFrequency: true
        )
        #expect(abs(lowFreq.timeIntervalSince(start) - 1.0) < 1e-6)
    }

    @Test func toolCallGroupStartDateReturnsEarliestStartedAt() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let finished = ToolCallState(
            toolCallId: "live-1",
            name: "read_file",
            title: "Read",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: base,
            completedAt: base.addingTimeInterval(0.4)
        )
        let running = ToolCallState(
            toolCallId: "live-2",
            name: "run_command",
            title: "Running",
            kind: "execute",
            status: .inProgress,
            outputText: nil,
            startedAt: base.addingTimeInterval(0.5),
            completedAt: nil
        )
        let replayedRunning = ToolCallState(
            toolCallId: "live-3",
            name: "run_command",
            title: "Replayed",
            kind: "execute",
            status: .inProgress,
            outputText: nil,
            startedAt: nil,
            completedAt: nil
        )

        #expect(toolCallGroupStartDate([]) == nil)
        #expect(toolCallGroupStartDate([replayedRunning]) == nil)
        #expect(toolCallGroupStartDate([running, finished]) == base)
        #expect(toolCallGroupStartDate([replayedRunning, running]) == base.addingTimeInterval(0.5))
    }

    @Test func thinkingStartedAtDerivesCurrentPhaseStart() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let tPrompt = base
        let tThought1 = base.addingTimeInterval(1.0)
        let tToolStart = base.addingTimeInterval(2.0)
        let tToolEndLate = base.addingTimeInterval(10.0)
        let tToolEndEarly = base.addingTimeInterval(6.0)
        let tThought2 = base.addingTimeInterval(11.0)

        let idleSession = SessionState(
            sessionId: "s-idle",
            cwd: "/tmp",
            timeline: [.userMessage(id: "u1", text: "Hi", timestamp: tPrompt)],
            isRunning: false
        )
        #expect(thinkingStartedAt(for: idleSession) == nil)

        // プロンプト送信直後〜最初の思考チャンク群は送信時刻を基準にする
        let initialThinking = SessionState(
            sessionId: "s-1",
            cwd: "/tmp",
            timeline: [
                .userMessage(id: "u1", text: "Hi", timestamp: tPrompt),
                .agentThought(id: "th1", text: "Thinking", timestamp: tThought1),
                .plan(id: "p1", entries: [PlanEntry(id: "e1", content: "Step 1", status: "in_progress")], timestamp: tThought1)
            ],
            isRunning: true
        )
        #expect(thinkingStartedAt(for: initialThinking) == tPrompt)

        // 複数ツール完了後は、並列順序に関わらず最も遅い完了時刻を基準にし、後続の思考チャンクでも維持する
        let slowTool = ToolCallState(
            toolCallId: "t-slow",
            name: "run_command",
            title: "Slow",
            kind: "execute",
            status: .completed,
            outputText: nil,
            startedAt: tToolStart,
            completedAt: tToolEndLate
        )
        let fastTool = ToolCallState(
            toolCallId: "t-fast",
            name: "read_file",
            title: "Fast",
            kind: "read",
            status: .completed,
            outputText: nil,
            startedAt: tToolStart,
            completedAt: tToolEndEarly
        )
        let postToolThinking = SessionState(
            sessionId: "s-2",
            cwd: "/tmp",
            timeline: [
                .userMessage(id: "u1", text: "Hi", timestamp: tPrompt),
                .toolCall(slowTool, timestamp: tToolStart),
                .toolCall(fastTool, timestamp: tToolStart),
                .agentThought(id: "th2", text: "Next step", timestamp: tThought2)
            ],
            isRunning: true
        )
        #expect(thinkingStartedAt(for: postToolThinking) == tToolEndLate)

        // 実行中ツールが含まれるときはそのツール群の開始時刻
        let runningTool = ToolCallState(
            toolCallId: "t-run",
            name: "run_command",
            title: "Run",
            kind: "execute",
            status: .inProgress,
            outputText: nil,
            startedAt: tToolStart.addingTimeInterval(1.0),
            completedAt: nil
        )
        let duringTool = SessionState(
            sessionId: "s-3",
            cwd: "/tmp",
            timeline: [
                .userMessage(id: "u1", text: "Hi", timestamp: tPrompt),
                .toolCall(fastTool, timestamp: tToolStart),
                .toolCall(runningTool, timestamp: tToolStart.addingTimeInterval(1.0))
            ],
            isRunning: true
        )
        #expect(thinkingStartedAt(for: duringTool) == tToolStart)

        // タイムラインにタイムスタンプがない場合は activePrompt.sentAt にフォールバックする
        let fallbackSession = SessionState(
            sessionId: "s-4",
            cwd: "/tmp",
            timeline: [.userMessage(id: "u1", text: "Hi", timestamp: nil)],
            responseMetrics: SessionResponseMetrics(activePrompt: ActivePromptMetrics(sentAt: tPrompt)),
            isRunning: true
        )
        #expect(thinkingStartedAt(for: fallbackSession) == tPrompt)
    }
}
