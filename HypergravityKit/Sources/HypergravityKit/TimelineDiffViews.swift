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
                let renderRows = buildDiffRenderRows(
                    hunks: content.hunks,
                    showHunkHeaders: shouldShowHunkHeaders
                )
                let metrics = DiffCanvasMetrics.current()
                let contentHeight = metrics.totalHeight(for: renderRows)

                TimelineDiffCanvasRepresentable(
                    rows: renderRows,
                    digits: digits,
                    isNewFile: diff.isNewFile,
                    language: language,
                    metrics: metrics
                )
                .frame(maxWidth: .infinity)
                .frame(height: contentHeight)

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

nonisolated enum DiffRenderRow: Equatable, Sendable {
    case hunkHeader(String)
    case code(ComputedFileDiffLine)
}

nonisolated func buildDiffRenderRows(
    hunks: [ComputedFileDiffHunk],
    showHunkHeaders: Bool
) -> [DiffRenderRow] {
    var rows: [DiffRenderRow] = []
    rows.reserveCapacity(hunks.reduce(0) { $0 + $1.lines.count + (showHunkHeaders ? 1 : 0) })
    for hunk in hunks {
        if showHunkHeaders {
            rows.append(.hunkHeader(hunk.header))
        }
        for line in hunk.lines {
            rows.append(.code(line))
        }
    }
    return rows
}

private struct DiffCanvasMetrics: Equatable {
    let codeFont: NSFont
    let markerFont: NSFont
    let headerFont: NSFont
    let codeRowHeight: CGFloat
    let headerRowHeight: CGFloat
    let verticalPadding: CGFloat
    let horizontalPadding: CGFloat
    let columnSpacing: CGFloat
    let monospacedAdvance: CGFloat

    @MainActor
    private static var cached: (calloutSize: CGFloat, captionSize: CGFloat, metrics: DiffCanvasMetrics)?

    @MainActor
    static func current() -> DiffCanvasMetrics {
        let calloutSize = NSFont.preferredFont(forTextStyle: .callout).pointSize
        let captionSize = NSFont.preferredFont(forTextStyle: .caption1).pointSize
        if let cached, cached.calloutSize == calloutSize, cached.captionSize == captionSize {
            return cached.metrics
        }

        let baseCodeDescriptor = NSFontDescriptor.preferredFontDescriptor(forTextStyle: .callout)
            .withDesign(.monospaced)
            ?? NSFontDescriptor.preferredFontDescriptor(forTextStyle: .callout)
        let codeFont = NSFont(descriptor: baseCodeDescriptor, size: 0)
            ?? NSFont.preferredFont(forTextStyle: .callout)

        let markerDescriptor = baseCodeDescriptor.addingAttributes([
            .traits: [NSFontDescriptor.TraitKey.weight: NSFont.Weight.semibold]
        ])
        let markerFont = NSFont(descriptor: markerDescriptor, size: 0) ?? codeFont

        let headerDescriptor = NSFontDescriptor.preferredFontDescriptor(forTextStyle: .caption1)
            .withDesign(.monospaced)
            ?? NSFontDescriptor.preferredFontDescriptor(forTextStyle: .caption1)
        let headerFont = NSFont(descriptor: headerDescriptor, size: 0)
            ?? NSFont.preferredFont(forTextStyle: .caption1)

        let codeLineHeight = ceil(codeFont.ascender - codeFont.descender + codeFont.leading)
        let headerLineHeight = ceil(headerFont.ascender - headerFont.descender + headerFont.leading)
        let advance = ("0" as NSString).size(withAttributes: [.font: codeFont]).width

        let metrics = DiffCanvasMetrics(
            codeFont: codeFont,
            markerFont: markerFont,
            headerFont: headerFont,
            codeRowHeight: codeLineHeight + 3,
            headerRowHeight: headerLineHeight + 6,
            verticalPadding: 4,
            horizontalPadding: 10,
            columnSpacing: 8,
            monospacedAdvance: max(1, advance)
        )
        cached = (calloutSize: calloutSize, captionSize: captionSize, metrics: metrics)
        return metrics
    }

    func rowHeight(for row: DiffRenderRow) -> CGFloat {
        switch row {
        case .hunkHeader: headerRowHeight
        case .code: codeRowHeight
        }
    }

