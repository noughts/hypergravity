import Foundation
import Testing
@testable import HypergravityKit

struct ReplySuggestionTests {
    @Test
    func returnsNilWhileRunning() {
        let timeline: [TimelineItem] = [
            .userMessage(id: "u1", text: "テストを書いて"),
            .agentMessage(id: "a1", text: "テストを追加しました。実行しますか？"),
        ]
        #expect(replySuggestionSource(in: timeline, isRunning: true) == nil)
    }

    @Test
    func returnsNilWhenNoAgentReplyAfterLatestUserMessage() {
        let timeline: [TimelineItem] = [
            .userMessage(id: "u1", text: "最初の質問"),
            .agentMessage(id: "a1", text: "回答です"),
            .userMessage(id: "u2", text: "次の質問"),
            .error(id: "e1", text: "接続エラー"),
        ]
        #expect(replySuggestionSource(in: timeline, isRunning: false) == nil)
    }

    @Test
    func extractsLatestNonEmptyAgentMessageAndPreviousUserMessage() {
        let timeline: [TimelineItem] = [
            .userMessage(id: "u1", text: "変更をレビューして"),
            .agentThought(id: "t1", text: "Thinking..."),
            .agentMessage(id: "a1", text: "  問題ありません。PR を作成しますか？  "),
            .agentMessage(id: "a2", text: "   \n  "),
            .plan(id: "p1", entries: []),
        ]

        let source = replySuggestionSource(in: timeline, isRunning: false)
        #expect(
            source == ReplySuggestionSource(
                messageId: "a1",
                agentMessage: "問題ありません。PR を作成しますか？",
                previousUserMessage: "変更をレビューして"
            )
        )
    }

    @Test
    func extractsAgentMessageWithoutPreviousUserMessage() {
        let timeline: [TimelineItem] = [
            .agentMessage(id: "a1", text: "準備ができました。何から始めますか？"),
        ]

        let source = replySuggestionSource(in: timeline, isRunning: false)
        #expect(
            source == ReplySuggestionSource(
                messageId: "a1",
                agentMessage: "準備ができました。何から始めますか？",
                previousUserMessage: nil
            )
        )
    }

    @Test
    func truncatesPreservingHeadOrTail() {
        #expect(truncatedForReplySuggestion("abcdef", maxCharacters: 10, keepTail: true) == "abcdef")
        #expect(truncatedForReplySuggestion("abcdef", maxCharacters: 3, keepTail: true) == "…def")
        #expect(truncatedForReplySuggestion("abcdef", maxCharacters: 3, keepTail: false) == "abc…")
    }

    @Test
    func buildsLocaleAwareInstructions() {
        let us = replySuggestionInstructions(locale: Locale(identifier: "en_US"))
        #expect(!us.contains("The person's locale is"))

        let jp = replySuggestionInstructions(locale: Locale(identifier: "ja_JP"))
        #expect(jp.hasPrefix("The person's locale is ja_JP.\n"))
    }

    @Test
    func normalizesGeneratedSuggestions() {
        #expect(normalizedReplySuggestion("  「はい、進めてください」  \n補足です") == "はい、進めてください")
        #expect(normalizedReplySuggestion("\"Yes, run the tests.\"") == "Yes, run the tests.")
        #expect(normalizedReplySuggestion("   \n  ") == nil)
        #expect(normalizedReplySuggestion(String(repeating: "a", count: 121)) == nil)
    }

    @MainActor
    @Test
    func cachesBothSuggestionsAndNilResultsAndEvictsOldest() {
        let cache = ReplySuggestionCache(maxEntries: 2)
        let source1 = ReplySuggestionSource(messageId: "a1", agentMessage: "実行しますか？", previousUserMessage: nil)
        let source2 = ReplySuggestionSource(messageId: "a2", agentMessage: "完了しました。", previousUserMessage: nil)
        let source3 = ReplySuggestionSource(messageId: "a3", agentMessage: "PR を作成しますか？", previousUserMessage: nil)

        #expect(cache.cachedSuggestion(for: source1) == nil)

        cache.store("はい、実行してください", for: source1)
        #expect(cache.cachedSuggestion(for: source1) == .some("はい、実行してください"))

        cache.store(nil, for: source2)
        #expect(cache.cachedSuggestion(for: source2) == .some(nil))

        cache.store("はい、作成してください", for: source3)
        #expect(cache.cachedSuggestion(for: source1) == nil)
        #expect(cache.cachedSuggestion(for: source2) == .some(nil))
        #expect(cache.cachedSuggestion(for: source3) == .some("はい、作成してください"))
    }
}
