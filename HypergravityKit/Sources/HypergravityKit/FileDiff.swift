import Foundation

nonisolated enum ComputedFileDiffLineKind: Equatable, Hashable, Sendable {
    case context
    case added
    case removed
}

nonisolated struct ComputedFileDiffLine: Identifiable, Equatable, Hashable, Sendable {
    let id: Int
    let kind: ComputedFileDiffLineKind
    let oldLineNumber: Int?
    let newLineNumber: Int?
    let text: String
}

nonisolated struct ComputedFileDiffHunk: Identifiable, Equatable, Hashable, Sendable {
    let id: Int
    let oldStart: Int
    let oldCount: Int
    let newStart: Int
    let newCount: Int
    let lines: [ComputedFileDiffLine]

    var header: String {
        "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@"
    }
}

nonisolated struct ComputedFileDiff: Identifiable, Equatable, Hashable, Sendable {
    let path: String
    let isNewFile: Bool
    let addedCount: Int
    let removedCount: Int
    let hunks: [ComputedFileDiffHunk]

    var id: String { path }

    var hasChanges: Bool {
        addedCount > 0 || removedCount > 0
    }

    var totalDisplayLines: Int {
        hunks.reduce(0) { $0 + $1.lines.count }
    }

    var maxLineNumberDigits: Int {
        guard let last = hunks.last else { return 1 }
        let maxOld = last.oldCount > 0 ? last.oldStart + last.oldCount - 1 : 0
        let maxNew = last.newCount > 0 ? last.newStart + last.newCount - 1 : 0
        return max(1, String(max(1, max(maxOld, maxNew))).count)
    }
}

/// テキストを行単位に分割する。末尾の改行による空要素は含めない。
nonisolated func splitDiffLines(_ text: String) -> [String] {
    guard !text.isEmpty else { return [] }
    let normalized = text.utf8.contains(UInt8(ascii: "\r"))
        ? text.replacingOccurrences(of: "\r\n", with: "\n")
        : text
    var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if normalized.hasSuffix("\n"), lines.last == "" {
        lines.removeLast()
    }
    return lines
}

/// `ACPFileDiff` から行単位の unified diff 相当の Hunk 一覧を計算する。
nonisolated func computeFileDiff(
    _ diff: ACPFileDiff,
    contextLines: Int = 3,
    maxMyersLineBudget: Int = 4_000
) -> ComputedFileDiff {
    let newLines = splitDiffLines(diff.newText)

    guard let oldText = diff.oldText else {
        guard !newLines.isEmpty else {
            return ComputedFileDiff(
                path: diff.path,
                isNewFile: true,
                addedCount: 0,
                removedCount: 0,
                hunks: []
            )
        }
        let lines = newLines.enumerated().map { index, text in
            ComputedFileDiffLine(
                id: index,
                kind: .added,
                oldLineNumber: nil,
                newLineNumber: index + 1,
                text: text
            )
        }
        let hunk = ComputedFileDiffHunk(
            id: 0,
            oldStart: 0,
            oldCount: 0,
            newStart: 1,
            newCount: newLines.count,
            lines: lines
        )
        return ComputedFileDiff(
            path: diff.path,
            isNewFile: true,
            addedCount: newLines.count,
            removedCount: 0,
            hunks: [hunk]
        )
    }

    let oldLines = splitDiffLines(oldText)
    if oldLines == newLines {
        return ComputedFileDiff(
            path: diff.path,
            isNewFile: false,
            addedCount: 0,
            removedCount: 0,
            hunks: []
        )
    }

    let clampedContext = max(0, contextLines)
    let result = buildDiffOperations(
        oldLines: oldLines,
        newLines: newLines,
        contextLines: clampedContext,
        maxMyersLineBudget: maxMyersLineBudget
    )
    let hunks = buildDiffHunks(from: result.ops, contextLines: clampedContext)

    return ComputedFileDiff(
        path: diff.path,
        isNewFile: false,
        addedCount: result.addedCount,
        removedCount: result.removedCount,
        hunks: hunks
    )
}

