import Foundation
import SwiftUI

nonisolated enum SyntaxLanguage: Equatable, Hashable, Sendable {
    case swift
    case typescript
    case python
    case rust
    case go
    case cFamily
    case ruby
    case shell
    case sql
    case json
    case yaml
    case markup
    case markdown
}

nonisolated enum SyntaxTokenKind: Equatable, Hashable, Sendable {
    case keyword
    case string
    case comment
    case number
    case type
    case call
    case attribute
    case property
}

nonisolated struct SyntaxToken: Equatable, Sendable {
    let kind: SyntaxTokenKind
    /// UTF-8 byte offsets within the source line.
    let start: Int
    let end: Int
}

/// ファイルパス（またはファイル名）の拡張子からシンタックスハイライト対象言語を判定する。
nonisolated func syntaxLanguage(forPath path: String) -> SyntaxLanguage? {
    let fileName: Substring
    if let slash = path.lastIndex(of: "/") {
        fileName = path[path.index(after: slash)...]
    } else {
        fileName = path[...]
    }

    if let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex {
        let ext = fileName[fileName.index(after: dot)...].lowercased()
        if let language = syntaxLanguage(forIdentifier: ext) {
            return language
        }
    }

    let lowerName = fileName.lowercased()
    if lowerName == "dockerfile" || lowerName == "makefile" {
        return .shell
    }
    return nil
}

/// Markdown コードフェンスの言語指定（info string）からシンタックスハイライト対象言語を判定する。
nonisolated func syntaxLanguage(forCodeFence infoString: String) -> SyntaxLanguage? {
    guard let token = infoString.split(maxSplits: 1, whereSeparator: \.isWhitespace).first?.lowercased() else {
        return nil
    }
    return syntaxLanguage(forIdentifier: token)
}

private nonisolated func syntaxLanguage(forIdentifier identifier: String) -> SyntaxLanguage? {
    switch identifier {
    case "swift":
        return .swift
    case "ts", "tsx", "typescript", "mts", "cts", "js", "jsx", "javascript", "mjs", "cjs":
        return .typescript
    case "py", "pyi", "python", "python3":
        return .python
    case "rs", "rust":
        return .rust
    case "go", "golang":
        return .go
    case "c", "h", "cc", "cpp", "c++", "cxx", "hpp", "m", "mm",
         "objc", "objective-c", "objectivec", "java", "kt", "kts", "kotlin",
         "cs", "csharp", "c#":
        return .cFamily
    case "rb", "ruby":
        return .ruby
    case "sh", "bash", "zsh", "shell", "console", "terminal", "dockerfile", "makefile":
        return .shell
    case "sql", "sqlite", "postgres", "postgresql", "mysql":
        return .sql
    case "json", "jsonc", "json5", "xcstrings":
        return .json
    case "yml", "yaml", "toml":
        return .yaml
    case "html", "htm", "xml", "svg", "plist", "css", "scss":
        return .markup
    case "md", "markdown":
        return .markdown
    default:
        return nil
    }
}

