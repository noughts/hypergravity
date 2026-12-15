import Foundation
import SwiftUI
import Testing
@testable import HypergravityKit

@Suite
struct SyntaxHighlighterTests {
    @Test func detectsLanguageFromExtensionAndFilename() {
        #expect(syntaxLanguage(forPath: "/repo/Sources/App.swift") == .swift)
        #expect(syntaxLanguage(forPath: "web/repository/src/areaSpotGuideArticles.ts") == .typescript)
        #expect(syntaxLanguage(forPath: "Component.tsx") == .typescript)
        #expect(syntaxLanguage(forPath: "script.py") == .python)
        #expect(syntaxLanguage(forPath: "Cargo.toml") == .yaml)
        #expect(syntaxLanguage(forPath: "Localizable.xcstrings") == .json)
        #expect(syntaxLanguage(forPath: "README.md") == .markdown)
        #expect(syntaxLanguage(forPath: "Dockerfile") == .shell)
        #expect(syntaxLanguage(forPath: "notes.txt") == nil)
    }

    @Test func tokenizesTypeScriptDiffLine() {
        let line = "const pinned = placesSeasonalGuidesFirst ? await seasonalGuidePins([scope]) : [];"
        let tokens = tokenizeCodeLine(line, language: .typescript)
        let extracted = tokens.map { ($0.kind, sliceUTF8(line, start: $0.start, end: $0.end)) }

        #expect(extracted.contains { $0.0 == .keyword && $0.1 == "const" })
        #expect(extracted.contains { $0.0 == .keyword && $0.1 == "await" })
        #expect(extracted.contains { $0.0 == .call && $0.1 == "seasonalGuidePins" })
    }

    @Test func tokenizesSwiftAttributesCommentsStringsAndTypes() {
        let line = #"@MainActor func greet(name: String) -> Int { return 42 } // 日本語コメント"#
        let tokens = tokenizeCodeLine(line, language: .swift)
        let extracted = tokens.map { ($0.kind, sliceUTF8(line, start: $0.start, end: $0.end)) }

        #expect(extracted.contains { $0.0 == .attribute && $0.1 == "@MainActor" })
        #expect(extracted.contains { $0.0 == .keyword && $0.1 == "func" })
        #expect(extracted.contains { $0.0 == .call && $0.1 == "greet" })
        #expect(extracted.contains { $0.0 == .type && $0.1 == "String" })
        #expect(extracted.contains { $0.0 == .type && $0.1 == "Int" })
        #expect(extracted.contains { $0.0 == .keyword && $0.1 == "return" })
        #expect(extracted.contains { $0.0 == .number && $0.1 == "42" })
        #expect(extracted.contains { $0.0 == .comment && $0.1 == "// 日本語コメント" })
    }

    @Test func tokenizesJsonKeysAndValues() {
        let line = #"  "count": 123, "enabled": true, "label": "こんにちは \"世界\"" "#
        let tokens = tokenizeCodeLine(line, language: .json)
        let extracted = tokens.map { ($0.kind, sliceUTF8(line, start: $0.start, end: $0.end)) }

        #expect(extracted.contains { $0.0 == .property && $0.1 == #""count""# })
        #expect(extracted.contains { $0.0 == .number && $0.1 == "123" })
        #expect(extracted.contains { $0.0 == .property && $0.1 == #""enabled""# })
        #expect(extracted.contains { $0.0 == .keyword && $0.1 == "true" })
        #expect(extracted.contains { $0.0 == .property && $0.1 == #""label""# })
        #expect(extracted.contains { $0.0 == .string && $0.1 == #""こんにちは \"世界\"""# })
    }

    @Test func tokenizesYamlHyphenatedKeysAndPlainScalars() {
        assertYamlTokens([
            ("jobs:", [(.property, "jobs")]),
            ("  egress-proxy:", [(.property, "egress-proxy")]),
            ("    if: ${{ !inputs.save-build-cache }}", [(.property, "if")]),
            ("    runs-on: ubuntu-latest", [(.property, "runs-on")]),
            ("    runs-on: ubuntu-24.04-arm", [(.property, "runs-on")]),
            ("        working-directory: web/api", [(.property, "working-directory")]),
            ("    url: https://example.com/path#anchor", [(.property, "url")]),
            ("  - ubuntu-24.04-arm", []),
        ])
    }