/// 複数のツール呼び出しに含まれる同一ファイルの Diff を順序を保って統合する。
/// 同じパスが複数回編集された場合は最初の `oldText` と最後の `newText` を採用する。
nonisolated func consolidateFileDiffs(_ diffs: [ACPFileDiff]) -> [ACPFileDiff] {
    var orderedPaths: [String] = []
    var byPath: [String: ACPFileDiff] = [:]

    for diff in diffs {
        if let existing = byPath[diff.path] {
            byPath[diff.path] = ACPFileDiff(
                path: diff.path,
                oldText: existing.oldText,
                newText: diff.newText
            )
        } else {
            orderedPaths.append(diff.path)
            byPath[diff.path] = diff
        }
    }

    return orderedPaths.compactMap { byPath[$0] }
}

/// ツール呼び出し配列から表示対象の `ACPFileDiff` 一覧を抽出・統合する。
nonisolated func toolCallGroupDiffs(for toolCalls: [ToolCallState]) -> [ACPFileDiff] {
    consolidateFileDiffs(toolCalls.flatMap(\.diffs))
}

/// 表示行数の上限に合わせて Hunk を先頭から切り出す。
nonisolated func truncateDiffHunks(
    _ hunks: [ComputedFileDiffHunk],
    maxLines: Int
) -> (hunks: [ComputedFileDiffHunk], hiddenLineCount: Int) {
    var remaining = max(0, maxLines)
    var truncated: [ComputedFileDiffHunk] = []
    var hidden = 0

    for hunk in hunks {
        if remaining <= 0 {
            hidden += hunk.lines.count
            continue
        }
        if hunk.lines.count <= remaining {
            truncated.append(hunk)
            remaining -= hunk.lines.count
        } else {
            let sliced = Array(hunk.lines.prefix(remaining))
            truncated.append(
                ComputedFileDiffHunk(
                    id: hunk.id,
                    oldStart: hunk.oldStart,
                    oldCount: hunk.oldCount,
                    newStart: hunk.newStart,
                    newCount: hunk.newCount,
                    lines: sliced
                )
            )
            hidden += hunk.lines.count - remaining
            remaining = 0
        }
    }

    return (truncated, hidden)
}

/// 行番号を指定桁数で右揃えフォーマットする。`nil` の場合は同幅のスペースを返す。
nonisolated func formatDiffLineNumber(_ number: Int?, digits: Int) -> String {
    let width = max(1, digits)
    guard let number else {
        return String(repeating: " ", count: width)
    }
    let text = String(number)
    if text.count >= width {
        return text
    }
    return String(repeating: " ", count: width - text.count) + text
}

// MARK: - Private Diff Helpers