/// 1 行のソースコードを UTF-8 単一パスでトークン化する純粋関数。
/// 極端に長い行（ミニファイ済みファイル等）はパフォーマンス保護のため空を返す。
nonisolated func tokenizeCodeLine(
    _ line: String,
    language: SyntaxLanguage,
    maxLineBytes: Int = 2_000
) -> [SyntaxToken] {
    var source = line
    return source.withUTF8 { utf8 in
        let count = utf8.count
        guard count > 0, count <= maxLineBytes else { return [] }

        switch language {
        case .markdown:
            return tokenizeMarkdownLine(utf8)
        case .yaml:
            return tokenizeYamlLine(utf8)
        default:
            break
        }

        guard let style = languageStyle(for: language) else {
            return []
        }

        var tokens: [SyntaxToken] = []
        tokens.reserveCapacity(16)

        var i = 0
        var previousNonSpaceByte: UInt8 = 0

        while i < count {
            let b = utf8[i]

            // Whitespace
            if b == 0x20 || b == 0x09 || b == 0x0D {
                i += 1
                continue
            }

            // Line comments: //
            if style.slashComment, b == 0x2F, i + 1 < count, utf8[i + 1] == 0x2F {
                tokens.append(SyntaxToken(kind: .comment, start: i, end: count))
                break
            }

            // Block comments: /* ... */ (single-line or open to EOL)
            if style.slashComment, b == 0x2F, i + 1 < count, utf8[i + 1] == 0x2A {
                let start = i
                i += 2
                while i + 1 < count && !(utf8[i] == 0x2A && utf8[i + 1] == 0x2F) {
                    i += 1
                }
                i = (i + 1 < count) ? i + 2 : count
                tokens.append(SyntaxToken(kind: .comment, start: start, end: i))
                previousNonSpaceByte = 0x2F
                continue
            }

            // Hash comments: # ... (Python / Shell / Ruby / YAML)
            if style.hashComment, b == 0x23 {
                tokens.append(SyntaxToken(kind: .comment, start: i, end: count))
                break
            }

            // SQL comments: -- ...
            if style.dashComment, b == 0x2D, i + 1 < count, utf8[i + 1] == 0x2D {
                tokens.append(SyntaxToken(kind: .comment, start: i, end: count))
                break
            }

            // String literals: "...", '...', `...`
            if b == 0x22 || (style.singleQuoteString && b == 0x27) || (style.backtickString && b == 0x60) {
                let quote = b
                let start = i
                i += 1
                while i < count {
                    if utf8[i] == 0x5C, i + 1 < count { // backslash escape
                        i += 2
                        continue
                    }
                    if utf8[i] == quote {
                        i += 1
                        break
                    }
                    i += 1
                }
                let kind: SyntaxTokenKind = (style.stringKeysBeforeColon && nextNonSpaceByte(utf8, from: i) == 0x3A)
                    ? .property
                    : .string
                tokens.append(SyntaxToken(kind: kind, start: start, end: i))
                previousNonSpaceByte = quote
                continue
            }

            // Attributes / directives: @ident or #ident
            if (style.atAttribute && b == 0x40) || (style.hashAttribute && b == 0x23) {
                let start = i
                if i + 1 < count, isIdentStart(utf8[i + 1]) {
                    i += 2
                    while i < count && isIdentContinue(utf8[i]) {
                        i += 1
                    }
                    tokens.append(SyntaxToken(kind: .attribute, start: start, end: i))
                    previousNonSpaceByte = utf8[i - 1]
                    continue
                }
            }

            // Numbers
            if isDigit(b) {
                let start = i
                i += 1
                while i < count && isNumberContinue(utf8[i]) {
                    i += 1
                }
                tokens.append(SyntaxToken(kind: .number, start: start, end: i))
                previousNonSpaceByte = utf8[i - 1]
                continue
            }

            // Identifiers / keywords / types / calls / properties
            if isIdentStart(b) {
                let start = i
                i += 1
                while i < count && isIdentContinue(utf8[i]) {
                    i += 1
                }
                let nextByte = nextNonSpaceByte(utf8, from: i)
                let wordLen = i - start

                let isKeyword: Bool
                if !style.keywords.isEmpty, wordLen <= style.maxKeywordLength {
                    let word = String(decoding: utf8[start..<i], as: UTF8.self)
                    isKeyword = style.keywords.contains(style.caseInsensitiveKeywords ? word.uppercased() : word)
                } else {
                    isKeyword = false
                }

                if isKeyword {
                    tokens.append(SyntaxToken(kind: .keyword, start: start, end: i))
                } else if nextByte == 0x28 { // '('
                    tokens.append(SyntaxToken(kind: .call, start: start, end: i))
                } else if previousNonSpaceByte == 0x2E { // '.'
                    tokens.append(SyntaxToken(kind: .property, start: start, end: i))
                } else if isUpperStartOrConstant(utf8, start: start, end: i) {
                    tokens.append(SyntaxToken(kind: .type, start: start, end: i))
                }

                previousNonSpaceByte = utf8[i - 1]
                continue
            }

            previousNonSpaceByte = b
            i += 1
        }

        return tokens
    }
}

/// 1 行のソースコードをシンタックスハイライトした `AttributedString` を返す純粋関数。
/// フォント属性は付与せず前景色のみを設定するため、呼び出し元の Dynamic Type 指定を維持する。
nonisolated func highlightCodeLine(
    _ line: String,
    language: SyntaxLanguage?
) -> AttributedString {
    guard !line.isEmpty else { return emptyLineAttributedString }
    guard let language else { return AttributedString(line) }

    let tokens = tokenizeCodeLine(line, language: language)
    guard !tokens.isEmpty else { return AttributedString(line) }

    var attributed = AttributedString(line)
    applySyntaxTokens(tokens, to: &attributed, in: line.utf8, lineStart: line.utf8.startIndex)
    return attributed
}

/// 複数行のコードブロックをシンタックスハイライトした `AttributedString` を返す純粋関数。
/// 元の文字列（空行・改行を含む）を変更せず、フォント属性も付与せず前景色のみを設定する。
nonisolated func highlightCodeBlock(
    _ code: String,
    language: SyntaxLanguage?
) -> AttributedString {
    guard !code.isEmpty else { return AttributedString() }
    guard let language else { return AttributedString(code) }

    var attributed = AttributedString(code)
    let utf8View = code.utf8
    var lineStart = utf8View.startIndex

    while lineStart < utf8View.endIndex {
        let lineEnd = utf8View[lineStart...].firstIndex(of: 0x0A) ?? utf8View.endIndex
        if lineStart < lineEnd {
            let lineText = String(decoding: utf8View[lineStart..<lineEnd], as: UTF8.self)
            let tokens = tokenizeCodeLine(lineText, language: language)
            if !tokens.isEmpty {
                applySyntaxTokens(tokens, to: &attributed, in: utf8View, lineStart: lineStart)
            }
        }
        if lineEnd < utf8View.endIndex {
            lineStart = utf8View.index(after: lineEnd)
        } else {
            break
        }
    }

    return attributed
}

