import Foundation
import NaturalLanguage
import Translation

/// 思考ブロックの翻訳方式。設定画面で選ぶ。
enum ThoughtTranslationStrategy: String {
    /// Apple Intelligence による、より自然な翻訳。
    case highFidelity
    /// 従来の翻訳モデルによる、速い翻訳。
    case lowLatency

    var sessionStrategy: TranslationSession.Strategy {
        switch self {
        case .highFidelity: .highFidelity
        case .lowLatency: .lowLatency
        }
    }
}

/// ユーザーのシステム言語（優先言語の先頭）。
nonisolated func systemLanguage() -> Locale.Language {
    Locale.Language(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
}

/// テキストの主言語が `language` と異なれば、その主言語（翻訳元）。言語を判定できないか同じ言語なら nil。
/// 全文から判定した翻訳元を渡すことで、Translation が短い行の言語を判定できずに利用者へ選ばせることも防ぐ。
nonisolated func thoughtSourceLanguage(_ text: String, differentFrom language: Locale.Language) -> Locale.Language? {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    guard let detected = recognizer.dominantLanguage, detected != .undetermined else { return nil }
    let source = Locale.Language(identifier: detected.rawValue)
    return source.languageCode == language.languageCode ? nil : source
}

/// 翻訳単位となる行（空白のみの行は除く）。箇条書きなどの改行を訳文でも保つため、段落ではなく行ごとに訳す。
nonisolated func thoughtLines(_ text: String) -> [String] {
    text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// Markdown のインライン書式を解釈した文字列。解釈できなければ素の文字列。
nonisolated func inlineMarkdown(_ source: String) -> AttributedString {
    guard let parsed = try? AttributedString(
        markdown: source,
        options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    ) else { return AttributedString(source) }
    return applyingUnparsedStrongEmphasis(parsed)
}

/// 翻訳に渡す行。コード片（ファイルパスや識別子）は訳さないよう印を付ける。
nonisolated func translationSource(_ line: String) -> AttributedString {
    var source = inlineMarkdown(line)
    for run in source.runs where run.inlinePresentationIntent?.contains(.code) == true {
        source[run.range].translation.skipsTranslation = true
    }
    return source
}

/// 翻訳済みの行を訳文に差し替えた表示用テキスト。未翻訳の行は原文のまま。
/// 思考が改行で終わってもブロックの下に余白が出ないよう、末尾の空白だけの行は除く。
nonisolated func translatedThought(_ text: String, translations: [String: AttributedString]) -> AttributedString {
    var lines = text.components(separatedBy: "\n")
    while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
        lines.removeLast()
    }
    var result = AttributedString()
    for (index, line) in lines.enumerated() {
        if index > 0 { result.append(AttributedString("\n")) }
        if let translated = translations[line] {
            result.append(normalizingTranslatedInlineCode(translated))
        } else {
            result.append(inlineMarkdown(line))
        }
    }
    return result
}

/// 翻訳結果で `.code` ランの先頭・末尾に吸い込まれた空白から `.code` 属性を外し、
/// インラインコードの背景パディングが片側だけ広がるのを防ぐ。
nonisolated func normalizingTranslatedInlineCode(_ attributed: AttributedString) -> AttributedString {
    var result = attributed
    let codeRanges = attributed.runs.compactMap { run -> (Range<AttributedString.Index>, InlinePresentationIntent)? in
        guard let intent = run.inlinePresentationIntent, intent.contains(.code) else { return nil }
        return (run.range, intent)
    }

    for (range, intent) in codeRanges {
        let chars = result.characters
        var trimmedStart = range.lowerBound
        while trimmedStart < range.upperBound, chars[trimmedStart].isWhitespace {
            trimmedStart = chars.index(after: trimmedStart)
        }
        guard trimmedStart < range.upperBound else { continue }

        var trimmedEnd = range.upperBound
        while trimmedEnd > trimmedStart {
            let prev = chars.index(before: trimmedEnd)
            if chars[prev].isWhitespace {
                trimmedEnd = prev
            } else {
                break
            }
        }

        var withoutCode = intent
        withoutCode.remove(.code)
        let replacementIntent: InlinePresentationIntent? = withoutCode.isEmpty ? nil : withoutCode

        if trimmedStart > range.lowerBound {
            result[range.lowerBound..<trimmedStart].inlinePresentationIntent = replacementIntent
        }
        if trimmedEnd < range.upperBound {
            result[trimmedEnd..<range.upperBound].inlinePresentationIntent = replacementIntent
        }
    }
    return result
}

/// 思考ブロックの訳文をアプリ終了までメモリに保持するキャッシュ。
/// スクロールやセッション切り替えでビューが再生成されても、再翻訳とレイアウトシフトを防ぐ。
final class ThoughtTranslationCache {
    static let shared = ThoughtTranslationCache()

    private struct Key: Hashable {
        let text: String
        let strategy: ThoughtTranslationStrategy
        let targetLanguage: String
    }

    private var storage: [Key: [String: AttributedString]] = [:]

    func translations(
        for text: String,
        strategy: ThoughtTranslationStrategy,
        target: Locale.Language
    ) -> [String: AttributedString]? {
        storage[Key(text: text, strategy: strategy, targetLanguage: target.minimalIdentifier)]
    }

    func store(
        _ translations: [String: AttributedString],
        for text: String,
        strategy: ThoughtTranslationStrategy,
        target: Locale.Language
    ) {
        guard !translations.isEmpty else { return }
        storage[Key(text: text, strategy: strategy, targetLanguage: target.minimalIdentifier)] = translations
    }
}