private nonisolated func buildDiffOperations(
    oldLines: [String],
    newLines: [String],
    contextLines: Int,
    maxMyersLineBudget: Int
) -> (ops: [ComputedFileDiffLine], addedCount: Int, removedCount: Int) {
    var prefixCount = 0
    let minCount = min(oldLines.count, newLines.count)
    while prefixCount < minCount && oldLines[prefixCount] == newLines[prefixCount] {
        prefixCount += 1
    }

    var suffixCount = 0
    while suffixCount < (minCount - prefixCount)
        && oldLines[oldLines.count - 1 - suffixCount] == newLines[newLines.count - 1 - suffixCount]
    {
        suffixCount += 1
    }

    let oldMiddle = oldLines[prefixCount..<(oldLines.count - suffixCount)]
    let newMiddle = newLines[prefixCount..<(newLines.count - suffixCount)]

    let emittedPrefix = min(prefixCount, contextLines)
    let emittedSuffix = min(suffixCount, contextLines)
    var ops: [ComputedFileDiffLine] = []
    ops.reserveCapacity(emittedPrefix + oldMiddle.count + newMiddle.count + emittedSuffix)
    var addedCount = 0
    var removedCount = 0

    func appendLine(_ kind: ComputedFileDiffLineKind, old: Int?, new: Int?, _ text: String) {
        ops.append(
            ComputedFileDiffLine(
                id: ops.count,
                kind: kind,
                oldLineNumber: old,
                newLineNumber: new,
                text: text
            )
        )
        switch kind {
        case .added: addedCount += 1
        case .removed: removedCount += 1
        case .context: break
        }
    }

    let prefixStart = prefixCount - emittedPrefix
    for i in prefixStart..<prefixCount {
        appendLine(.context, old: i + 1, new: i + 1, oldLines[i])
    }

    if oldMiddle.count + newMiddle.count <= maxMyersLineBudget {
        let diff = newMiddle.difference(from: oldMiddle)
        var removedOffsets = Set<Int>()
        var insertedOffsets = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let offset, _, _):
                removedOffsets.insert(offset)
            case .insert(let offset, _, _):
                insertedOffsets.insert(offset)
            }
        }

        var oldIdx = 0
        var newIdx = 0
        while oldIdx < oldMiddle.count || newIdx < newMiddle.count {
            if oldIdx < oldMiddle.count && removedOffsets.contains(oldIdx) {
                appendLine(.removed, old: prefixCount + oldIdx + 1, new: nil, oldMiddle[prefixCount + oldIdx])
                oldIdx += 1
            } else if newIdx < newMiddle.count && insertedOffsets.contains(newIdx) {
                appendLine(.added, old: nil, new: prefixCount + newIdx + 1, newMiddle[prefixCount + newIdx])
                newIdx += 1
            } else if oldIdx < oldMiddle.count && newIdx < newMiddle.count {
                appendLine(
                    .context,
                    old: prefixCount + oldIdx + 1,
                    new: prefixCount + newIdx + 1,
                    oldMiddle[prefixCount + oldIdx]
                )
                oldIdx += 1
                newIdx += 1
            } else {
                break
            }
        }
    } else {
        for offset in 0..<oldMiddle.count {
            appendLine(.removed, old: prefixCount + offset + 1, new: nil, oldMiddle[prefixCount + offset])
        }
        for offset in 0..<newMiddle.count {
            appendLine(.added, old: nil, new: prefixCount + offset + 1, newMiddle[prefixCount + offset])
        }
    }

    let oldSuffixStart = oldLines.count - suffixCount
    let newSuffixStart = newLines.count - suffixCount
    for i in 0..<emittedSuffix {
        appendLine(.context, old: oldSuffixStart + i + 1, new: newSuffixStart + i + 1, oldLines[oldSuffixStart + i])
    }

    return (ops, addedCount, removedCount)
}

private nonisolated func buildDiffHunks(
    from ops: [ComputedFileDiffLine],
    contextLines: Int
) -> [ComputedFileDiffHunk] {
    var ranges: [ClosedRange<Int>] = []
    for (index, op) in ops.enumerated() where op.kind != .context {
        let lower = max(0, index - contextLines)
        let upper = min(ops.count - 1, index + contextLines)
        if let last = ranges.last, lower <= last.upperBound + 1 {
            ranges[ranges.count - 1] = last.lowerBound...max(last.upperBound, upper)
        } else {
            ranges.append(lower...upper)
        }
    }

    return ranges.enumerated().map { hunkIndex, range in
        let slice = Array(ops[range])
        let oldStart = slice.first(where: { $0.oldLineNumber != nil })?.oldLineNumber ?? 0
        let newStart = slice.first(where: { $0.newLineNumber != nil })?.newLineNumber ?? 0
        let oldCount = slice.reduce(0) { $0 + ($1.oldLineNumber != nil ? 1 : 0) }
        let newCount = slice.reduce(0) { $0 + ($1.newLineNumber != nil ? 1 : 0) }
        return ComputedFileDiffHunk(
            id: hunkIndex,
            oldStart: oldStart,
            oldCount: oldCount,
            newStart: newStart,
            newCount: newCount,
            lines: slice
        )
    }
}