private nonisolated func applySyntaxTokens(
    _ tokens: [SyntaxToken],
    to attributed: inout AttributedString,
    in utf8View: String.UTF8View,
    lineStart: String.UTF8View.Index
) {
    var cursor = lineStart
    var cursorOffset = 0

    for token in tokens {
        let startUTF8 = utf8View.index(cursor, offsetBy: token.start - cursorOffset)
        let endUTF8 = utf8View.index(startUTF8, offsetBy: token.end - token.start)
        cursor = endUTF8
        cursorOffset = token.end

        if let attrStart = AttributedString.Index(startUTF8, within: attributed),
           let attrEnd = AttributedString.Index(endUTF8, within: attributed),
           attrStart < attrEnd
        {
            attributed[attrStart..<attrEnd].foregroundColor = syntaxTokenColor(token.kind)
        }
    }
}

/// トークン種別に対応するシステム適応色（Light / Dark 両対応、赤緑の Diff 背景上でも判別しやすい配色）。
nonisolated func syntaxTokenColor(_ kind: SyntaxTokenKind) -> Color {
    switch kind {
    case .keyword: .purple
    case .string: .orange
    case .comment: .secondary
    case .number: .cyan
    case .type: .teal
    case .call: .indigo
    case .attribute: .orange
    case .property: .blue
    }
}

private nonisolated let emptyLineAttributedString = AttributedString(" ")

private struct HighlightedLineCacheKey: Hashable {
    let language: SyntaxLanguage
    let line: String
}

@MainActor
private let highlightedLineCache = ValueCache<HighlightedLineCacheKey, AttributedString>(countLimit: 2_048)

@MainActor
private let highlightedCodeBlockCache = ValueCache<HighlightedLineCacheKey, AttributedString>(countLimit: 256)

/// Diff 行描画用のキャッシュ付きシンタックスハイライト。
@MainActor
func cachedHighlightedCodeLine(_ line: String, language: SyntaxLanguage?) -> AttributedString {
    guard !line.isEmpty else { return emptyLineAttributedString }
    guard let language else { return AttributedString(line) }
    return highlightedLineCache.getOrInsert(HighlightedLineCacheKey(language: language, line: line)) {
        highlightCodeLine(line, language: language)
    }
}

/// コードブロック描画用のキャッシュ付きシンタックスハイライト。
@MainActor
func cachedHighlightedCodeBlock(_ code: String, language: SyntaxLanguage?) -> AttributedString {
    guard !code.isEmpty else { return AttributedString() }
    guard let language else { return AttributedString(code) }
    return highlightedCodeBlockCache.getOrInsert(HighlightedLineCacheKey(language: language, line: code)) {
        highlightCodeBlock(code, language: language)
    }
}

// MARK: - Private Helpers

private nonisolated struct LanguageStyle: Sendable {
    let keywords: Set<String>
    let maxKeywordLength: Int
    let slashComment: Bool
    let hashComment: Bool
    let dashComment: Bool
    let singleQuoteString: Bool
    let backtickString: Bool
    let atAttribute: Bool
    let hashAttribute: Bool
    let caseInsensitiveKeywords: Bool
    let stringKeysBeforeColon: Bool

    init(
        keywords: Set<String> = [],
        slashComment: Bool = true,
        hashComment: Bool = false,
        dashComment: Bool = false,
        singleQuoteString: Bool = false,
        backtickString: Bool = false,
        atAttribute: Bool = false,
        hashAttribute: Bool = false,
        caseInsensitiveKeywords: Bool = false,
        stringKeysBeforeColon: Bool = false
    ) {
        self.keywords = keywords
        self.maxKeywordLength = keywords.reduce(0) { max($0, $1.utf8.count) }
        self.slashComment = slashComment
        self.hashComment = hashComment
        self.dashComment = dashComment
        self.singleQuoteString = singleQuoteString
        self.backtickString = backtickString
        self.atAttribute = atAttribute
        self.hashAttribute = hashAttribute
        self.caseInsensitiveKeywords = caseInsensitiveKeywords
        self.stringKeysBeforeColon = stringKeysBeforeColon
    }
}