    func totalHeight(for rows: [DiffRenderRow]) -> CGFloat {
        rows.reduce(verticalPadding * 2) { $0 + rowHeight(for: $1) }
    }
}

private struct HighlightedNSLineKey: Hashable {
    let language: SyntaxLanguage
    let line: String
    let fontPointSize: CGFloat
}

@MainActor
private let highlightedNSLineCache = ValueCache<HighlightedNSLineKey, NSAttributedString>(countLimit: 2_048)

@MainActor
private func cachedHighlightedNSCodeLine(
    _ line: String,
    language: SyntaxLanguage,
    font: NSFont
) -> NSAttributedString {
    guard !line.isEmpty else { return NSAttributedString() }
    let key = HighlightedNSLineKey(language: language, line: line, fontPointSize: font.pointSize)
    return highlightedNSLineCache.getOrInsert(key) {
        let attributed = NSMutableAttributedString(
            string: line,
            attributes: [.font: font, .foregroundColor: NSColor.labelColor]
        )
        let tokens = tokenizeCodeLine(line, language: language)
        guard !tokens.isEmpty else { return attributed }

        let utf8 = line.utf8
        let utf16 = line.utf16
        var cursorUTF8 = utf8.startIndex
        var cursorOffset = 0

        for token in tokens {
            let startUTF8 = utf8.index(cursorUTF8, offsetBy: token.start - cursorOffset)
            let endUTF8 = utf8.index(startUTF8, offsetBy: token.end - token.start)
            cursorUTF8 = endUTF8
            cursorOffset = token.end

            if let startUTF16 = startUTF8.samePosition(in: utf16),
               let endUTF16 = endUTF8.samePosition(in: utf16)
            {
                let location = utf16.distance(from: utf16.startIndex, to: startUTF16)
                let length = utf16.distance(from: startUTF16, to: endUTF16)
                if length > 0 {
                    attributed.addAttribute(
                        .foregroundColor,
                        value: NSColor(syntaxTokenColor(token.kind)),
                        range: NSRange(location: location, length: length)
                    )
                }
            }
        }
        return attributed
    }
}

private struct TimelineDiffCanvasRepresentable: NSViewRepresentable {
    let rows: [DiffRenderRow]
    let digits: Int
    let isNewFile: Bool
    let language: SyntaxLanguage?
    let metrics: DiffCanvasMetrics

    func makeNSView(context: Context) -> DiffLinesScrollView {
        let scrollView = DiffLinesScrollView()
        scrollView.configure(
            rows: rows,
            digits: digits,
            isNewFile: isNewFile,
            language: language,
            metrics: metrics
        )
        return scrollView
    }

    func updateNSView(_ nsView: DiffLinesScrollView, context: Context) {
        nsView.configure(
            rows: rows,
            digits: digits,
            isNewFile: isNewFile,
            language: language,
            metrics: metrics
        )
    }
}

/// 縦スクロールを親タイムラインへ透過する横スクロール専用 `NSScrollView`。
private final class DiffLinesScrollView: NSScrollView {
    private let canvasView = DiffLinesCanvasView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        borderType = .noBorder
        hasHorizontalScroller = true
        hasVerticalScroller = false
        autohidesScrollers = true
        horizontalScrollElasticity = .allowed
        verticalScrollElasticity = .none
        documentView = canvasView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        rows: [DiffRenderRow],
        digits: Int,
        isNewFile: Bool,
        language: SyntaxLanguage?,
        metrics: DiffCanvasMetrics
    ) {
        canvasView.configure(
            rows: rows,
            digits: digits,
            isNewFile: isNewFile,
            language: language,
            metrics: metrics
        )
    }

    override func layout() {
        super.layout()
        canvasView.syncFrameWidth(toViewportWidth: contentView.bounds.width)
    }

    override func scrollWheel(with event: NSEvent) {
        let canScrollHorizontally = (documentView?.frame.width ?? 0) > contentView.bounds.width + 0.5
        let isVerticalDominant = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
        if !canScrollHorizontally || isVerticalDominant {
            nextResponder?.scrollWheel(with: event)
            return
        }
        super.scrollWheel(with: event)
    }
}

/// Diff 行を `dirtyRect` 交差行だけ遅延描画し、複数行ドラッグ選択・コピーをサポートする軽量 `NSView`。
private final class DiffLinesCanvasView: NSView {
    private struct TextPosition: Comparable {
        let rowIndex: Int
        let utf16Offset: Int