    @Test func tokenizesYamlValuesCommentsFlowsAndToml() {
        assertYamlTokens([
            (
                #"  - name: "Run tests #1" # inline comment"#,
                [(.property, "name"), (.string, #""Run tests #1""#), (.comment, "# inline comment")]
            ),
            (
                "  timeout-minutes: 15",
                [(.property, "timeout-minutes"), (.number, "15")]
            ),
            (
                "  fail-fast: false",
                [(.property, "fail-fast"), (.keyword, "false")]
            ),
            (
                #"  ports: [80, 443, "8080"]"#,
                [(.property, "ports"), (.number, "80"), (.number, "443"), (.string, #""8080""#)]
            ),
            (
                #"  env: { NODE_ENV: "production", DEBUG: false, PORT: 3000 }"#,
                [
                    (.property, "env"),
                    (.property, "NODE_ENV"),
                    (.string, #""production""#),
                    (.property, "DEBUG"),
                    (.keyword, "false"),
                    (.property, "PORT"),
                    (.number, "3000"),
                ]
            ),
            (
                "  'on': &defaults",
                [(.property, "'on'"), (.attribute, "&defaults")]
            ),
            (
                "  - 42",
                [(.number, "42")]
            ),
            (
                "  # full line comment",
                [(.comment, "# full line comment")]
            ),
            (
                "[dependencies]",
                [(.attribute, "[dependencies]")]
            ),
            (
                #"serde = { version = "1.0", features = ["derive"] }"#,
                [
                    (.property, "serde"),
                    (.property, "version"),
                    (.string, #""1.0""#),
                    (.property, "features"),
                    (.string, #""derive""#),
                ]
            ),
            (
                #"edition = "2024" # rust"#,
                [(.property, "edition"), (.string, #""2024""#), (.comment, "# rust")]
            ),
        ])
    }

    @Test func skipsMinifiedLinesExceedingMaxBytes() {
        let longLine = "const x = " + String(repeating: "1 + ", count: 600) + "0;"
        #expect(tokenizeCodeLine(longLine, language: .typescript).isEmpty)
        let attributed = highlightCodeLine(longLine, language: .typescript)
        #expect(String(attributed.characters) == longLine)
    }

    @Test func highlightCodeLinePreservesUnicodeAndSetsNoFontAttribute() {
        let line = #"let message = "こんにちは、\(name)!" // 挨拶"#
        let attributed = highlightCodeLine(line, language: .swift)

        #expect(String(attributed.characters) == line)
        var coloredRunCount = 0
        for run in attributed.runs {
            #expect(run.font == nil)
            if run.foregroundColor != nil {
                coloredRunCount += 1
            }
        }
        #expect(coloredRunCount >= 3)
    }

    @Test func emptyLineReturnsSingleSpace() {
        let attributed = highlightCodeLine("", language: .swift)
        #expect(String(attributed.characters) == " ")
    }

    @Test @MainActor func cachedHighlightedCodeLineMatchesUncachedResult() {
        let line = "const pinned = await seasonalGuidePins([scope]);"
        let first = cachedHighlightedCodeLine(line, language: .typescript)
        let second = cachedHighlightedCodeLine(line, language: .typescript)
        let expected = highlightCodeLine(line, language: .typescript)

        #expect(first == expected)
        #expect(second == expected)
    }

    @Test func detectsLanguageFromCodeFenceInfoString() {
        #expect(syntaxLanguage(forCodeFence: "swift") == .swift)
        #expect(syntaxLanguage(forCodeFence: "  Swift title=\"App.swift\"  ") == .swift)
        #expect(syntaxLanguage(forCodeFence: "typescript") == .typescript)
        #expect(syntaxLanguage(forCodeFence: "javascript") == .typescript)
        #expect(syntaxLanguage(forCodeFence: "python") == .python)
        #expect(syntaxLanguage(forCodeFence: "rust") == .rust)
        #expect(syntaxLanguage(forCodeFence: "golang") == .go)
        #expect(syntaxLanguage(forCodeFence: "c++") == .cFamily)
        #expect(syntaxLanguage(forCodeFence: "kotlin") == .cFamily)
        #expect(syntaxLanguage(forCodeFence: "bash") == .shell)
        #expect(syntaxLanguage(forCodeFence: "zsh") == .shell)
        #expect(syntaxLanguage(forCodeFence: "postgresql") == .sql)
        #expect(syntaxLanguage(forCodeFence: "json") == .json)
        #expect(syntaxLanguage(forCodeFence: "yaml") == .yaml)
        #expect(syntaxLanguage(forCodeFence: "markdown") == .markdown)
        #expect(syntaxLanguage(forCodeFence: "") == nil)
        #expect(syntaxLanguage(forCodeFence: "plaintext") == nil)
    }

    @Test func highlightCodeBlockPreservesMultilineTextBlankLinesAndSetsNoFontAttribute() {
        let code = """
        #Preview("深大寺") {

            let count = 1 // 件数
        }
        """
        let attributed = highlightCodeBlock(code, language: .swift)

        #expect(String(attributed.characters) == code)
        var coloredRunCount = 0
        for run in attributed.runs {
            #expect(run.font == nil)
            if run.foregroundColor != nil {
                coloredRunCount += 1
            }
        }
        #expect(coloredRunCount >= 5)
    }

    @Test func highlightCodeBlockEmptyReturnsEmptyString() {
        let attributed = highlightCodeBlock("", language: .swift)
        #expect(String(attributed.characters).isEmpty)
    }

    @Test @MainActor func cachedHighlightedCodeBlockMatchesUncachedResult() {
        let code = "let x = 1\nreturn x"
        let first = cachedHighlightedCodeBlock(code, language: .swift)
        let second = cachedHighlightedCodeBlock(code, language: .swift)
        let expected = highlightCodeBlock(code, language: .swift)

        #expect(first == expected)
        #expect(second == expected)
    }

    private func assertYamlTokens(
        _ cases: [(String, [(SyntaxTokenKind, String)])],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for (line, expected) in cases {
            let actual = tokenizeCodeLine(line, language: .yaml)
                .map { ($0.kind, sliceUTF8(line, start: $0.start, end: $0.end)) }
            #expect(actual.count == expected.count, "line: \(line), actual: \(actual)", sourceLocation: sourceLocation)
            for (lhs, rhs) in zip(actual, expected) {
                #expect(lhs.0 == rhs.0 && lhs.1 == rhs.1, "line: \(line)", sourceLocation: sourceLocation)
            }
        }
    }

    private func sliceUTF8(_ string: String, start: Int, end: Int) -> String {
        let utf8 = string.utf8
        let s = utf8.index(utf8.startIndex, offsetBy: start)
        let e = utf8.index(utf8.startIndex, offsetBy: end)
        return String(string[s..<e])
    }
}
