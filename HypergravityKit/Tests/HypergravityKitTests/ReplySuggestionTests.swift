import Foundation
import NaturalLanguage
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
    func stripsFencedCodeBlocksAndBuildsCompactPrompt() {
        let source = ReplySuggestionSource(
            messageId: "a1",
            agentMessage: "原因は以下です:\n```swift\nlet x = 1\n```\n修正しますか？",
            previousUserMessage: "エラー直して"
        )
        #expect(
            stripCodeBlocksForReplySuggestion(source.agentMessage)
                == "原因は以下です:\n[code]\n修正しますか？"
        )
        let prompt = replySuggestionPrompt(for: source, language: .japanese)
        #expect(prompt.contains("[code]"))
        #expect(!prompt.contains("let x = 1"))
    }

    @Test
    func detectsJapaneseEvenWithHeavyCodeOrEnglishErrorLogs() {
        let buildErrorSource = ReplySuggestionSource(
            messageId: "a1",
            agentMessage: "`xcodebuild` を実行しましたが、`ComposerAreaView.swift:120` で `Cannot find 'foo' in scope` のエラーが出ました。",
            previousUserMessage: "ビルドしてみて"
        )
        #expect(dominantReplyLanguage(for: buildErrorSource) == .japanese)

        let codeOnlyAgentSource = ReplySuggestionSource(
            messageId: "a2",
            agentMessage: "```swift\nfunc fetchUser() -> Int { 200 }\n```",
            previousUserMessage: "この関数を直して"
        )
        #expect(dominantReplyLanguage(for: codeOnlyAgentSource) == .japanese)

        let englishSource = ReplySuggestionSource(
            messageId: "a3",
            agentMessage: "I refactored `ImageCache.swift` and all 24 unit tests pass.",
            previousUserMessage: "Refactor the caching layer"
        )
        #expect(dominantReplyLanguage(for: englishSource) == .english)
    }

    @Test
    func normalizesGeneratedSuggestions() {
        #expect(normalizedReplySuggestion("  「はい、進めてください」  \n補足です") == "はい、進めてください")
        #expect(normalizedReplySuggestion("\"Yes, run the tests.\"") == "Yes, run the tests.")
        #expect(normalizedReplySuggestion("返答: 「はい、実行してください」") == "はい、実行してください")
        #expect(normalizedReplySuggestion("Reply: Yes, commit the changes.") == "Yes, commit the changes.")
        #expect(normalizedReplySuggestion("NONE") == nil)
        #expect(normalizedReplySuggestion("none.") == nil)
        #expect(normalizedReplySuggestion("返答: NONE") == nil)
        #expect(normalizedReplySuggestion("   \n  ") == nil)
        #expect(normalizedReplySuggestion(String(repeating: "a", count: 121)) == nil)
    }

    @Test
    func rejectsAgentPerspectiveQuestionsButAllowsUserRequests() {
        // AI 視点の提案・確認疑問文は拒否
        #expect(isAgentPerspectiveQuestion("Ready for Review へ切り替えますか？"))
        #expect(isAgentPerspectiveQuestion("テストを実行しますか?"))
        #expect(isAgentPerspectiveQuestion("リファクタリングしましょうか？"))
        #expect(isAgentPerspectiveQuestion("このまま進めてよろしいですか？"))
        #expect(isAgentPerspectiveQuestion("どちらにしますでしょうか？"))
        #expect(isAgentPerspectiveQuestion("Should I switch it to Ready for Review?"))
        #expect(isAgentPerspectiveQuestion("Would you like me to run the tests?"))
        #expect(isAgentPerspectiveQuestion("Do you want me to commit the changes?"))

        // ユーザーから AI への依頼・承諾は許容
        #expect(!isAgentPerspectiveQuestion("はい、Ready for Review へ切り替えてください。"))
        #expect(!isAgentPerspectiveQuestion("エラーを修正してもらえますか？"))
        #expect(!isAgentPerspectiveQuestion("テストを実行していただけますか？"))
        #expect(!isAgentPerspectiveQuestion("このビルドエラーは修正できますか？"))
        #expect(!isAgentPerspectiveQuestion("Could you fix the build error?"))
        #expect(!isAgentPerspectiveQuestion("Can you commit the changes?"))

        // validatedReplySuggestion でも同様にフィルタされる
        let genericSource = ReplySuggestionSource(
            messageId: "a0",
            agentMessage: "テストを追加しました。",
            previousUserMessage: nil
        )
        #expect(validatedReplySuggestion("Ready for Review へ切り替えますか？", for: genericSource) == nil)
        #expect(validatedReplySuggestion("Would you like me to run the tests?", for: genericSource) == nil)
        #expect(validatedReplySuggestion("エラーを修正してもらえますか？", for: genericSource) == "エラーを修正してもらえますか？")
    }

    @Test
    func rejectsEchoesOfAgentOrPreviousUserMessages() {
        let draftPRSource = ReplySuggestionSource(
            messageId: "a1",
            agentMessage: """
            PR #6282 の `Arnica Pipelineless Code Risks` チェックがパスしました。

            現在は Draft PR の状態です。CI の `test` チェックと Copilot レビューを進める準備ができていれば、Ready for Review へ切り替えますか？
            """,
            previousUserMessage: "PR #6282 updated:\n- CI passed (1 check)"
        )
        #expect(validatedReplySuggestion("Ready for Review へ切り替えますか？", for: draftPRSource) == nil)
        #expect(validatedReplySuggestion("はい、Ready for Review へ切り替えてください。", for: draftPRSource) == "はい、Ready for Review へ切り替えてください。")

        let factualSource = ReplySuggestionSource(
            messageId: "a2",
            agentMessage: "はい、まだ有効です。`config.ts` で有効化されており、ログイン時に実行されます。",
            previousUserMessage: "この機能ってまだ有効だっけ？"
        )
        #expect(validatedReplySuggestion("有効です。", for: factualSource) == nil)
        #expect(validatedReplySuggestion("はい、まだ有効です。", for: factualSource) == nil)
        #expect(validatedReplySuggestion("この機能ってまだ有効だっけ？", for: factualSource) == nil)

        // 選択肢の短い単語は AI メッセージに含まれていても句点・疑問符がなければ許容
        let choiceSource = ReplySuggestionSource(
            messageId: "a3",
            agentMessage: "案1（UserDefaults）と案2（JSON）があります。どちらにしますか？",
            previousUserMessage: "保存方法はどうする？"
        )
        #expect(validatedReplySuggestion("UserDefaults", for: choiceSource) == "UserDefaults")
        #expect(validatedReplySuggestion("案1のUserDefaultsで進めてください。", for: choiceSource) == "案1のUserDefaultsで進めてください。")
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
