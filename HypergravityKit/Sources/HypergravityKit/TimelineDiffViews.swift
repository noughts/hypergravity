import AppKit
import SwiftUI

/// `ACPFileDiff` から計算した `ComputedFileDiff` を保持する揮発性キャッシュ。
@MainActor
private let computedFileDiffCache = ValueCache<ACPFileDiff, ComputedFileDiff>(countLimit: 256)

/// ツール呼び出しに紐づくファイル変更 Diff カード一覧。
struct ToolCallDiffListView: View {
    let diffs: [ACPFileDiff]
    var cwd: String? = nil

    private static let autoExpandAllThreshold = 5
    private static let autoExpandLeadingCount = 3

    private var computedDiffs: [ComputedFileDiff] {
        diffs
            .map { raw in computedFileDiffCache.getOrInsert(raw) { computeFileDiff(raw) } }
            .filter(\.hasChanges)
    }

    var body: some View {
        let items = computedDiffs
        if !items.isEmpty {
            let expandLimit = items.count <= Self.autoExpandAllThreshold
                ? items.count
                : Self.autoExpandLeadingCount
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, diff in
                    TimelineFileDiffCardView(
                        diff: diff,
                        cwd: cwd,
                        initiallyExpanded: index < expandLimit
                    )
                }
            }
        }
    }
}

struct TimelineFileDiffCardView: View {
    let diff: ComputedFileDiff
    var cwd: String? = nil

    private static let collapsedLineLimit = 24

    @State private var isExpanded: Bool
    @State private var showAllLines = false
    @State private var viewportWidth: CGFloat = 0

    init(diff: ComputedFileDiff, cwd: String? = nil, initiallyExpanded: Bool = true) {
        self.diff = diff
        self.cwd = cwd
        _isExpanded = State(initialValue: initiallyExpanded)
    }

    private var displayPath: String {
        displayRelativePath(diff.path, relativeTo: cwd ?? "")
    }

    private var displayedContent: (hunks: [ComputedFileDiffHunk], hiddenLineCount: Int) {
        if showAllLines {
            return (diff.hunks, 0)
        }
        return truncateDiffHunks(diff.hunks, maxLines: Self.collapsedLineLimit)
    }

    private var shouldShowHunkHeaders: Bool {
        guard !diff.isNewFile else { return false }
        if diff.hunks.count > 1 {
            return true
        }
        guard let first = diff.hunks.first else { return false }
        return first.oldStart > 1 || first.newStart > 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerButton

            if isExpanded {
                let digits = diff.maxLineNumberDigits
                let language = syntaxLanguage(forPath: diff.path)
                Divider()
                let content = displayedContent
                ScrollView(.horizontal, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(content.hunks) { hunk in
                            if shouldShowHunkHeaders {
                                Text(hunk.header)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 3)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.accentColor.opacity(0.06))
                            }
                            ForEach(hunk.lines) { line in
                                TimelineDiffLineRow(
                                    line: line,
                                    digits: digits,
                                    isNewFile: diff.isNewFile,
                                    language: language
                                )
                            }
                        }
                    }
                    .frame(minWidth: viewportWidth, alignment: .leading)
                    .padding(.vertical, 4)
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { newWidth in
                    if abs(viewportWidth - newWidth) > 0.5 {
                        viewportWidth = newWidth
                    }
                }

                if diff.totalDisplayLines > Self.collapsedLineLimit {
                    Divider()
                    Button {
                        showAllLines.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showAllLines ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.medium))
                            if showAllLines {
                                Text("Show fewer lines")
                            } else {
                                Text("Show \(content.hiddenLineCount) more lines")
                            }
                        }
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(Color.primary.opacity(0.03))
                }
            }
        }
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }

    private var headerButton: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: diff.isNewFile ? "doc.badge.plus" : "doc.text")
                    .font(.callout)
                    .foregroundStyle(diff.isNewFile ? .green : .secondary)

                Text(displayPath)
                    .font(.callout.monospaced().weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if diff.isNewFile {
                    Text("New")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.green.opacity(0.14), in: Capsule())
                }

                Spacer(minLength: 8)

                DiffCountsLabel(
                    added: diff.addedCount,
                    removed: diff.removedCount,
                    showZero: false,
                    font: .callout.monospacedDigit().weight(.medium)
                )

                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.04))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(diff.path)
        .contextMenu {
            Button("Copy Path") {
                copyToPasteboard(diff.path)
            }
            Button("Reveal in Finder") {
                NSWorkspace.shared.selectFile(diff.path, inFileViewerRootedAtPath: "")
            }
        }
    }
}

