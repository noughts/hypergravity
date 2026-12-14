import Foundation
import FoundationModels
import NaturalLanguage
import Observation

/// 返信候補の生成元となる、直近のエージェント応答とその前のユーザー発話。
nonisolated struct ReplySuggestionSource: Hashable, Sendable {
    let messageId: String
    let agentMessage: String
    let previousUserMessage: String?
}

/// タイムラインの末尾から、返信候補の生成対象（完了済みの最新エージェント応答）を抽出する。
/// ターン実行中や、最新のユーザー発話の後にエージェント応答がない場合は nil。
nonisolated func replySuggestionSource(
    in timeline: [TimelineItem],
    isRunning: Bool
) -> ReplySuggestionSource? {
    guard !isRunning else { return nil }

    var latestAgent: (index: Int, id: String, text: String)?
    for index in timeline.indices.reversed() {
        switch timeline[index] {
        case .agentMessage(let id, let text, _):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                latestAgent = (index, id, trimmed)
            }
        case .userMessage:
            // 最新のユーザー発話より後にエージェントの返答がない。
            return nil
        case .agentThought, .toolCall, .plan, .error:
            continue
        }
        if latestAgent != nil {
            break
        }
    }

    guard let latestAgent else { return nil }

    var previousUserMessage: String?
    for item in timeline[..<latestAgent.index].reversed() {
        if case .userMessage(_, let text, _, _) = item {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                previousUserMessage = trimmed
            }
            break
        }
    }

    return ReplySuggestionSource(
        messageId: latestAgent.id,
        agentMessage: latestAgent.text,
        previousUserMessage: previousUserMessage
    )
}

/// オンデバイスモデルのコンテキスト上限を超えないよう、文字列を安全に切り詰める。
nonisolated func truncatedForReplySuggestion(
    _ text: String,
    maxCharacters: Int,
    keepTail: Bool
) -> String {
    guard maxCharacters > 0, text.count > maxCharacters else { return text }
    if keepTail {
        return "…" + String(text.suffix(maxCharacters))
    }
    return String(text.prefix(maxCharacters)) + "…"
}

