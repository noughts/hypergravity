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

/// テキストの主言語を判定する。
nonisolated func dominantReplyLanguage(_ text: String) -> NLLanguage? {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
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
        \(localePrefix)あなたはチャット入力欄のオートコンプリート機能です。
        AIアシスタントの発言に対して、人間ユーザーがAIへ送る次の短い返答を1文だけ出力してください。
        引用符や前置き、説明は書かず、返答文だけを返してください。

        例1:
        AIの発言: テストを追加しました。実行しますか？
        人間の返答: はい、実行してください。

        例2:
        AIの発言: ログイン処理のバグを修正しました。
        人間の返答: ありがとう、テストも実行してください。

        例3:
        AIの発言: 案Aと案Bのどちらで進めますか？
        人間の返答: 案Aで進めてください。
        """
    }

    return """
    \(localePrefix)You are an autocomplete feature for a chat input box.
    Suggest the single most likely short next message from a human user to an AI coding assistant.
    Match the language of the AI assistant's message. Output only one short sentence with no quotes or explanations.

    Example 1:
    AI: I updated the API client. Should I add unit tests?
    User reply: Yes, please add unit tests.

    Example 2:
    AI: I fixed the login bug in AuthController.swift.
    User reply: Thanks, please run the test suite now.
    """
}

/// 返信候補生成のプロンプト本文を組み立てる。
nonisolated func replySuggestionPrompt(
    for source: ReplySuggestionSource,
    language: NLLanguage? = nil
) -> String {
    let agentExcerpt = truncatedForReplySuggestion(
        source.agentMessage,
        maxCharacters: 1500,
        keepTail: true
    )
    let userExcerpt = source.previousUserMessage.map {
        truncatedForReplySuggestion($0, maxCharacters: 300, keepTail: false)
    }

    let (userLabel, agentLabel, replyLabel): (String, String, String) =
        language == .japanese
        ? ("直前のユーザーの発言", "AIの発言", "人間の返答")
        : ("Previous user message", "AI", "User reply")

    var lines: [String] = []
    if let userExcerpt {
        lines.append("\(userLabel): \(userExcerpt)")
    }
    lines.append("\(agentLabel): \(agentExcerpt)")
    lines.append("\(replyLabel):")
    return lines.joined(separator: "\n")
}

/// 生成された返信候補から不要な改行や囲み引用符を取り除き、表示・入力に適した形に整える。
nonisolated func normalizedReplySuggestion(_ raw: String, maxCharacters: Int = 120) -> String? {
    let firstLine = raw
        .components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty }
    guard var text = firstLine else { return nil }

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

    let agentExcerpt = truncatedForReplySuggestion(
        source.agentMessage,
        maxCharacters: 1500,
        keepTail: true
    )
    let language = dominantReplyLanguage(agentExcerpt)
    let session = LanguageModelSession(
        model: replySuggestionModel,
        instructions: replySuggestionInstructions(locale: locale, language: language)
    )
    do {
        let response = try await session.respond(
            to: replySuggestionPrompt(for: source, language: language)
        )
        guard !Task.isCancelled else { return nil }
        return normalizedReplySuggestion(response.content)
    } catch {
        return nil
    }
}