private nonisolated let swiftStyle = LanguageStyle(keywords: swiftKeywords, atAttribute: true, hashAttribute: true)
private nonisolated let typescriptStyle = LanguageStyle(keywords: typescriptKeywords, singleQuoteString: true, backtickString: true, atAttribute: true)
private nonisolated let pythonStyle = LanguageStyle(keywords: pythonKeywords, slashComment: false, hashComment: true, singleQuoteString: true, atAttribute: true)
private nonisolated let rustStyle = LanguageStyle(keywords: rustKeywords)
private nonisolated let goStyle = LanguageStyle(keywords: goKeywords, singleQuoteString: true, backtickString: true)
private nonisolated let cFamilyStyle = LanguageStyle(keywords: cFamilyKeywords, singleQuoteString: true, atAttribute: true)
private nonisolated let rubyStyle = LanguageStyle(keywords: rubyKeywords, slashComment: false, hashComment: true, singleQuoteString: true, backtickString: true)
private nonisolated let shellStyle = LanguageStyle(keywords: shellKeywords, slashComment: false, hashComment: true, singleQuoteString: true, backtickString: true)
private nonisolated let sqlStyle = LanguageStyle(keywords: sqlKeywords, dashComment: true, singleQuoteString: true, backtickString: true, caseInsensitiveKeywords: true)
private nonisolated let jsonStyle = LanguageStyle(keywords: jsonKeywords, stringKeysBeforeColon: true)
private nonisolated let markupStyle = LanguageStyle(singleQuoteString: true, atAttribute: true)

private nonisolated func languageStyle(for language: SyntaxLanguage) -> LanguageStyle? {
    switch language {
    case .swift: swiftStyle
    case .typescript: typescriptStyle
    case .python: pythonStyle
    case .rust: rustStyle
    case .go: goStyle
    case .cFamily: cFamilyStyle
    case .ruby: rubyStyle
    case .shell: shellStyle
    case .sql: sqlStyle
    case .json: jsonStyle
    case .markup: markupStyle
    case .yaml, .markdown: nil
    }
}

// MARK: - YAML / TOML Tokenizer

private nonisolated func tokenizeYamlLine(_ utf8: UnsafeBufferPointer<UInt8>) -> [SyntaxToken] {
    let count = utf8.count
    let contentEnd = trimTrailingSpaces(utf8, start: 0, end: count)
    var i = skipHorizontalSpaces(utf8, from: 0, end: contentEnd)
    guard i < contentEnd else { return [] }

    // YAML ドキュメント区切り: --- / ...
    if isYamlDocumentMarker(utf8, from: i, end: contentEnd) {
        return [SyntaxToken(kind: .comment, start: i, end: i + 3)]
    }

    // YAML リストマーカー: `- `（ネストした `- - ` も含む）
    var consumedListMarker = false
    while i < contentEnd, utf8[i] == 0x2D {
        let next = i + 1
        if next == contentEnd || isHorizontalSpace(utf8[next]) {
            consumedListMarker = true
            i = skipHorizontalSpaces(utf8, from: next, end: contentEnd)
        } else {
            break
        }
    }
    guard i < contentEnd else { return [] }

    let commentStart = findYamlCommentStart(utf8, from: i, end: contentEnd)
    let codeEnd = trimTrailingSpaces(utf8, start: i, end: commentStart ?? contentEnd)

    var tokens: [SyntaxToken] = []

    if !consumedListMarker, i < codeEnd, utf8[i] == 0x5B, isTomlTableHeader(utf8, start: i, end: codeEnd) {
        tokens.append(SyntaxToken(kind: .attribute, start: i, end: codeEnd))
    } else if let match = matchYamlMappingKey(utf8, from: i, end: codeEnd) {
        tokens.append(SyntaxToken(kind: .property, start: i, end: match.keyEnd))
        let valueStart = skipHorizontalSpaces(utf8, from: match.valueStart, end: codeEnd)
        if valueStart < codeEnd {
            appendYamlValueTokens(utf8, start: valueStart, end: codeEnd, into: &tokens)
        }
    } else if i < codeEnd {
        appendYamlValueTokens(utf8, start: i, end: codeEnd, into: &tokens)
    }

    if let commentStart {
        tokens.append(SyntaxToken(kind: .comment, start: commentStart, end: count))
    }

    return tokens
}