        static func < (lhs: TextPosition, rhs: TextPosition) -> Bool {
            lhs.rowIndex != rhs.rowIndex ? lhs.rowIndex < rhs.rowIndex : lhs.utf16Offset < rhs.utf16Offset
        }
    }

    private var rows: [DiffRenderRow] = []
    private var rowYOffsets: [CGFloat] = []
    private var totalHeight: CGFloat = 0
    private var digits: Int = 1
    private var isNewFile: Bool = false
    private var language: SyntaxLanguage?
    private var metrics: DiffCanvasMetrics = .current()

    private var measuredContentWidth: CGFloat?
    private var selectionAnchor: TextPosition?
    private var selectionHead: TextPosition?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func configure(
        rows: [DiffRenderRow],
        digits: Int,
        isNewFile: Bool,
        language: SyntaxLanguage?,
        metrics: DiffCanvasMetrics
    ) {
        let contentChanged = self.rows != rows
            || self.digits != digits
            || self.isNewFile != isNewFile
            || self.language != language
            || self.metrics != metrics
        guard contentChanged else { return }

        self.rows = rows
        self.digits = digits
        self.isNewFile = isNewFile
        self.language = language
        self.metrics = metrics
        self.measuredContentWidth = nil
        self.selectionAnchor = nil
        self.selectionHead = nil

        rowYOffsets.removeAll(keepingCapacity: true)
        var y = metrics.verticalPadding
        for row in rows {
            rowYOffsets.append(y)
            y += metrics.rowHeight(for: row)
        }
        totalHeight = y + metrics.verticalPadding

        let viewportWidth = enclosingScrollView?.contentView.bounds.width ?? frame.width
        setFrameSize(NSSize(width: max(1, viewportWidth), height: totalHeight))
        needsDisplay = true
    }

    func syncFrameWidth(toViewportWidth viewportWidth: CGFloat) {
        let targetWidth = max(viewportWidth, measuredContentWidth ?? 0)
        if abs(frame.width - targetWidth) > 0.5 || abs(frame.height - totalHeight) > 0.5 {
            setFrameSize(NSSize(width: max(1, targetWidth), height: totalHeight))
        }
    }

    private var gutterCharacterCount: Int {
        isNewFile ? max(1, digits) : (max(1, digits) * 2 + 1)
    }

    private var codeStartX: CGFloat {
        let gutterWidth = CGFloat(gutterCharacterCount) * metrics.monospacedAdvance
        let markerWidth = metrics.monospacedAdvance
        return metrics.horizontalPadding + gutterWidth + metrics.columnSpacing + markerWidth + metrics.columnSpacing
    }

    private static func isPlainSingleWidthASCII(_ text: String) -> Bool {
        text.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
    }

