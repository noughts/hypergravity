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

    private func sliceUTF8(_ string: String, start: Int, end: Int) -> String {
        let utf8 = string.utf8
        let s = utf8.index(utf8.startIndex, offsetBy: start)
        let e = utf8.index(utf8.startIndex, offsetBy: end)
        return String(string[s..<e])
    }
}