private nonisolated func trimTrailingSpaces(_ utf8: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Int {
    var i = end
    while i > start && (isHorizontalSpace(utf8[i - 1]) || utf8[i - 1] == 0x0D) {
        i -= 1
    }
    return i
}

private nonisolated func isYamlDocumentMarker(_ utf8: UnsafeBufferPointer<UInt8>, from start: Int, end: Int) -> Bool {
    guard start + 3 <= end else { return false }
    let b = utf8[start]
    guard (b == 0x2D || b == 0x2E), utf8[start + 1] == b, utf8[start + 2] == b else { return false }
    return start + 3 == end || isHorizontalSpace(utf8[start + 3])
}

private nonisolated func scanYamlQuotedString(_ utf8: UnsafeBufferPointer<UInt8>, from start: Int, end: Int) -> Int {
    let quote = utf8[start]
    var i = start + 1
    while i < end {
        let b = utf8[i]
        if quote == 0x22, b == 0x5C, i + 1 < end { // \" escape in double quotes
            i += 2
            continue
        }
        if quote == 0x27, b == 0x27, i + 1 < end, utf8[i + 1] == 0x27 { // '' escape in single quotes
            i += 2
            continue
        }
        if b == quote {
            return i + 1
        }
        i += 1
    }
    return end
}

/// クォート外かつ行頭または空白直後に出現する `#` コメント開始位置を返す。
private nonisolated func findYamlCommentStart(_ utf8: UnsafeBufferPointer<UInt8>, from start: Int, end: Int) -> Int? {
    var i = start
    while i < end {
        let b = utf8[i]
        if b == 0x22 || b == 0x27 {
            let atBoundary = (i == start) || isYamlQuoteBoundary(utf8[i - 1])
            if atBoundary {
                i = scanYamlQuotedString(utf8, from: i, end: end)
                continue
            }
        }
        if b == 0x23, (i == start || isHorizontalSpace(utf8[i - 1])) {
            return i
        }
        i += 1
    }
    return nil
}

private nonisolated func isYamlQuoteBoundary(_ b: UInt8) -> Bool {
    isHorizontalSpace(b) || b == 0x3A || b == 0x3D || b == 0x2C || b == 0x5B || b == 0x7B
}

private nonisolated func isTomlTableHeader(
    _ utf8: UnsafeBufferPointer<UInt8>,
    start: Int,
    end: Int
) -> Bool {
    guard end > start + 2, utf8[end - 1] == 0x5D else { return false }

    let isArrayTable = utf8[start + 1] == 0x5B && end > start + 4 && utf8[end - 2] == 0x5D
    let innerStart = isArrayTable ? start + 2 : start + 1
    let innerEnd = isArrayTable ? end - 2 : end - 1
    let trimmedStart = skipHorizontalSpaces(utf8, from: innerStart, end: innerEnd)
    let trimmedEnd = trimTrailingSpaces(utf8, start: trimmedStart, end: innerEnd)
    guard trimmedStart < trimmedEnd else { return false }

    // YAML フロー配列（[1, 2], ["a"], [42] 等）と区別する。
    let firstInner = utf8[trimmedStart]
    if isDigit(firstInner) || firstInner == 0x2D || firstInner == 0x2B {
        return false
    }
    if firstInner == 0x22 || firstInner == 0x27 {
        let qEnd = scanYamlQuotedString(utf8, from: trimmedStart, end: trimmedEnd)
        if qEnd == trimmedEnd {
            return false
        }
    }
    var k = trimmedStart
    while k < trimmedEnd {
        if utf8[k] == 0x2C || utf8[k] == 0x3A { // ',' or ':'
            return false
        }
        k += 1
    }
    return true
}

private nonisolated func yamlMappingValueStart(
    _ utf8: UnsafeBufferPointer<UInt8>,
    after keyEnd: Int,
    end: Int
) -> Int? {
    let sep = skipHorizontalSpaces(utf8, from: keyEnd, end: end)
    guard sep < end else { return nil }
    if utf8[sep] == 0x3A, (sep + 1 == end || isHorizontalSpace(utf8[sep + 1])) {
        return sep + 1
    }
    if utf8[sep] == 0x3D {
        return sep + 1
    }
    return nil
}

private nonisolated func matchYamlMappingKey(
    _ utf8: UnsafeBufferPointer<UInt8>,
    from start: Int,
    end: Int
) -> (keyEnd: Int, valueStart: Int)? {
    guard start < end else { return nil }
    let first = utf8[start]

    // クォート付きキー: "runs-on": ... / 'on': ... / "key" = ...
    if first == 0x22 || first == 0x27 {
        let quoteEnd = scanYamlQuotedString(utf8, from: start, end: end)
        guard quoteEnd > start + 1, utf8[quoteEnd - 1] == first else { return nil }
        guard let valueStart = yamlMappingValueStart(utf8, after: quoteEnd, end: end) else { return nil }
        return (quoteEnd, valueStart)
    }

    // フロー構文や特殊インジケータで始まる行はキーではない
    switch first {
    case 0x5B, 0x5D, 0x7B, 0x7D, 0x2C, 0x26, 0x2A, 0x21, 0x7C, 0x3E, 0x3F, 0x24, 0x23:
        return nil
    default:
        break
    }

    var i = start
    while i < end {
        let b = utf8[i]
        if (b == 0x3A || b == 0x3D), i > start,
           let valueStart = yamlMappingValueStart(utf8, after: i, end: end)
        {
            return (i, valueStart)
        }
        if isHorizontalSpace(b) {
            guard let valueStart = yamlMappingValueStart(utf8, after: i, end: end) else { return nil }
            return (i, valueStart)
        }
        i += 1
    }

    return nil
}

private nonisolated func appendYamlValueTokens(
    _ utf8: UnsafeBufferPointer<UInt8>,
    start: Int,
    end: Int,
    into tokens: inout [SyntaxToken]
) {
    guard start < end else { return }
    let first = utf8[start]

    // クォートされた文字列リテラル
    if first == 0x22 || first == 0x27 {
        let quoteEnd = scanYamlQuotedString(utf8, from: start, end: end)
        if quoteEnd == end {
            tokens.append(SyntaxToken(kind: .string, start: start, end: end))
        }
        return
    }

    // フロー配列・フローマッピング: [...] / {...}
    if first == 0x5B || first == 0x7B {
        appendYamlFlowTokens(utf8, start: start, end: end, into: &tokens)
        return
    }

    // アンカー・エイリアス: &anchor / *alias
    if first == 0x26 || first == 0x2A {
        var i = start + 1
        while i < end && !isHorizontalSpace(utf8[i]) {
            i += 1
        }
        if i > start + 1 {
            tokens.append(SyntaxToken(kind: .attribute, start: start, end: i))
            let rest = skipHorizontalSpaces(utf8, from: i, end: end)
            if rest < end {
                appendYamlValueTokens(utf8, start: rest, end: end, into: &tokens)
            }
        }
        return
    }

    appendYamlPlainScalarToken(utf8, start: start, end: end, into: &tokens)
}

private nonisolated func appendYamlFlowTokens(
    _ utf8: UnsafeBufferPointer<UInt8>,
    start: Int,
    end: Int,
    into tokens: inout [SyntaxToken]
) {
    var i = start
    while i < end {
        let b = utf8[i]
        if isHorizontalSpace(b) || b == 0x5B || b == 0x5D || b == 0x7B || b == 0x7D || b == 0x2C || b == 0x3A || b == 0x3D {
            i += 1
            continue
        }

        if b == 0x22 || b == 0x27 {
            let tokenStart = i
            let tokenEnd = scanYamlQuotedString(utf8, from: tokenStart, end: end)
            let sep = skipHorizontalSpaces(utf8, from: tokenEnd, end: end)
            let isKey = sep < end && (utf8[sep] == 0x3A || utf8[sep] == 0x3D)
            tokens.append(SyntaxToken(kind: isKey ? .property : .string, start: tokenStart, end: tokenEnd))
            i = tokenEnd
            continue
        }

        let tokenStart = i
        while i < end {
            let c = utf8[i]
            if c == 0x2C || c == 0x5D || c == 0x7D || c == 0x5B || c == 0x7B || c == 0x3D {
                break
            }
            if c == 0x3A, (i + 1 == end || isHorizontalSpace(utf8[i + 1]) || utf8[i + 1] == 0x2C || utf8[i + 1] == 0x7D) {
                break
            }
            i += 1
        }
        let tokenEnd = trimTrailingSpaces(utf8, start: tokenStart, end: i)
        guard tokenStart < tokenEnd else { continue }

        let sep = skipHorizontalSpaces(utf8, from: tokenEnd, end: end)
        if sep < end, (utf8[sep] == 0x3A || utf8[sep] == 0x3D) {
            tokens.append(SyntaxToken(kind: .property, start: tokenStart, end: tokenEnd))
        } else {
            appendYamlPlainScalarToken(utf8, start: tokenStart, end: tokenEnd, into: &tokens)
        }
    }
}

private nonisolated func appendYamlPlainScalarToken(
    _ utf8: UnsafeBufferPointer<UInt8>,
    start: Int,
    end: Int,
    into tokens: inout [SyntaxToken]
) {
    if isYamlKeyword(utf8, start: start, end: end) {
        tokens.append(SyntaxToken(kind: .keyword, start: start, end: end))
    } else if isYamlNumber(utf8, start: start, end: end) {
        tokens.append(SyntaxToken(kind: .number, start: start, end: end))
    }
}

private nonisolated func isYamlKeyword(_ utf8: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Bool {
    switch end - start {
    case 1:
        return utf8[start] == 0x7E // '~'
    case 2:
        return (utf8[start] | 0x20) == 0x6E && (utf8[start + 1] | 0x20) == 0x6F // "no"
    case 3:
        return (utf8[start] | 0x20) == 0x79 && (utf8[start + 1] | 0x20) == 0x65 && (utf8[start + 2] | 0x20) == 0x73 // "yes"
    case 4:
        let b0 = utf8[start] | 0x20
        let b1 = utf8[start + 1] | 0x20
        let b2 = utf8[start + 2] | 0x20
        let b3 = utf8[start + 3] | 0x20
        return (b0 == 0x74 && b1 == 0x72 && b2 == 0x75 && b3 == 0x65) // "true"
            || (b0 == 0x6E && b1 == 0x75 && b2 == 0x6C && b3 == 0x6C) // "null"
    case 5:
        return (utf8[start] | 0x20) == 0x66
            && (utf8[start + 1] | 0x20) == 0x61
            && (utf8[start + 2] | 0x20) == 0x6C
            && (utf8[start + 3] | 0x20) == 0x73
            && (utf8[start + 4] | 0x20) == 0x65 // "false"
    default:
        return false
    }
}

private nonisolated func isYamlNumber(_ utf8: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Bool {
    guard start < end else { return false }
    var i = start
    if utf8[i] == 0x2D || utf8[i] == 0x2B { // '-' or '+'
        i += 1
        guard i < end else { return false }
    }

    // 0x... / 0o... / 0b...
    if utf8[i] == 0x30, i + 2 <= end {
        let prefix = utf8[i + 1]
        if prefix == 0x78 || prefix == 0x58 { // hex
            return isRadixDigits(utf8, start: i + 2, end: end, predicate: isHexDigit)
        }
        if prefix == 0x6F || prefix == 0x4F { // octal
            return isRadixDigits(utf8, start: i + 2, end: end, predicate: { $0 >= 0x30 && $0 <= 0x37 })
        }
        if prefix == 0x62 || prefix == 0x42 { // binary
            return isRadixDigits(utf8, start: i + 2, end: end, predicate: { $0 == 0x30 || $0 == 0x31 })
        }
    }

    var hasDigits = false
    var hasDot = false
    var hasExponent = false

    while i < end {
        let b = utf8[i]
        if isDigit(b) {
            hasDigits = true
        } else if b == 0x5F { // '_'
            guard hasDigits, i + 1 < end, isDigit(utf8[i + 1]) else { return false }
        } else if b == 0x2E { // '.'
            guard !hasDot, !hasExponent, hasDigits, i + 1 < end, isDigit(utf8[i + 1]) else {
                return false
            }
            hasDot = true
        } else if b == 0x65 || b == 0x45 { // 'e' / 'E'
            guard hasDigits, !hasExponent else { return false }
            hasExponent = true
            hasDigits = false
            if i + 1 < end, (utf8[i + 1] == 0x2B || utf8[i + 1] == 0x2D) {
                i += 1
            }
        } else {
            return false
        }
        i += 1
    }

    return hasDigits
}

private nonisolated func isRadixDigits(
    _ utf8: UnsafeBufferPointer<UInt8>,
    start: Int,
    end: Int,
    predicate: (UInt8) -> Bool
) -> Bool {
    guard start < end else { return false }
    var hasDigit = false
    var i = start
    while i < end {
        let b = utf8[i]
        if predicate(b) {
            hasDigit = true
        } else if b == 0x5F {
            guard hasDigit, i + 1 < end, predicate(utf8[i + 1]) else { return false }
        } else {
            return false
        }
        i += 1
    }
    return hasDigit
}

private nonisolated func tokenizeMarkdownLine(_ utf8: UnsafeBufferPointer<UInt8>) -> [SyntaxToken] {
    let count = utf8.count
    var i = skipHorizontalSpaces(utf8, from: 0, end: count)
    guard i < count else { return [] }

    // Heading: # ...
    if utf8[i] == 0x23 {
        return [SyntaxToken(kind: .keyword, start: i, end: count)]
    }
    // Blockquote: > ...
    if utf8[i] == 0x3E {
        return [SyntaxToken(kind: .comment, start: i, end: count)]
    }
    // Code fence: ```...
    if i + 2 < count, utf8[i] == 0x60, utf8[i + 1] == 0x60, utf8[i + 2] == 0x60 {
        return [SyntaxToken(kind: .comment, start: i, end: count)]
    }

    // Inline code spans: `...`
    var tokens: [SyntaxToken] = []
    while i < count {
        if utf8[i] == 0x60 {
            let start = i
            i += 1
            while i < count && utf8[i] != 0x60 {
                i += 1
            }
            if i < count {
                i += 1
                tokens.append(SyntaxToken(kind: .string, start: start, end: i))
            }
            continue
        }
        i += 1
    }
    return tokens
}

@inline(__always)
private nonisolated func isHorizontalSpace(_ b: UInt8) -> Bool {
    b == 0x20 || b == 0x09
}

@inline(__always)
private nonisolated func skipHorizontalSpaces(_ utf8: UnsafeBufferPointer<UInt8>, from start: Int, end: Int) -> Int {
    var i = start
    while i < end && isHorizontalSpace(utf8[i]) {
        i += 1
    }
    return i
}

@inline(__always)
private nonisolated func isDigit(_ b: UInt8) -> Bool {
    b >= 0x30 && b <= 0x39
}

@inline(__always)
private nonisolated func isHexDigit(_ b: UInt8) -> Bool {
    isDigit(b) || (b >= 0x61 && b <= 0x66) || (b >= 0x41 && b <= 0x46)
}

@inline(__always)
private nonisolated func isIdentStart(_ b: UInt8) -> Bool {
    (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F || b == 0x24
}

@inline(__always)
private nonisolated func isIdentContinue(_ b: UInt8) -> Bool {
    isIdentStart(b) || isDigit(b)
}

@inline(__always)
private nonisolated func isNumberContinue(_ b: UInt8) -> Bool {
    isHexDigit(b) || b == 0x2E || b == 0x5F || b == 0x78 || b == 0x58
}

@inline(__always)
private nonisolated func isUpperStartOrConstant(_ utf8: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Bool {
    let first = utf8[start]
    guard first >= 0x41 && first <= 0x5A else { return false }
    // Require at least 2 chars so single-letter generic/variable names aren't over-colored.
    return (end - start) >= 2
}

@inline(__always)
private nonisolated func nextNonSpaceByte(_ utf8: UnsafeBufferPointer<UInt8>, from index: Int) -> UInt8 {
    let j = skipHorizontalSpaces(utf8, from: index, end: utf8.count)
    return j < utf8.count ? utf8[j] : 0
}

// MARK: - Keyword Tables

private nonisolated let swiftKeywords: Set<String> = [
    "actor", "as", "async", "await", "break", "case", "catch", "class", "continue",
    "default", "defer", "do", "else", "enum", "extension", "fallthrough", "false",
    "fileprivate", "for", "func", "guard", "if", "import", "in", "init", "inout",
    "internal", "is", "let", "nil", "nonisolated", "open", "operator", "override",
    "private", "protocol", "public", "repeat", "rethrows", "return", "self", "Self",
    "some", "any", "static", "struct", "subscript", "super", "switch", "throw",
    "throws", "true", "try", "typealias", "var", "weak", "where", "while", "mutating",
    "sending", "consuming", "borrowing", "isolated",
]

private nonisolated let typescriptKeywords: Set<String> = [
    "as", "async", "await", "break", "case", "catch", "class", "const", "continue",
    "debugger", "default", "delete", "do", "else", "enum", "export", "extends",
    "false", "finally", "for", "from", "function", "if", "implements", "import",
    "in", "instanceof", "interface", "keyof", "let", "new", "null", "of", "private",
    "protected", "public", "readonly", "return", "satisfies", "static", "super",
    "switch", "this", "throw", "true", "try", "type", "typeof", "undefined", "var",
    "void", "while", "yield",
]

private nonisolated let pythonKeywords: Set<String> = [
    "and", "as", "assert", "async", "await", "break", "class", "continue", "def",
    "del", "elif", "else", "except", "False", "finally", "for", "from", "global",
    "if", "import", "in", "is", "lambda", "None", "nonlocal", "not", "or", "pass",
    "raise", "return", "True", "try", "while", "with", "yield",
]

private nonisolated let rustKeywords: Set<String> = [
    "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else",
    "enum", "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop",
    "match", "mod", "move", "mut", "pub", "ref", "return", "self", "Self", "static",
    "struct", "super", "trait", "true", "type", "unsafe", "use", "where", "while",
]

private nonisolated let goKeywords: Set<String> = [
    "break", "case", "chan", "const", "continue", "default", "defer", "else",
    "fallthrough", "false", "for", "func", "go", "goto", "if", "import", "interface",
    "map", "nil", "package", "range", "return", "select", "struct", "switch", "true",
    "type", "var",
]

private nonisolated let cFamilyKeywords: Set<String> = [
    "abstract", "auto", "bool", "break", "case", "catch", "char", "class", "const",
    "constexpr", "continue", "default", "do", "double", "else", "enum", "explicit",
    "extern", "false", "final", "float", "for", "if", "implements", "import",
    "inline", "int", "interface", "long", "namespace", "new", "nil", "NO", "null",
    "nullptr", "override", "package", "private", "protected", "public", "return",
    "short", "signed", "sizeof", "static", "struct", "super", "switch", "template",
    "this", "throw", "throws", "true", "try", "typedef", "typename", "unsigned",
    "using", "val", "var", "virtual", "void", "volatile", "while", "YES",
]

private nonisolated let rubyKeywords: Set<String> = [
    "alias", "and", "begin", "break", "case", "class", "def", "do", "else", "elsif",
    "end", "ensure", "false", "for", "if", "in", "module", "next", "nil", "not",
    "or", "redo", "rescue", "retry", "return", "self", "super", "then", "true",
    "undef", "unless", "until", "when", "while", "yield",
]

private nonisolated let shellKeywords: Set<String> = [
    "case", "do", "done", "elif", "else", "esac", "export", "fi", "for", "function",
    "if", "in", "local", "readonly", "return", "set", "then", "unset", "until", "while",
]

private nonisolated let sqlKeywords: Set<String> = [
    "ADD", "ALL", "ALTER", "AND", "AS", "ASC", "BETWEEN", "BY", "CASE", "CREATE",
    "DELETE", "DESC", "DISTINCT", "DROP", "ELSE", "END", "EXISTS", "FALSE", "FROM",
    "GROUP", "HAVING", "IN", "INDEX", "INNER", "INSERT", "INTO", "IS", "JOIN",
    "LEFT", "LIMIT", "NOT", "NULL", "OFFSET", "ON", "OR", "ORDER", "OUTER",
    "PRIMARY", "REFERENCES", "RIGHT", "SELECT", "SET", "TABLE", "THEN", "TRUE",
    "UNION", "UNIQUE", "UPDATE", "VALUES", "WHEN", "WHERE", "WITH",
]

private nonisolated let jsonKeywords: Set<String> = ["true", "false", "null"]