    private func ensureContentWidthMeasured() {
        guard measuredContentWidth == nil else { return }
        let codeX = codeStartX
        var maxWidth: CGFloat = codeX + metrics.horizontalPadding
        let codeAttributes: [NSAttributedString.Key: Any] = [.font: metrics.codeFont]
        let headerAttributes: [NSAttributedString.Key: Any] = [.font: metrics.headerFont]

        for row in rows {
            switch row {
            case .hunkHeader(let header):
                let w = metrics.horizontalPadding * 2 + (header as NSString).size(withAttributes: headerAttributes).width
                if w > maxWidth { maxWidth = w }
            case .code(let line):
                guard !line.text.isEmpty else { continue }
                let textWidth: CGFloat
                if Self.isPlainSingleWidthASCII(line.text) {
                    textWidth = CGFloat(line.text.utf8.count) * metrics.monospacedAdvance
                } else {
                    textWidth = (line.text as NSString).size(withAttributes: codeAttributes).width
                }
                let w = codeX + textWidth + metrics.horizontalPadding
                if w > maxWidth { maxWidth = w }
            }
        }

        measuredContentWidth = ceil(maxWidth)
        if let viewportWidth = enclosingScrollView?.contentView.bounds.width {
            syncFrameWidth(toViewportWidth: viewportWidth)
        }
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        ensureContentWidthMeasured()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !rows.isEmpty else { return }

        let gutterWidth = CGFloat(gutterCharacterCount) * metrics.monospacedAdvance
        let gutterX = metrics.horizontalPadding
        let markerX = gutterX + gutterWidth + metrics.columnSpacing
        let codeX = markerX + metrics.monospacedAdvance + metrics.columnSpacing
        let fullWidth = bounds.width

        let gutterAttributes: [NSAttributedString.Key: Any] = [
            .font: metrics.codeFont,
            .foregroundColor: NSColor.tertiaryLabelColor
        ]
        let plainCodeAttributes: [NSAttributedString.Key: Any] = [
            .font: metrics.codeFont,
            .foregroundColor: NSColor.labelColor
        ]
        let headerAttributes: [NSAttributedString.Key: Any] = [
            .font: metrics.headerFont,
            .foregroundColor: NSColor.secondaryLabelColor
        ]

        let selectionRange = normalizedSelectionRange()

        for index in rows.indices {
            let row = rows[index]
            let y = rowYOffsets[index]
            let height = metrics.rowHeight(for: row)
            if y + height < dirtyRect.minY { continue }
            if y > dirtyRect.maxY { break }

            let rowRect = NSRect(x: 0, y: y, width: fullWidth, height: height)

            switch row {
            case .hunkHeader(let header):
                NSColor.controlAccentColor.withAlphaComponent(0.06).setFill()
                rowRect.fill()
                (header as NSString).draw(
                    at: NSPoint(x: metrics.horizontalPadding, y: y + 3),
                    withAttributes: headerAttributes
                )

            case .code(let line):
                switch line.kind {
                case .added:
                    NSColor.systemGreen.withAlphaComponent(0.14).setFill()
                    rowRect.fill()
                case .removed:
                    NSColor.systemRed.withAlphaComponent(0.14).setFill()
                    rowRect.fill()
                case .context:
                    break
                }

                if let range = selectionRange, index >= range.lower.rowIndex, index <= range.upper.rowIndex {
                    drawSelectionHighlight(
                        for: line.text,
                        rowIndex: index,
                        rowY: y,
                        rowHeight: height,
                        codeX: codeX,
                        range: range
                    )
                }

                let textY = y + 1.5
                let gutterText = gutterString(for: line)
                (gutterText as NSString).draw(
                    at: NSPoint(x: gutterX, y: textY),
                    withAttributes: gutterAttributes
                )

                let (marker, markerColor): (String, NSColor) = switch line.kind {
                case .added: ("+", .systemGreen)
                case .removed: ("-", .systemRed)
                case .context: (" ", .secondaryLabelColor)
                }
                (marker as NSString).draw(
                    at: NSPoint(x: markerX, y: textY),
                    withAttributes: [.font: metrics.markerFont, .foregroundColor: markerColor]
                )

                if !line.text.isEmpty {
                    if let language {
                        let highlighted = cachedHighlightedNSCodeLine(
                            line.text,
                            language: language,
                            font: metrics.codeFont
                        )
                        highlighted.draw(at: NSPoint(x: codeX, y: textY))
                    } else {
                        (line.text as NSString).draw(
                            at: NSPoint(x: codeX, y: textY),
                            withAttributes: plainCodeAttributes
                        )
                    }
                }
            }
        }
    }

    private func gutterString(for line: ComputedFileDiffLine) -> String {
        if isNewFile {
            return formatDiffLineNumber(line.newLineNumber, digits: digits)
        }
        let oldStr = formatDiffLineNumber(line.oldLineNumber, digits: digits)
        let newStr = formatDiffLineNumber(line.newLineNumber, digits: digits)
        return "\(oldStr) \(newStr)"
    }

    // MARK: - Selection & Copy

    private func normalizedSelectionRange() -> (lower: TextPosition, upper: TextPosition)? {
        guard let anchor = selectionAnchor, let head = selectionHead, anchor != head else {
            return nil
        }
        return anchor < head ? (anchor, head) : (head, anchor)
    }

    private func selectedColumnRange(
        rowIndex: Int,
        length: Int,
        range: (lower: TextPosition, upper: TextPosition)
    ) -> Range<Int>? {
        let startCol = rowIndex == range.lower.rowIndex ? min(range.lower.utf16Offset, length) : 0
        let endCol = rowIndex == range.upper.rowIndex ? min(range.upper.utf16Offset, length) : length
        guard endCol >= startCol else { return nil }
        return startCol..<endCol
    }

