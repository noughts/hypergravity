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
        \(localePrefix)開発者チャットの入力補完です。AIアシスタントの発言に対して、人間ユーザーが次にAIへ送る短い1文だけを出力してください。
        - 人間の立場からAIへの返答だけを書く。引用符、前置き、話者ラベルは書かない。
        - AIの質問をオウム返ししない。会話に出てこない作業を勝手に作らない。
        - AIの提案・確認には承諾や選択で答え、エラーや原因報告には修正を依頼する。
        - 実装・検証の完了報告には、コミットやPR作成、差分確認など次の工程を依頼する。
        - ユーザーしか知らない情報（ファイルパス等）の質問、挨拶、用語説明など明確な返答が予測できない場合は「NONE」とだけ出力する。

        例:
        AI: テストを追加しました。実行しますか？
        返答: はい、実行してください。

        AI: 案1（UserDefaults）と案2（JSON）があります。どちらにしますか？
        返答: 案1のUserDefaultsで進めてください。

        AI: `App.swift:42` でビルドエラーが出ました。
        返答: エラーの原因を調べて修正してください。

        AI: 修正を適用し、全テストとビルドが通過しました。
        返答: 変更をコミットしてください。

        AI: `secrets.env` が見つかりませんでした。パスを教えてください。
        返答: NONE

        AI: こんにちは！今日は何をお手伝いしましょうか？
        返答: NONE
        """
    }

    return """
    \(localePrefix)You are a chat autocomplete for a developer talking to an AI coding assistant.
    Output only the human user's single short next message to the AI, with no quotes, labels, or explanations.
    - Always write from the human user's perspective, never echo the AI's question back.
    - Answer proposals, confirmations, and choices directly; ask to fix reported errors or root causes.
    - After completed implementation and passing checks, ask for the next workflow step such as committing or creating a PR.
    - Output only "NONE" when the AI asks for unknown user-specific info (like a file path), greets the user, or simply explains a concept.

    Examples:
    AI: I updated the config. Should I commit the changes?
    Reply: Yes, please commit the changes.

    AI: Would you prefer Option 1 (SQLite) or Option 2 (JSON)?
    Reply: Let's go with Option 1 (SQLite).

    AI: Build failed with a syntax error in App.swift.
    Reply: Please fix the build error.

    AI: I refactored AuthService and all 20 tests pass.
    Reply: Please commit the changes.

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
        return normalizedReplySuggestion(response.content)
    } catch {
        return nil
    }
}