/// 返信候補の生成時にノイズとなるフェンスコードブロックを `[code]` へ圧縮する。
nonisolated func stripCodeBlocksForReplySuggestion(_ text: String) -> String {
    text.replacing(#/```[\s\S]*?```/#, with: "[code]")
}

/// 言語判定の前処理として、コードブロックとインラインコードを取り除く。
nonisolated private func naturalLanguageTextForDetection(_ text: String) -> String {
    text.replacing(#/```[\s\S]*?```|`[^`]+`/#, with: " ")
}

/// 文字列にひらがな・カタカナが含まれるかを判定する。
nonisolated private func containsJapaneseKana(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
        (0x3040...0x309F).contains(scalar.value) || (0x30A0...0x30FF).contains(scalar.value)
    }
}

/// 会話の主言語を判定する。
/// コード片に引っ張られないようコード部分を除去し、直前のユーザー発話も加味する。
nonisolated func dominantReplyLanguage(for source: ReplySuggestionSource) -> NLLanguage? {
    let cleanedUser = source.previousUserMessage.map(naturalLanguageTextForDetection) ?? ""
    if containsJapaneseKana(cleanedUser) {
        return .japanese
    }
    let cleanedAgent = naturalLanguageTextForDetection(source.agentMessage)
    if containsJapaneseKana(cleanedAgent) {
        return .japanese
    }
    let sample = cleanedAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? cleanedUser
        : cleanedAgent
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(sample)
    guard let language = recognizer.dominantLanguage, language != .undetermined else {
        return nil
    }
    return language
}

/// Apple Intelligence (`FoundationModels`) へ渡すシステム指示。
/// Apple の多言語ガイドに従い、US 英語以外のロケールでは先頭にロケール句を置く。
nonisolated func replySuggestionInstructions(
    locale: Locale = .current,
    language: NLLanguage? = nil
) -> String {
    let localePrefix: String
    if Locale.Language(identifier: "en_US").isEquivalent(to: locale.language) {
        localePrefix = ""
    } else {
        localePrefix = "The person's locale is \(locale.identifier).\n"
    }

    if language == .japanese {
        return """
        \(localePrefix)開発者チャットの入力補完です。AIコーディングアシスタントの発言に対して、人間ユーザーが次にAIへ送る短い1文だけを出力してください。
        - 実装・修正・実行などの作業を行うのは常にAIであり、人間ではない。人間自身が作業する表現（「〜してみます」「〜します」「〜する予定です」等）は使わず、必ずAIへの依頼・承諾・選択（「はい、〜をお願いします」「〜してください」等）だけを書く。引用符、前置き、話者ラベルは書かない。
        - AIの質問（「〜しますか？」「〜しましょうか？」）や直前のユーザー発言をオウム返ししない。会話に出てこない作業を勝手に作らない。
        - 返答を書くのは次の3つの場合だけ:
          1. AIが「〜しますか？」「〜しましょうか？」「〜してみますか？」など次の作業を提案・確認・選択提示した → 「はい、〜をお願いします」「はい、〜してください」などAIへの依頼や選択で答える
          2. AIがエラー・テスト失敗・バグや遅延の原因を報告した → 修正を求める
          3. AIが実装・修正・検証の完了を報告した → コミット、PR作成、テスト実行など次の工程を求める
        - 次の場合は必ず「NONE」とだけ出力する:
          - 作業提案や確認のない事実回答、仕様やコードの説明、問題なしの報告
          - パス・URL・トークン・要件などユーザーしか知らない情報を尋ねる質問（「どこにありますか」「教えてください」等）
          - 挨拶など次の返答が予測できない発言

        例:
        直前のユーザー: テストを書いて
        AI: テストを追加しました。実行しますか？
        返答: はい、実行してください。

        直前のユーザー: この機能は対応できますか？
        AI: はい、今の設計に素直に乗せられます。この方向で実装してみますか？
        返答: はい、この方向で実装をお願いします。

        直前のユーザー: Build succeeded
        AI: ビルドが完了しました。準備ができていれば本番環境へ反映しますか？
        返答: はい、本番環境へ反映してください。

        直前のユーザー: 保存方法はどうする？
        AI: 案1（UserDefaults）と案2（JSON）があります。どちらにしますか？
        返答: 案1のUserDefaultsで進めてください。

        直前のユーザー: ビルドして
        AI: `App.swift:42` でビルドエラーが出ました。
        返答: エラーを修正してください。

        直前のユーザー: なんで遅いのか調べて
        AI: N+1クエリが原因で毎回DBアクセスが走っています。
        返答: N+1クエリを修正してください。

        直前のユーザー: バグを直して
        AI: 修正を適用し、全テストとビルドが通過しました。
        返答: 変更をコミットしてください。

        直前のユーザー: この機能ってまだ有効だっけ？
        AI: はい、まだ有効です。`config.ts` で有効化されており、ログイン時に実行されます。
        返答: NONE

        直前のユーザー: デプロイして
        AI: `secrets.env` が見つかりませんでした。パスを教えてください。
        返答: NONE

        AI: こんにちは！今日は何をお手伝いしましょうか？
        返答: NONE
        """
    }

    return """
    \(localePrefix)You are a chat autocomplete for a developer talking to an AI coding assistant.
    Output only the human user's single short next message to the AI, with no quotes, labels, or explanations.
    - The AI performs all coding, fixing, and execution tasks—not the human user. Never write as if the human will do the work (e.g. "I'll implement it", "I will try that"); always ask the AI to do it (e.g. "Yes, please implement it.").
    - Always write from the human user's perspective. Never echo questions back or invent unmentioned tasks.
    - Write a reply ONLY in these 3 cases:
      1. AI proposes a next action, asks for confirmation, or offers choices -> accept by asking the AI to proceed, or pick an option.
      2. AI reports a build/test error, failure, or root cause of a bug -> ask to fix it.
      3. AI reports completing implementation, fixes, or passing checks -> ask for the next workflow step such as committing or creating a PR.
    - In all other cases (factual answers without a proposed action, explaining code/specs/concepts, confirming no issues, asking for user-only info, or greetings), output only "NONE".

    Examples:
    Previous user: Add tests
    AI: I added unit tests. Should I run them?
    Reply: Yes, please run the tests.

    Previous user: Can we prefetch translations in the background?
    AI: Yes, that fits cleanly into the current architecture. Would you like to implement this approach?
    Reply: Yes, please implement this approach.

    Previous user: Which storage should we use?
    AI: Would you prefer Option 1 (SQLite) or Option 2 (JSON)?
    Reply: Let's go with Option 1 (SQLite).

    Previous user: Run the build
    AI: Build failed with a syntax error in `App.swift`.
    Reply: Please fix the build error.

    Previous user: Refactor AuthService
    AI: I refactored AuthService and all 20 tests pass.
    Reply: Please commit the changes.

    Previous user: Do we still support legacy auth?
    AI: Yes, legacy auth is still enabled in `auth.ts` for backwards compatibility.
    Reply: NONE

    Previous user: Deploy
    AI: I couldn't find `secrets.env`. Where is it located?
    Reply: NONE
    """
}

/// 返信候補生成のプロンプト本文を組み立てる。
nonisolated func replySuggestionPrompt(
    for source: ReplySuggestionSource,
    language: NLLanguage? = nil
) -> String {
    let agentExcerpt = truncatedForReplySuggestion(
        stripCodeBlocksForReplySuggestion(source.agentMessage),
        maxCharacters: 1200,
        keepTail: true
    )
    let userExcerpt = source.previousUserMessage.map {
        truncatedForReplySuggestion($0, maxCharacters: 300, keepTail: false)
    }

    let (userLabel, agentLabel, replyLabel): (String, String, String) =
        language == .japanese
        ? ("直前のユーザー", "AI", "返答")
        : ("Previous user", "AI", "Reply")

    var lines: [String] = []
    if let userExcerpt {
        lines.append("\(userLabel): \(userExcerpt)")
    }
    lines.append("\(agentLabel): \(agentExcerpt)")
    lines.append("\(replyLabel):")
    return lines.joined(separator: "\n")
}

/// 比較用に連続空白・改行を単一スペースへ正規化する。
nonisolated private func normalizedWhitespaceForComparison(_ text: String) -> String {
    text.replacing(#/\s+/#, with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

/// 生成候補が AI 視点の提案・確認疑問文（「〜しますか？」「〜ましょうか？」「Should I ...?」等）かを判定する。
/// ユーザーから AI への丁寧な依頼疑問文（「〜してもらえますか？」「Can you ...?」等）は除外する。
nonisolated func isAgentPerspectiveQuestion(_ text: String) -> Bool {
    guard text.hasSuffix("？") || text.hasSuffix("?") else { return false }
    let body = String(text.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !body.isEmpty else { return false }

    let userRequestJapaneseSuffixes = [
        "もらえますか",
        "いただけますか",
        "くれますか",
        "できますか",
    ]
    if userRequestJapaneseSuffixes.contains(where: { body.hasSuffix($0) }) {
        return false
    }

    let agentOfferJapaneseSuffixes = [
        "ますか", "ましょうか",
        "よろしいですか", "いいですか", "でしょうか",
    ]
    if agentOfferJapaneseSuffixes.contains(where: { body.hasSuffix($0) }) {
        return true
    }

    let lowered = body.lowercased()
    let agentOfferEnglishPrefixes = [
        "should i ", "shall i ", "can i ", "may i ",
        "would you like me to ", "do you want me to ",
        "would you like to ", "do you want to ",
    ]
    return agentOfferEnglishPrefixes.contains(where: { lowered.hasPrefix($0) })
}

/// 生成候補が AI の発言や直前のユーザー発言の単純なオウム返しかを判定する。
nonisolated private func echoesConversationTurn(_ text: String, in source: ReplySuggestionSource) -> Bool {
    let normalizedText = normalizedWhitespaceForComparison(text)
    guard !normalizedText.isEmpty else { return false }

    let isSentenceCopy = normalizedText.hasSuffix("？")
        || normalizedText.hasSuffix("?")
        || normalizedText.hasSuffix("。")
        || normalizedText.hasSuffix(".")

    if isSentenceCopy {
        let normalizedAgent = normalizedWhitespaceForComparison(
            stripCodeBlocksForReplySuggestion(source.agentMessage)
        )
        if normalizedAgent.localizedCaseInsensitiveContains(normalizedText) {
            return true
        }
    }

    if let previousUser = source.previousUserMessage {
        let normalizedUser = normalizedWhitespaceForComparison(previousUser)
        if !normalizedUser.isEmpty,
           normalizedText.caseInsensitiveCompare(normalizedUser) == .orderedSame {
            return true
        }
    }

    return false
}

/// 生成された返信候補から不要な改行・話者ラベル・囲み引用符を取り除き、表示・入力に適した形に整える。
/// 予測不能を示す `NONE` 応答は `nil` に変換する。
nonisolated func normalizedReplySuggestion(_ raw: String, maxCharacters: Int = 120) -> String? {
    let firstLine = raw
        .components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty }
    guard var text = firstLine else { return nil }

    text = text
        .replacing(#/^(?:(?:人間の)?返答|ユーザー|人間|User reply|Reply|User|Human)[:：]\s*/#.ignoresCase(), with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)

    let quotePairs: [(Character, Character)] = [
        ("\"", "\""),
        ("'", "'"),
        ("「", "」"),
        ("『", "』"),
    ]
    for (open, close) in quotePairs where text.count >= 2 && text.first == open && text.last == close {
        text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        break
    }

    let lowered = text.trimmingCharacters(in: CharacterSet(charactersIn: ".。")).lowercased()
    guard lowered != "none" else { return nil }

    guard !text.isEmpty, text.count <= maxCharacters else { return nil }
    return text
}

/// 正規化済みの返信候補が会話コンテキストに対して有効か（AI 視点の疑問文やオウム返しでないか）を検証する。
nonisolated func validatedReplySuggestion(
    _ raw: String,
    for source: ReplySuggestionSource,
    maxCharacters: Int = 120
) -> String? {
    guard let text = normalizedReplySuggestion(raw, maxCharacters: maxCharacters) else {
        return nil
    }
    guard !isAgentPerspectiveQuestion(text), !echoesConversationTurn(text, in: source) else {
        return nil
    }
    return text
}

/// 生成済みの返信候補をメモリに保持し、セッション切替時の不要な再生成を防ぐ。
/// `nil` 値もキャッシュし、拒否や空応答だったメッセージで再試行を繰り返さない。
@Observable
final class ReplySuggestionCache {
    static let shared = ReplySuggestionCache()

    private let maxEntries: Int
    private var entries: [ReplySuggestionSource: String?] = [:]
    @ObservationIgnored private var insertionOrder: [ReplySuggestionSource] = []

    init(maxEntries: Int = 64) {
        self.maxEntries = max(1, maxEntries)
    }

    func cachedSuggestion(for source: ReplySuggestionSource) -> String?? {
        entries[source]
    }

    func store(_ suggestion: String?, for source: ReplySuggestionSource) {
        if entries[source] == nil {
            insertionOrder.append(source)
        }
        entries[source] = suggestion
        while insertionOrder.count > maxEntries {
            let oldest = insertionOrder.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }
}

/// ユーザーやエージェントの任意テキスト（コード・エラーログ等）を扱うため、
/// 文字列生成時の誤検知ガードレールを緩和したモデルを共有する。
nonisolated private let replySuggestionModel = SystemLanguageModel(
    guardrails: .permissiveContentTransformations
)

/// Apple Intelligence のオンデバイスモデルで返信候補を 1 件生成する。
/// 利用不可・キャンセル・モデルエラー時は nil を返す。
@concurrent
nonisolated func generateReplySuggestion(
    for source: ReplySuggestionSource,
    locale: Locale = .current
) async -> String? {
    guard replySuggestionModel.isAvailable else { return nil }
    guard !Task.isCancelled else { return nil }

    let language = dominantReplyLanguage(for: source)
    let session = LanguageModelSession(
        model: replySuggestionModel,
        instructions: replySuggestionInstructions(locale: locale, language: language)
    )
    let options = GenerationOptions(
        samplingMode: .greedy,
        maximumResponseTokens: 60
    )
    do {
        let response = try await session.respond(
            to: replySuggestionPrompt(for: source, language: language),
            options: options
        )
        guard !Task.isCancelled else { return nil }
        return validatedReplySuggestion(response.content, for: source)
    } catch {
        return nil
    }
}