    private func drawSelectionHighlight(
        for text: String,
        rowIndex: Int,
        rowY: CGFloat,
        rowHeight: CGFloat,
        codeX: CGFloat,
        range: (lower: TextPosition, upper: TextPosition)
    ) {
        let nsText = text as NSString
        guard let colRange = selectedColumnRange(rowIndex: rowIndex, length: nsText.length, range: range),
              !colRange.isEmpty else { return }

        let prefixWidth: CGFloat
        let selectedWidth: CGFloat
        if Self.isPlainSingleWidthASCII(text) {
            prefixWidth = CGFloat(colRange.lowerBound) * metrics.monospacedAdvance
            selectedWidth = CGFloat(colRange.count) * metrics.monospacedAdvance
        } else {
            let attrs: [NSAttributedString.Key: Any] = [.font: metrics.codeFont]
            prefixWidth = colRange.lowerBound > 0
                ? nsText.substring(to: colRange.lowerBound).size(withAttributes: attrs).width
                : 0
            selectedWidth = nsText.substring(with: NSRange(location: colRange.lowerBound, length: colRange.count))
                .size(withAttributes: attrs).width
        }

        NSColor.selectedTextBackgroundColor.setFill()
        NSRect(x: codeX + prefixWidth, y: rowY, width: max(2, selectedWidth), height: rowHeight).fill()
    }

    private func textPosition(at point: NSPoint) -> TextPosition? {
        guard !rows.isEmpty else { return nil }
        var targetRow = rows.count - 1
        for i in rows.indices {
            if point.y < rowYOffsets[i] + metrics.rowHeight(for: rows[i]) {
                targetRow = i
                break
            }
        }
        guard case .code(let line) = rows[targetRow] else {
            return TextPosition(rowIndex: targetRow, utf16Offset: 0)
        }
        let relativeX = max(0, point.x - codeStartX)
        let nsText = line.text as NSString
        let length = nsText.length
        guard length > 0, relativeX > 0 else {
            return TextPosition(rowIndex: targetRow, utf16Offset: 0)
        }

        if Self.isPlainSingleWidthASCII(line.text) {
            let col = min(length, max(0, Int((relativeX / metrics.monospacedAdvance).rounded())))
            return TextPosition(rowIndex: targetRow, utf16Offset: col)
        }

        let attrs: [NSAttributedString.Key: Any] = [.font: metrics.codeFont]
        // マルチバイト/タブを含む行は二分探索でクリック X 座標に最も近い UTF-16 オフセットを求める
        var low = 0
        var high = length
        while low < high {
            let mid = (low + high) / 2
            let w = nsText.substring(to: mid).size(withAttributes: attrs).width
            if w < relativeX {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low > 0 {
            let wPrev = nsText.substring(to: low - 1).size(withAttributes: attrs).width
            let wCurr = nsText.substring(to: low).size(withAttributes: attrs).width
            if relativeX - wPrev < wCurr - relativeX {
                low -= 1
            }
        }
        return TextPosition(rowIndex: targetRow, utf16Offset: low)
    }

    private func selectedText() -> String? {
        guard let range = normalizedSelectionRange() else { return nil }
        var lines: [String] = []
        for idx in range.lower.rowIndex...range.upper.rowIndex {
            guard case .code(let line) = rows[idx] else { continue }
            let nsText = line.text as NSString
            if let colRange = selectedColumnRange(rowIndex: idx, length: nsText.length, range: range) {
                lines.append(nsText.substring(with: NSRange(location: colRange.lowerBound, length: colRange.count)))
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, let pos = textPosition(at: point), case .code(let line) = rows[pos.rowIndex] {
            selectionAnchor = TextPosition(rowIndex: pos.rowIndex, utf16Offset: 0)
            selectionHead = TextPosition(rowIndex: pos.rowIndex, utf16Offset: (line.text as NSString).length)
        } else {
            let pos = textPosition(at: point)
            selectionAnchor = pos
            selectionHead = pos
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        selectionHead = textPosition(at: point)
        needsDisplay = true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
    }

    @objc func copy(_ sender: Any?) {
        guard let text = selectedText(), !text.isEmpty else { return }
        copyToPasteboard(text)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let text = selectedText(), !text.isEmpty else { return nil }
        let menu = NSMenu()
        let item = NSMenuItem(title: String(localized: "Copy"), action: #selector(copy(_:)), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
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
