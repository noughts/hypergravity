import Foundation
import Testing
@testable import HypergravityKit

@Suite
struct FileDiffTests {
    @Test func splitDiffLinesHandlesTrailingNewlineCRLFAndEmpty() {
        #expect(splitDiffLines("") == [])
        #expect(splitDiffLines("a") == ["a"])
        #expect(splitDiffLines("a\nb\n") == ["a", "b"])
        #expect(splitDiffLines("a\r\nb\r\n") == ["a", "b"])
        #expect(splitDiffLines("a\n\nb\n") == ["a", "", "b"])
    }

    @Test func computeFileDiffForNewFileMarksAllLinesAdded() {
        let diff = ACPFileDiff(
            path: "/repo/notes.txt",
            oldText: nil,
            newText: "Line 1\nLine 2\n"
        )
        let computed = computeFileDiff(diff)

        #expect(computed.isNewFile)
        #expect(computed.hasChanges)
        #expect(computed.addedCount == 2)
        #expect(computed.removedCount == 0)
        #expect(computed.hunks.count == 1)
        #expect(computed.hunks[0].header == "@@ -0,0 +1,2 @@")
        #expect(computed.hunks[0].lines.map(\.kind) == [.added, .added])
        #expect(computed.hunks[0].lines.map(\.oldLineNumber) == [nil, nil])
        #expect(computed.hunks[0].lines.map(\.newLineNumber) == [1, 2])
        #expect(computed.hunks[0].lines.map(\.text) == ["Line 1", "Line 2"])
    }

    @Test func computeFileDiffForEmptyNewFileHasNoChanges() {
        let diff = ACPFileDiff(path: "/repo/empty.txt", oldText: nil, newText: "")
        let computed = computeFileDiff(diff)

        #expect(computed.isNewFile)
        #expect(!computed.hasChanges)
        #expect(computed.hunks.isEmpty)
    }

    @Test func computeFileDiffForUnchangedFileHasNoHunks() {
        let diff = ACPFileDiff(path: "/repo/same.swift", oldText: "a\nb\n", newText: "a\nb\n")
        let computed = computeFileDiff(diff)

        #expect(!computed.isNewFile)
        #expect(!computed.hasChanges)
        #expect(computed.addedCount == 0)
        #expect(computed.removedCount == 0)
        #expect(computed.hunks.isEmpty)
    }

    @Test func computeFileDiffSplitsDistantChangesIntoSeparateHunks() {
        let oldLines = (1...20).map { "let line\($0) = \($0)" }
        var newLines = oldLines
        newLines[1] = "let line2 = 200"
        newLines[18] = "let line19 = 1900"

        let diff = ACPFileDiff(
            path: "/repo/multi.swift",
            oldText: oldLines.joined(separator: "\n") + "\n",
            newText: newLines.joined(separator: "\n") + "\n"
        )
        let computed = computeFileDiff(diff, contextLines: 2)

        #expect(computed.addedCount == 2)
        #expect(computed.removedCount == 2)
        #expect(computed.hunks.count == 2)

        let first = computed.hunks[0]
        #expect(first.oldStart == 1)
        #expect(first.newStart == 1)
        #expect(first.lines.contains(where: { $0.kind == .removed && $0.text == "let line2 = 2" && $0.oldLineNumber == 2 }))
        #expect(first.lines.contains(where: { $0.kind == .added && $0.text == "let line2 = 200" && $0.newLineNumber == 2 }))

        let second = computed.hunks[1]
        #expect(second.oldStart == 17)
        #expect(second.newStart == 17)
        #expect(second.lines.contains(where: { $0.kind == .removed && $0.text == "let line19 = 19" && $0.oldLineNumber == 19 }))
        #expect(second.lines.contains(where: { $0.kind == .added && $0.text == "let line19 = 1900" && $0.newLineNumber == 19 }))
    }