private struct TimelineDiffLineRow: View {
    let line: ComputedFileDiffLine
    let digits: Int
    let isNewFile: Bool
    let language: SyntaxLanguage?

    private var marker: String {
        switch line.kind {
        case .added: "+"
        case .removed: "-"
        case .context: " "
        }
    }

    private var markerColor: Color {
        switch line.kind {
        case .added: .green
        case .removed: .red
        case .context: .secondary
        }
    }

    private var rowBackground: Color {
        switch line.kind {
        case .added: Color.green.opacity(0.14)
        case .removed: Color.red.opacity(0.14)
        case .context: .clear
        }
    }

    private var gutterText: String {
        if isNewFile {
            return formatDiffLineNumber(line.newLineNumber, digits: digits)
        }
        let oldStr = formatDiffLineNumber(line.oldLineNumber, digits: digits)
        let newStr = formatDiffLineNumber(line.newLineNumber, digits: digits)
        return "\(oldStr) \(newStr)"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(gutterText)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)

            Text(marker)
                .foregroundStyle(markerColor)
                .fontWeight(.semibold)

            if let language, !line.text.isEmpty {
                Text(cachedHighlightedCodeLine(line.text, language: language))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            } else {
                Text(line.text.isEmpty ? " " : line.text)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }
        }
        .font(.system(.callout, design: .monospaced))
        .padding(.horizontal, 10)
        .padding(.vertical, 1.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(rowBackground, in: Rectangle())
    }
}

#Preview("Timeline File Diffs") {
    let editCall = ToolCallState(
        toolCallId: "diff-1",
        name: "edit_file",
        title: "File Sources/App/Greeting.swift",
        kind: "edit",
        status: .completed,
        diffs: [
            ACPFileDiff(
                path: "/repo/Sources/App/Greeting.swift",
                oldText: """
                import Foundation

                func greet(name: String) -> String {
                    return "Hello, \\(name)!"
                }

                func farewell(name: String) -> String {
                    return "Bye, \\(name)."
                }
                """,
                newText: """
                import Foundation

                // Friendly greeting helper
                func greet(name: String) -> String {
                    return "Hi, \\(name)!"
                }

                func farewell(name: String) -> String {
                    return "Bye, \\(name)."
                }
                """
            )
        ],
        outputText: nil
    )
    let createCall = ToolCallState(
        toolCallId: "diff-2",
        name: "write_file",
        title: "File Sources/App/Notes.md",
        kind: "edit",
        status: .completed,
        diffs: [
            ACPFileDiff(
                path: "/repo/Sources/App/Notes.md",
                oldText: nil,
                newText: """
                # Release Notes
                - Added inline file diffs to the timeline
                - Supports both edits and newly created files
                """
            )
        ],
        outputText: nil
    )
    let yamlCall = ToolCallState(
        toolCallId: "diff-3",
        name: "edit_file",
        title: "File .github/workflows/api-checks.yml",
        kind: "edit",
        status: .completed,
        diffs: [
            ACPFileDiff(
                path: "/repo/.github/workflows/api-checks.yml",
                oldText: """
                jobs:
                  lint:
                    if: ${{ !inputs.save-build-cache }}
                    runs-on: ubuntu-latest
                    defaults:
                      run:
                        working-directory: web/api
                """,
                newText: """
                jobs:
                  lint:
                    if: ${{ !inputs.save-build-cache }}
                    runs-on: ubuntu-24.04-arm
                    timeout-minutes: 15
                    fail-fast: false
                    defaults:
                      run:
                        working-directory: web/api
                """
            )
        ],
        outputText: nil
    )
    ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            ToolCallGroupView(toolCalls: [editCall, createCall, yamlCall], cwd: "/repo")
        }
        .padding(20)
    }
    .frame(width: 620, height: 640)
}
