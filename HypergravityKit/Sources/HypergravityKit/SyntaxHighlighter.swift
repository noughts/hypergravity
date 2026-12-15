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
        switch ext {
        case "swift":
            return .swift
        case "ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs":
            return .typescript
        case "py", "pyi":
            return .python
        case "rs":
            return .rust
        case "go":
            return .go
        case "c", "h", "cc", "cpp", "cxx", "hpp", "m", "mm", "java", "kt", "kts", "cs":
            return .cFamily
        case "rb":
            return .ruby
        case "sh", "bash", "zsh":
            return .shell
        case "sql":
            return .sql
        case "json", "jsonc", "xcstrings":
            return .json
        case "yml", "yaml", "toml":
            return .yaml
        case "html", "htm", "xml", "svg", "plist", "css", "scss":
            return .markup
        case "md", "markdown":
            return .markdown
        default:
            break
        }
    }

    let lowerName = fileName.lowercased()
    if lowerName == "dockerfile" || lowerName == "makefile" {
        return .shell
    }
    return nil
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

        guard let style = languageStyle(for: language) else {
            return tokenizeMarkdownLine(utf8)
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
                } else if style.identKeysBeforeColon && nextByte == 0x3A {
                    tokens.append(SyntaxToken(kind: .property, start: start, end: i))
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
    let utf8View = line.utf8
    var cursor = utf8View.startIndex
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

    return attributed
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

/// Diff 行描画用のキャッシュ付きシンタックスハイライト。
@MainActor
func cachedHighlightedCodeLine(_ line: String, language: SyntaxLanguage?) -> AttributedString {
    guard !line.isEmpty else { return emptyLineAttributedString }
    guard let language else { return AttributedString(line) }
    return highlightedLineCache.getOrInsert(HighlightedLineCacheKey(language: language, line: line)) {
        highlightCodeLine(line, language: language)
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
    let identKeysBeforeColon: Bool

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
        stringKeysBeforeColon: Bool = false,
        identKeysBeforeColon: Bool = false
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
        self.identKeysBeforeColon = identKeysBeforeColon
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
private nonisolated let yamlStyle = LanguageStyle(keywords: yamlKeywords, slashComment: false, hashComment: true, singleQuoteString: true, identKeysBeforeColon: true)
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
    case .yaml: yamlStyle
    case .markup: markupStyle
    case .markdown: nil
    }
}

private nonisolated func tokenizeMarkdownLine(_ utf8: UnsafeBufferPointer<UInt8>) -> [SyntaxToken] {
    let count = utf8.count
    var i = 0
    while i < count && (utf8[i] == 0x20 || utf8[i] == 0x09) {
        i += 1
    }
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
private nonisolated func isDigit(_ b: UInt8) -> Bool {
    b >= 0x30 && b <= 0x39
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
    isDigit(b) || b == 0x2E || b == 0x5F || b == 0x78 || b == 0x58
        || (b >= 0x61 && b <= 0x66) || (b >= 0x41 && b <= 0x46)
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
    var j = index
    while j < utf8.count && (utf8[j] == 0x20 || utf8[j] == 0x09) {
        j += 1
    }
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

private nonisolated let yamlKeywords: Set<String> = ["true", "false", "null", "yes", "no"]