    @Test func computeFileDiffFallsBackWhenExceedingMyersBudget() {
        let oldText = (1...10).map { "old \($0)" }.joined(separator: "\n")
        let newText = (1...10).map { "new \($0)" }.joined(separator: "\n")
        let computed = computeFileDiff(
            ACPFileDiff(path: "/repo/big.txt", oldText: oldText, newText: newText),
            maxMyersLineBudget: 4
        )

        #expect(computed.removedCount == 10)
        #expect(computed.addedCount == 10)
        #expect(computed.hunks.count == 1)
        #expect(computed.hunks[0].lines.prefix(10).allSatisfy { $0.kind == .removed })
        #expect(computed.hunks[0].lines.suffix(10).allSatisfy { $0.kind == .added })
    }

    @Test func consolidateFileDiffsMergesSamePathPreservingOrderAndInitialOldText() {
        let diffs = [
            ACPFileDiff(path: "/repo/A.swift", oldText: "v1\n", newText: "v2\n"),
            ACPFileDiff(path: "/repo/B.swift", oldText: nil, newText: "new1\n"),
            ACPFileDiff(path: "/repo/A.swift", oldText: "v2\n", newText: "v3\n"),
            ACPFileDiff(path: "/repo/B.swift", oldText: "new1\n", newText: "new2\n")
        ]

        let merged = consolidateFileDiffs(diffs)
        #expect(merged == [
            ACPFileDiff(path: "/repo/A.swift", oldText: "v1\n", newText: "v3\n"),
            ACPFileDiff(path: "/repo/B.swift", oldText: nil, newText: "new2\n")
        ])
    }

    @Test func truncateDiffHunksCapsLineCountAndCountsHiddenLines() {
        let diff = ACPFileDiff(
            path: "/repo/new.txt",
            oldText: nil,
            newText: (1...30).map { "line \($0)" }.joined(separator: "\n")
        )
        let computed = computeFileDiff(diff)
        let truncated = truncateDiffHunks(computed.hunks, maxLines: 10)

        #expect(truncated.hunks.count == 1)
        #expect(truncated.hunks[0].lines.count == 10)
        #expect(truncated.hiddenLineCount == 20)
    }

    @Test func formatDiffLineNumberRightAlignsAndPadsNil() {
        #expect(formatDiffLineNumber(3, digits: 3) == "  3")
        #expect(formatDiffLineNumber(42, digits: 3) == " 42")
        #expect(formatDiffLineNumber(123, digits: 3) == "123")
        #expect(formatDiffLineNumber(nil, digits: 3) == "   ")
    }

    @Test func parseToolCallTreatsEmptyRawOutputObjectAsNilOutputText() {
        let json = """
        {
          "jsonrpc": "2.0",
          "method": "session/update",
          "params": {
            "sessionId": "s-1",
            "update": {
              "sessionUpdate": "tool_call_update",
              "toolCallId": "call-diff",
              "name": "edit_file",
              "status": "completed",
              "rawOutput": {},
              "content": [
                {
                  "type": "diff",
                  "path": "/repo/A.swift",
                  "oldText": "a\\n",
                  "newText": "b\\n"
                }
              ]
            }
          }
        }
        """
        guard case .sessionUpdate(_, .toolCallUpdate(let state)) = parseACPMessage(from: Data(json.utf8)) else {
            Issue.record("Expected toolCallUpdate")
            return
        }
        #expect(state.outputText == nil)
        #expect(state.diffs == [ACPFileDiff(path: "/repo/A.swift", oldText: "a\n", newText: "b\n")])
    }

    @Test func buildDiffRenderRowsFlattensHunksWithOptionalHeaders() {
        let line1 = ComputedFileDiffLine(id: 0, kind: .context, oldLineNumber: 10, newLineNumber: 10, text: "let a = 1")
        let line2 = ComputedFileDiffLine(id: 1, kind: .added, oldLineNumber: nil, newLineNumber: 11, text: "let b = 2")
        let hunk = ComputedFileDiffHunk(id: 0, oldStart: 10, oldCount: 1, newStart: 10, newCount: 2, lines: [line1, line2])

        let withHeaders = buildDiffRenderRows(hunks: [hunk], showHunkHeaders: true)
        #expect(withHeaders == [.hunkHeader("@@ -10,1 +10,2 @@"), .code(line1), .code(line2)])

        let withoutHeaders = buildDiffRenderRows(hunks: [hunk], showHunkHeaders: false)
        #expect(withoutHeaders == [.code(line1), .code(line2)])
    }
}
