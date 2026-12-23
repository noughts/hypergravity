import AppKit
import CoreText
import ImageIO
import os
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

struct TimelineItemView: View {
    let item: TimelineItem
    let thoughtTranslationStrategy: ThoughtTranslationStrategy
    var cwd: String? = nil
    var showFileDiffs: Bool = true

    var body: some View {
        switch item {
        case .userMessage(_, let text, let images, let timestamp):
            UserMessageBubble(text: text, images: images, timestamp: timestamp)
        case .agentMessage(_, let text, let timestamp):
            AgentMessageView(text: text, timestamp: timestamp)
        case .agentThought(_, let text, let timestamp):
            ThoughtBlockView(text: text, timestamp: timestamp, strategy: thoughtTranslationStrategy)
        case .toolCall(let state, let timestamp):
            if state.name == "update_steps" {
                EmptyView()
            } else if isAskQuestionToolCall(state) {
                AskQuestionCardView(toolCall: state, timestamp: timestamp)
            } else {
                ToolCallCardView(toolCall: state, timestamp: timestamp, cwd: cwd, showFileDiffs: showFileDiffs)
            }
        case .plan:
            EmptyView()
        case .error(_, let text, let timestamp):
            ErrorBannerView(text: text, timestamp: timestamp)
        }
    }
}

extension View {
    /// タイムライン上のカードの背景と枠線。
    func timelineCard() -> some View {
        padding(10)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            )
    }
}

struct TimelineTimestampText: View {
    let timestamp: Date?

    var body: some View {
        if let timestamp {
            Text(formatTimelineTimestamp(timestamp))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.tertiary)
                .fixedSize()
        }
    }
}

@MainActor
private let inlineImageCache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 64
    return cache
}()

@MainActor
func cachedInlineImage(for image: ACPImageContent) -> NSImage? {
    let key = image.id as NSString
    if let cached = inlineImageCache.object(forKey: key) {
        return cached
    }
    guard let decoded = NSImage(data: image.data) else { return nil }
    inlineImageCache.setObject(decoded, forKey: key)
    return decoded
}

private struct UserMessageBubble: View {
    let text: String
    let images: [ACPImageContent]
    let timestamp: Date?

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            Spacer(minLength: 60)
            TimelineTimestampText(timestamp: timestamp)
            VStack(alignment: .leading, spacing: 8) {
                if !images.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(images) { image in
                            if let nsImage = cachedInlineImage(for: image) {
                                let label = image.filename ?? String(localized: "Image")
                                Button {
                                    QuickLookPreviewController.shared.show(images: images, selecting: image.id)
                                } label: {
                                    Image(nsImage: nsImage)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(maxWidth: 220, maxHeight: 160)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                                .pointerStyle(.link)
                                .accessibilityLabel(label)
                                .help(label)
                            }
                        }
                    }
                }

                if !text.isEmpty {
                    Text(text)
                        .font(.title3)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.25), lineWidth: 1)
            )
        }
    }
}

private struct AgentMessageView: View {
    let text: String
    let timestamp: Date?

    @Environment(\.openSession) private var openSession
    @Environment(\.openMarkdownPreview) private var openMarkdownPreview
    /// 開く前に確認を求めているリンク
    @State private var pendingLinkURL: URL?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            MarkdownSegmentsView(segments: MarkdownRenderCache.shared.segments(for: text))
            Spacer(minLength: 16)
            TimelineTimestampText(timestamp: timestamp)
                .padding(.top, 2)
        }
        // http(s) はそのまま開き、conversation:// は対象セッションへ移動し、
        // 読み取り可能な Markdown ファイルはアプリ内プレビューシートで表示し、
        // HTML ファイルは既定ブラウザで開き、その他のローカルファイルは Quick Look でプレビューする。
        // それ以外のスキームや開けないファイルは ACP の "Rendering Agent Content" に従い確認する。
        .environment(\.openURL, OpenURLAction { url in
            switch timelineLinkAction(for: url) {
            case .system:
                return .systemAction
            case .markdownPreview(let fileURL):
                if let openMarkdownPreview {
                    openMarkdownPreview(fileURL)
                } else {
                    QuickLookPreviewController.shared.show(url: fileURL)
                }
                return .handled
            case .browser(let fileURL):
                openLocalHTMLInBrowser(fileURL)
                return .handled
            case .quickLook(let fileURL):
                QuickLookPreviewController.shared.show(url: fileURL)
                return .handled
            case .session(let sessionId):
                if let openSession {
                    openSession(sessionId)
                } else {
                    pendingLinkURL = url
                }
                return .handled
            case .confirm(let targetURL):
                pendingLinkURL = targetURL
                return .handled
            }
        })
        .confirmationDialog(
            "Open this link?",
            item: $pendingLinkURL
        ) { url in
            // SwiftUI の openURL は file: URL を開かないため NSWorkspace を使う
            Button("Open") { NSWorkspace.shared.open(url) }
        } message: { url in
            Text(displayLocation(of: url))
        }
    }
}

struct MarkdownSegmentsView: View {
    let segments: [MarkdownSegment]
    var foregroundColor: NSColor = .labelColor

    @ScaledMetric(relativeTo: .title3) private var listIndentWidth = 18.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .text(let blocks):
                    MarkdownTextView(
                        content: .markdownBlocks(
                            blocks: blocks,
                            listIndentWidth: listIndentWidth,
                            foregroundColor: foregroundColor
                        )
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                case .blockquote(let innerSegments):
                    MarkdownBlockquoteView(segments: innerSegments)
                case .code(let language, let code):
                    MarkdownCodeBlockView(language: language, code: code)
                case .table(let table):
                    MarkdownTableView(table: table)
                case .image(let alt, let url):
                    MarkdownImageView(alt: alt, url: url)
                }
            }
        }
    }
}

private struct MarkdownBlockquoteView: View {
    let segments: [MarkdownSegment]

    var body: some View {
        MarkdownSegmentsView(segments: segments, foregroundColor: .secondaryLabelColor)
            .padding(.leading, 14)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 3)
            }
    }
}

private struct MarkdownCodeBlockView: View {
    let language: String
    let code: String

    @Environment(\.sessionTerminalManager) private var sessionTerminalManager
    @State private var didCopy = false

    private var hasNonWhitespaceContent: Bool {
        code.contains(where: { !$0.isWhitespace })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !language.isEmpty || hasNonWhitespaceContent {
                HStack(spacing: 12) {
                    if !language.isEmpty {
                        Text(language)
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if hasNonWhitespaceContent {
                        if isExecutableShellLanguage(language),
                           let sessionTerminalManager {
                            Button {
                                sessionTerminalManager.requestRun(command: code)
                            } label: {
                                Label("Run", systemImage: "play.fill")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help(LocalizedStringKey("Run in Terminal"))
                            .accessibilityLabel(Text("Run in Terminal"))
                        }
                        Button {
                            copyCodeToPasteboard()
                        } label: {
                            Label(
                                LocalizedStringKey(didCopy ? "Copied" : "Copy"),
                                systemImage: didCopy ? "checkmark" : "doc.on.doc"
                            )
                            .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(didCopy ? .green : .secondary)
                        .help(LocalizedStringKey("Copy Code"))
                        .accessibilityLabel(Text("Copy Code"))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Group {
                    if let syntaxLanguage = syntaxLanguage(forCodeFence: language) {
                        Text(cachedHighlightedCodeBlock(code, language: syntaxLanguage))
                    } else {
                        Text(code)
                    }
                }
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
            }
        }
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
        .task(id: didCopy) {
            guard didCopy else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            didCopy = false
        }
    }

    /// コードブロック内のテキストのみをクリップボードにコピーする（副作用: NSPasteboard 書き込み）。
    private func copyCodeToPasteboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        didCopy = true
    }
}

/// `AttributedString` にインラインコード（`.code`）が含まれるかを判定する。
nonisolated func containsInlineCode(_ attributed: AttributedString) -> Bool {
    attributed.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true }
}

nonisolated private func nsFontTextStyle(for style: Font.TextStyle) -> NSFont.TextStyle {
    switch style {
    case .largeTitle: .largeTitle
    case .title: .title1
    case .title2: .title2
    case .title3: .title3
    case .headline: .headline
    case .subheadline: .subheadline
    case .body: .body
    case .callout: .callout
    case .footnote: .footnote
    case .caption: .caption1
    case .caption2: .caption2
    @unknown default: .body
    }
}

nonisolated private func nsFontWeight(for weight: Font.Weight) -> NSFont.Weight {
    switch weight {
    case .ultraLight: .ultraLight
    case .thin: .thin
    case .light: .light
    case .regular: .regular
    case .medium: .medium
    case .semibold: .semibold
    case .bold: .bold
    case .heavy: .heavy
    case .black: .black
    default: .regular
    }
}

nonisolated private func nsTextAlignment(for alignment: TextAlignment) -> NSTextAlignment {
    switch alignment {
    case .leading: .left
    case .center: .center
    case .trailing: .right
    }
}

/// インライン Markdown を描画するビュー。
/// macOS 27 では SwiftUI の `Text` でも日本語の自然な右端折り返しが行われるため、
/// インラインコードを含まないテキストは `NSTextView` を生成せず SwiftUI の `Text` で軽量に描画する。
/// インラインコードを含む場合のみ、角丸背景の描画とテキスト選択を両立するため `MarkdownTextView` を使う。
private struct InlineMarkdownText: View {
    let attributed: AttributedString
    let textStyle: Font.TextStyle
    let fontWeight: Font.Weight
    let lineSpacing: CGFloat
    let foregroundColor: Color
    let alignment: TextAlignment

    init(
        _ attributed: AttributedString,
        textStyle: Font.TextStyle = .title3,
        fontWeight: Font.Weight = .regular,
        lineSpacing: CGFloat = 0,
        foregroundColor: Color = .primary,
        alignment: TextAlignment = .leading
    ) {
        self.attributed = attributed
        self.textStyle = textStyle
        self.fontWeight = fontWeight
        self.lineSpacing = lineSpacing
        self.foregroundColor = foregroundColor
        self.alignment = alignment
    }

    var body: some View {
        if containsInlineCode(attributed) {
            MarkdownTextView(
                content: .inline(
                    attributed: attributed,
                    textStyle: nsFontTextStyle(for: textStyle),
                    fontWeight: nsFontWeight(for: fontWeight),
                    lineSpacing: lineSpacing,
                    foregroundColor: NSColor(foregroundColor),
                    alignment: nsTextAlignment(for: alignment)
                )
            )
        } else {
            Text(attributed)
                .font(.system(textStyle, weight: fontWeight))
                .lineSpacing(lineSpacing)
                .foregroundStyle(foregroundColor)
                .multilineTextAlignment(alignment)
                .textSelection(.enabled)
        }
    }
}

enum InlineCodeStyle {
    static let horizontalPadding: CGFloat = 4
    static let verticalPadding: CGFloat = 1
    static let outerSpacing: CGFloat = 1.5
    static let cornerRadius: CGFloat = 5
    /// 行頭のインラインコード背景がクリップされないようにする水平インセット。
    static let horizontalInset: CGFloat = horizontalPadding
    static let verticalInset: CGFloat = verticalPadding + 1

    static let backgroundColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            NSColor(srgbRed: 110 / 255, green: 118 / 255, blue: 129 / 255, alpha: 0.4)
        } else {
            NSColor(srgbRed: 175 / 255, green: 184 / 255, blue: 193 / 255, alpha: 0.25)
        }
    }
}

/// `NSCache` 上で値型のキーと値を扱うための軽量ラッパー。
@MainActor
final class ValueCache<Key: Hashable, Value> {
    private final class KeyBox: NSObject {
        let key: Key
        private let cachedHash: Int

        init(_ key: Key) {
            self.key = key
            self.cachedHash = key.hashValue
        }

        override var hash: Int { cachedHash }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? KeyBox else { return false }
            return cachedHash == other.cachedHash && key == other.key
        }
    }

    private final class ValueBox: NSObject {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private let cache = NSCache<KeyBox, ValueBox>()

    init(countLimit: Int) {
        cache.countLimit = countLimit
    }

    func getOrInsert(_ key: Key, compute: () -> Value) -> Value {
        let boxedKey = KeyBox(key)
        if let cached = cache.object(forKey: boxedKey) {
            return cached.value
        }
        let value = compute()
        cache.setObject(ValueBox(value), forKey: boxedKey)
        return value
    }
}

/// セル再利用時の再パース・再レイアウトを避けるための揮発性インメモリ描画キャッシュ。
@MainActor
final class MarkdownRenderCache {
    static let shared = MarkdownRenderCache()

    struct MeasuredEntry {
        let height: CGFloat
        let usedWidth: CGFloat
    }

    /// 構築済み `NSAttributedString` と幅別レイアウト計測結果をまとめて保持する参照型エントリ。
    /// `Coordinator` が参照を保持することで、`sizeThatFits` のホットパスから `Content` の再ハッシュと `NSCache` 参照を省く。
    @MainActor
    final class RenderedEntry {
        let attributedString: NSAttributedString
        let hasInlineCode: Bool
        let hasThematicBreaks: Bool
        var unconstrainedSize: CGSize?
        private var measuredSizes: [Int: MeasuredEntry] = [:]

        init(attributedString: NSAttributedString, hasInlineCode: Bool, hasThematicBreaks: Bool) {
            self.attributedString = attributedString
            self.hasInlineCode = hasInlineCode
            self.hasThematicBreaks = hasThematicBreaks
        }

        private static func quantizedWidth(_ width: CGFloat) -> Int? {
            guard width.isFinite else { return nil }
            return Int(round(width * 2))
        }

        func measuredSize(for width: CGFloat) -> MeasuredEntry? {
            guard let key = Self.quantizedWidth(width) else { return nil }
            return measuredSizes[key]
        }

        func setMeasuredSize(height: CGFloat, usedWidth: CGFloat, for width: CGFloat) {
            guard let key = Self.quantizedWidth(width) else { return }
            if measuredSizes.count >= 16 {
                measuredSizes.removeAll(keepingCapacity: true)
            }
            measuredSizes[key] = MeasuredEntry(height: height, usedWidth: usedWidth)
        }
    }

    private let segmentsCache = ValueCache<String, [MarkdownSegment]>(countLimit: 512)
    private let renderedCache = ValueCache<MarkdownTextViewRepresentable.Content, RenderedEntry>(countLimit: 512)

    func segments(for text: String) -> [MarkdownSegment] {
        segmentsCache.getOrInsert(text) {
            groupMarkdownSegments(splitMarkdownBlocks(text))
        }
    }

    fileprivate func renderedEntry(for content: MarkdownTextViewRepresentable.Content) -> RenderedEntry {
        renderedCache.getOrInsert(content) {
            let rendered: NSAttributedString
            let hasInlineCode: Bool
            let hasThematicBreaks: Bool
            switch content {
            case .inline(let attributed, let textStyle, let fontWeight, let lineSpacing, let foregroundColor, let alignment):
                rendered = makeInlineCodeNSAttributedString(
                    from: attributed,
                    textStyle: textStyle,
                    fontWeight: fontWeight,
                    lineSpacing: lineSpacing,
                    foregroundColor: foregroundColor,
                    alignment: alignment,
                    horizontalPadding: InlineCodeStyle.horizontalPadding,
                    outerSpacing: InlineCodeStyle.outerSpacing
                )
                hasInlineCode = Self.containsTrueAttribute(.inlineCode, in: rendered)
                hasThematicBreaks = false
            case .markdownBlocks(let blocks, let listIndentWidth, let foregroundColor):
                rendered = makeMarkdownNSAttributedString(
                    from: blocks,
                    listIndentWidth: listIndentWidth,
                    foregroundColor: foregroundColor,
                    horizontalPadding: InlineCodeStyle.horizontalPadding,
                    outerSpacing: InlineCodeStyle.outerSpacing
                )
                hasInlineCode = Self.containsTrueAttribute(.inlineCode, in: rendered)
                hasThematicBreaks = blocks.contains(.thematicBreak)
            }
            return RenderedEntry(
                attributedString: rendered,
                hasInlineCode: hasInlineCode,
                hasThematicBreaks: hasThematicBreaks
            )
        }
    }

    private static func containsTrueAttribute(_ key: NSAttributedString.Key, in string: NSAttributedString) -> Bool {
        var found = false
        string.enumerateAttribute(key, in: NSRange(location: 0, length: string.length), options: []) { value, _, stop in
            if value as? Bool == true {
                found = true
                stop.pointee = true
            }
        }
        return found
    }
}

/// `NSTextView` の `lineFragmentPadding` 分の水平オフセットを自身で相殺する Markdown テキストビュー。
private struct MarkdownTextView: View {
    let content: MarkdownTextViewRepresentable.Content

    var body: some View {
        MarkdownTextViewRepresentable(content: content)
            .padding(.horizontal, -InlineCodeStyle.horizontalInset)
    }
}

struct MarkdownTextViewRepresentable: NSViewRepresentable {
    enum Content: Hashable {
        case inline(
            attributed: AttributedString,
            textStyle: NSFont.TextStyle,
            fontWeight: NSFont.Weight,
            lineSpacing: CGFloat,
            foregroundColor: NSColor,
            alignment: NSTextAlignment
        )
        case markdownBlocks(
            blocks: [MarkdownBlock],
            listIndentWidth: CGFloat,
            foregroundColor: NSColor = .labelColor
        )

        var isLeadingAligned: Bool {
            switch self {
            case .inline(_, _, _, _, _, let alignment):
                alignment == .natural || alignment == .left
            case .markdownBlocks:
                true
            }
        }
    }

    let content: Content

    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> Coordinator {
        Coordinator(openURL: openURL)
    }

    func makeNSView(context: Context) -> NSTextView {
        makeTextView(coordinator: context.coordinator)
    }

    func makeTextView(coordinator: Coordinator) -> NSTextView {
        let textStorage = NSTextStorage()
        let layoutManager = MarkdownLayoutManager()
        let textContainer = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        textContainer.lineFragmentPadding = InlineCodeStyle.horizontalInset
        textContainer.widthTracksTextView = false
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)

        let textView = InlineCodeNSTextView(frame: .zero, textContainer: textContainer)
        textView.delegate = coordinator
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.allowsUndo = false
        textView.usesFindPanel = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.writingToolsBehavior = .none
        textView.postsFrameChangedNotifications = false
        textView.postsBoundsChangedNotifications = false
        textView.textContainerInset = NSSize(width: 0, height: InlineCodeStyle.verticalInset)
        textView.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .cursor: NSCursor.pointingHand,
        ]
        applyContent(to: textView, coordinator: coordinator)
        return textView
    }

    func updateNSView(_ textView: NSTextView, context: Context) {
        context.coordinator.openURL = openURL
        applyContent(to: textView, coordinator: context.coordinator)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView textView: NSTextView, context: Context) -> CGSize? {
        measureSize(proposal: proposal, in: textView, coordinator: context.coordinator)
    }

    func measureSize(proposal: ProposedViewSize, in textView: NSTextView, coordinator: Coordinator) -> CGSize? {
        guard let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return nil
        }
        let entry = coordinator.renderedEntry
        let verticalInset = textView.textContainerInset.height * 2

        guard let rawWidth = proposal.width, rawWidth.isFinite else {
            if let unconstrained = entry?.unconstrainedSize {
                return unconstrained
            }
            let measured = measureSize(
                width: .greatestFiniteMagnitude,
                textView: textView,
                layoutManager: layoutManager,
                textContainer: textContainer,
                verticalInset: verticalInset
            )
            entry?.unconstrainedSize = measured.size
            return measured.size
        }

        // NSHostingView.minSize() や HStack の最小幅プローブ（width == 0）は、
        // 外側の `.padding(.horizontal, -InlineCodeStyle.horizontalInset)` を通じて
        // `rawWidth == InlineCodeStyle.horizontalInset * 2`（実質テキスト幅 0）として届く。
        // ここで NSLayoutManager.ensureLayout を走らせると 1文字1行の極細レイアウトでメインスレッドをブロックし、
        // 直後の実幅レイアウトで textContainer.containerSize が再無効化されて二重レイアウトになる。
        let minimumUsableWidth = InlineCodeStyle.horizontalInset * 2
        if rawWidth <= minimumUsableWidth {
            return CGSize(width: minimumUsableWidth, height: coordinator.lastMeasurement?.size.height ?? 1)
        }

        let targetWidth = max(rawWidth, 1)
        if let last = coordinator.lastMeasurement {
            if abs(last.size.width - targetWidth) < 0.01 {
                return last.size
            }
            // 左揃えテキストを幅 last.size.width で折り返したときの最長行幅が last.usedWidth なら、
            // last.usedWidth <= targetWidth <= last.size.width の範囲では折り返し位置も高さも不変
            if content.isLeadingAligned,
               targetWidth <= last.size.width,
               targetWidth >= last.usedWidth {
                return CGSize(width: targetWidth, height: last.size.height)
            }
        }

        // 1 行に収まるテキストは、提案幅が理想幅以上である限り折り返しが発生せず高さが不変
        if let unconstrained = entry?.unconstrainedSize,
           targetWidth >= unconstrained.width {
            let size = CGSize(width: targetWidth, height: unconstrained.height)
            coordinator.lastMeasurement = (size: size, usedWidth: unconstrained.width)
            return size
        }

        if let cached = entry?.measuredSize(for: targetWidth) {
            let size = CGSize(width: targetWidth, height: cached.height)
            coordinator.lastMeasurement = (size: size, usedWidth: cached.usedWidth)
            return size
        }

        let measured = measureSize(
            width: targetWidth,
            textView: textView,
            layoutManager: layoutManager,
            textContainer: textContainer,
            verticalInset: verticalInset
        )
        let size = CGSize(width: targetWidth, height: measured.size.height)
        coordinator.lastMeasurement = (size: size, usedWidth: measured.usedWidth)
        entry?.setMeasuredSize(height: measured.size.height, usedWidth: measured.usedWidth, for: targetWidth)
        if measured.isSingleLine && measured.usedWidth < targetWidth {
            entry?.unconstrainedSize = CGSize(width: max(measured.usedWidth, 1), height: measured.size.height)
        }
        return size
    }

    private func measureSize(
        width targetWidth: CGFloat,
        textView: NSTextView,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer,
        verticalInset: CGFloat
    ) -> (size: CGSize, usedWidth: CGFloat, isSingleLine: Bool) {
        let inlineTextView = textView as? InlineCodeNSTextView
        let previousContainerWidth = textContainer.containerSize.width
        inlineTextView?.isMeasuringSize = true
        defer {
            // `sizeThatFits` は `Grid` 等のレイアウトプローブで実幅と異なる狭い幅を計測することがある。
            // `frame.width` が変わらない場合は `setFrameSize` が再呼出されないため、終了時に実フレーム幅へ戻す。
            let restoreWidth = textView.frame.width > 0 ? textView.frame.width : previousContainerWidth
            if restoreWidth > 0, restoreWidth < .greatestFiniteMagnitude {
                setTextContainerWidthIfNeeded(restoreWidth, on: textContainer)
            }
            inlineTextView?.isMeasuringSize = false
        }

        setTextContainerWidthIfNeeded(targetWidth, on: textContainer)
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        let usedWidth = ceil(used.maxX + textContainer.lineFragmentPadding)
        let measuredWidth = targetWidth.isFinite ? targetWidth : usedWidth
        let measuredHeight = ceil(used.height + verticalInset)
        let glyphCount = layoutManager.numberOfGlyphs
        let isSingleLine: Bool
        if glyphCount == 0 {
            isSingleLine = true
        } else {
            var effectiveRange = NSRange()
            _ = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &effectiveRange)
            isSingleLine = NSMaxRange(effectiveRange) >= glyphCount
        }
        return (CGSize(width: max(measuredWidth, 1), height: max(measuredHeight, 1)), usedWidth, isSingleLine)
    }

    private func applyContent(to textView: NSTextView, coordinator: Coordinator) {
        guard coordinator.lastContent != content else { return }
        coordinator.lastContent = content
        coordinator.invalidateSizeCache()

        let entry = MarkdownRenderCache.shared.renderedEntry(for: content)
        coordinator.renderedEntry = entry
        if let markdownLM = textView.layoutManager as? MarkdownLayoutManager {
            markdownLM.hasInlineCode = entry.hasInlineCode
            markdownLM.hasThematicBreaks = entry.hasThematicBreaks
        }
        let rendered = entry.attributedString
        if textView.textStorage?.isEqual(to: rendered) != true {
            textView.textStorage?.setAttributedString(rendered)
            textView.invalidateIntrinsicContentSize()
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var openURL: OpenURLAction
        var lastContent: Content?
        var renderedEntry: MarkdownRenderCache.RenderedEntry?
        var lastMeasurement: (size: CGSize, usedWidth: CGFloat)?

        init(openURL: OpenURLAction) {
            self.openURL = openURL
        }

        func invalidateSizeCache() {
            lastMeasurement = nil
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let url = link as? URL {
                openURL(url)
                return true
            }
            if let urlString = link as? String, let url = URL(string: urlString) {
                openURL(url)
                return true
            }
            return false
        }
    }
}

final class InlineCodeNSTextView: NSTextView {
    /// `measureSize` 実行中は `textContainer.containerSize` の変更に伴う再入 `setFrameSize` で
    /// 提案幅が古いフレーム幅に書き戻されないようにする。
    var isMeasuringSize = false

    /// `QuickLookPreviewController` が管理する `QLPreviewPanel` を `NSTextView` 自身の
    /// Responder Chain 実装（本文中の全リンクを順不同で列挙する既定挙動）に乗っ取られないようにする。
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        false
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard !isMeasuringSize,
              let textContainer,
              newSize.width > 0 else {
            return
        }
        setTextContainerWidthIfNeeded(newSize.width, on: textContainer)
    }
}

private func setTextContainerWidthIfNeeded(_ width: CGFloat, on textContainer: NSTextContainer) {
    guard abs(textContainer.containerSize.width - width) > 0.01
        || textContainer.containerSize.height != .greatestFiniteMagnitude else {
        return
    }
    textContainer.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
}

private final class MarkdownLayoutManager: NSLayoutManager {
    var hasInlineCode = true
    var hasThematicBreaks = true

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if hasInlineCode {
            drawInlineCodeBackgrounds(forGlyphRange: glyphsToShow, at: origin)
        }
        if hasThematicBreaks {
            drawThematicBreaks(forGlyphRange: glyphsToShow, at: origin)
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    private func drawThematicBreaks(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let textStorage, let textContainer = textContainers.first else { return }
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard charRange.length > 0 else { return }

        NSColor.separatorColor.setFill()
        let lineLeft = origin.x + textContainer.lineFragmentPadding
        let lineWidth = max(0, textContainer.size.width - textContainer.lineFragmentPadding * 2)

        textStorage.enumerateAttribute(.thematicBreak, in: charRange, options: []) { value, range, _ in
            guard value as? Bool == true, range.length > 0 else { return }
            let glyphRange = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateLineFragments(forGlyphRange: glyphRange) { lineRect, _, _, _, _ in
                let y = floor(origin.y + lineRect.midY)
                NSRect(x: lineLeft, y: y, width: lineWidth, height: 1).fill()
            }
        }
    }

    private func drawInlineCodeBackgrounds(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let textStorage, let textContainer = textContainers.first else { return }
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard charRange.length > 0 else { return }

        InlineCodeStyle.backgroundColor.setFill()

        textStorage.enumerateAttribute(.inlineCode, in: charRange, options: []) { value, range, _ in
            guard value as? Bool == true, range.length > 0 else { return }
            let codeGlyphRange = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let lastCharIndex = range.location + range.length - 1
            let trailingKern = (textStorage.attribute(.kern, at: lastCharIndex, effectiveRange: nil) as? CGFloat) ?? 0
            let fullRangeEndGlyph = NSMaxRange(codeGlyphRange)

            let nsString = textStorage.string as NSString
            enumerateLineFragments(forGlyphRange: codeGlyphRange) { _, usedRect, _, lineGlyphRange, _ in
                let intersectedGlyphs = NSIntersectionRange(codeGlyphRange, lineGlyphRange)
                guard intersectedGlyphs.length > 0 else { return }
                var lineCharRange = self.characterRange(forGlyphRange: intersectedGlyphs, actualGlyphRange: nil)
                let isLastFragment = NSMaxRange(intersectedGlyphs) >= fullRangeEndGlyph

                // 折り返し行の末尾空白で背景が余分に伸びないようトリムする
                if !isLastFragment {
                    while lineCharRange.length > 0 {
                        let lastChar = nsString.character(at: NSMaxRange(lineCharRange) - 1)
                        if lastChar == 0x20 || lastChar == 0x09 {
                            lineCharRange.length -= 1
                        } else {
                            break
                        }
                    }
                }
                guard lineCharRange.length > 0 else { return }

                let trimmedGlyphs = self.glyphRange(forCharacterRange: lineCharRange, actualCharacterRange: nil)
                let glyphBounds = self.boundingRect(forGlyphRange: trimmedGlyphs, in: textContainer)
                // boundingRect には lineSpacing が含まれうるため、縦方向は usedRect に合わせる
                let rawRect = CGRect(
                    x: glyphBounds.minX,
                    y: usedRect.minY,
                    width: glyphBounds.width,
                    height: usedRect.height
                )
                let adjusted = inlineCodeBackgroundRect(
                    for: rawRect.offsetBy(dx: origin.x, dy: origin.y),
                    horizontalPadding: InlineCodeStyle.horizontalPadding,
                    verticalPadding: InlineCodeStyle.verticalPadding,
                    trailingKern: isLastFragment ? trailingKern : 0,
                    outerSpacing: InlineCodeStyle.outerSpacing
                )
                let path = NSBezierPath(
                    roundedRect: adjusted,
                    xRadius: InlineCodeStyle.cornerRadius,
                    yRadius: InlineCodeStyle.cornerRadius
                )
                path.fill()
            }
        }
    }
}


/// 副作用: ローカル画像ファイルのヘッダのみを読み取り、向き補正後のピクセルサイズを返す。
nonisolated func localImagePixelSize(at url: URL) -> CGSize? {
    guard isReadableLocalFile(url),
          let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          isImageSource(source),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
          let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
          width > 0, height > 0 else {
        return nil
    }
    let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
    // EXIF orientation 5〜8 は 90°/270° 回転を伴うため幅と高さを入れ替える
    if (5...8).contains(orientation) {
        return CGSize(width: height, height: width)
    }
    return CGSize(width: width, height: height)
}

/// ローカル画像のデコード結果と表示サイズを保持する揮発性メモリキャッシュ。
@MainActor
final class LocalImageCache {
    static let markdown = LocalImageCache(countLimit: 64, maxDisplayWidth: 480, maxDisplayHeight: 480, maxDecodePixelSize: 960)
    static let toolCallThumbnail = LocalImageCache(countLimit: 128, maxDisplayWidth: 200, maxDisplayHeight: 120, maxDecodePixelSize: 400)

    let maxDisplayWidth: CGFloat
    let maxDisplayHeight: CGFloat
    nonisolated let maxDecodePixelSize: Int

    private let imageCache: NSCache<NSURL, NSImage>
    private var displaySizeCache: [URL: CGSize] = [:]
    private var failedURLs: Set<URL> = []

    private init(countLimit: Int, maxDisplayWidth: CGFloat, maxDisplayHeight: CGFloat, maxDecodePixelSize: Int) {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = countLimit
        self.imageCache = cache
        self.maxDisplayWidth = maxDisplayWidth
        self.maxDisplayHeight = maxDisplayHeight
        self.maxDecodePixelSize = maxDecodePixelSize
    }

    func cachedImage(for url: URL) -> NSImage? {
        imageCache.object(forKey: url as NSURL)
    }

    func cachedDisplaySize(for url: URL) -> CGSize? {
        displaySizeCache[url]
    }

    /// 副作用: 未キャッシュのローカル画像についてヘッダのみ読み取り、表示サイズまたは失敗状態を記録する。
    func displaySize(for url: URL) -> CGSize? {
        if let cached = displaySizeCache[url] {
            return cached
        }
        guard !failedURLs.contains(url) else {
            return nil
        }
        guard let pixelSize = localImagePixelSize(at: url) else {
            failedURLs.insert(url)
            return nil
        }
        let size = thumbnailDisplaySize(for: pixelSize, maxWidth: maxDisplayWidth, maxHeight: maxDisplayHeight)
        displaySizeCache[url] = size
        return size
    }

    func isKnownFailure(for url: URL) -> Bool {
        failedURLs.contains(url)
    }

    func store(_ image: NSImage, for url: URL) {
        failedURLs.remove(url)
        imageCache.setObject(image, forKey: url as NSURL)
        if displaySizeCache[url] == nil {
            displaySizeCache[url] = thumbnailDisplaySize(
                for: image.size,
                maxWidth: maxDisplayWidth,
                maxHeight: maxDisplayHeight
            )
        }
    }

    func recordFailure(for url: URL) {
        failedURLs.insert(url)
    }

    /// 副作用: 未キャッシュのローカル画像をバックグラウンドでデコードし、結果をキャッシュまたは失敗記録へ格納する。
    func loadImage(for url: URL, priority: TaskPriority = .userInitiated) async -> NSImage? {
        if let cached = cachedImage(for: url) {
            return cached
        }
        guard !isKnownFailure(for: url) else {
            return nil
        }
        let maxPixelSize = maxDecodePixelSize
        let decoded = await Task.detached(priority: priority) {
            guard !Task.isCancelled else { return nil as NSImage? }
            return loadLocalThumbnailImage(from: url, maxPixelSize: maxPixelSize)
        }.value
        if let decoded {
            store(decoded, for: url)
            return decoded
        }
        if !Task.isCancelled {
            recordFailure(for: url)
        }
        return nil
    }
}

/// Markdown の `![alt](url)` を画像として表示する。クリックすると本文中のリンクと同じく Quick Look または確認のうえ開く
private struct MarkdownImageView: View {
    let alt: String
    let url: URL

    var body: some View {
        if url.isFileURL {
            LocalMarkdownImageView(alt: alt, url: url)
        } else {
            RemoteMarkdownImageView(alt: alt, url: url)
        }
    }
}

private struct LocalMarkdownImageView: View {
    private enum LoadState {
        case loading
        case loaded(NSImage)
        case failed
    }

    let alt: String
    let url: URL

    @Environment(\.openURL) private var openURL
    @State private var loadState: LoadState

    init(alt: String, url: URL) {
        self.alt = alt
        self.url = url
        if let cached = LocalImageCache.markdown.cachedImage(for: url) {
            _loadState = State(initialValue: .loaded(cached))
        } else if LocalImageCache.markdown.isKnownFailure(for: url) {
            _loadState = State(initialValue: .failed)
        } else {
            _loadState = State(initialValue: .loading)
        }
    }

    var body: some View {
        let displaySize = LocalImageCache.markdown.displaySize(for: url)
        Group {
            switch (loadState, displaySize) {
            case (.loaded(let nsImage), let size?):
                markdownImageButton(Image(nsImage: nsImage), alt: alt, url: url, openURL: openURL)
                    .frame(width: size.width, height: size.height, alignment: .leading)
            case (.loading, let size?):
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .frame(width: size.width, height: size.height)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                    )
                    .overlay {
                        ProgressView()
                            .controlSize(.small)
                    }
            default:
                markdownImageFailurePlaceholder(url: url)
            }
        }
        .task(id: url) {
            await loadIfNeeded()
        }
    }

    /// 副作用: キャッシュにないローカル画像をバックグラウンドでデコードしてキャッシュへ格納する。
    private func loadIfNeeded() async {
        let cache = LocalImageCache.markdown
        if let cached = cache.cachedImage(for: url) {
            loadState = .loaded(cached)
            return
        }
        guard !cache.isKnownFailure(for: url) else {
            loadState = .failed
            return
        }
        let targetURL = url
        let maxPixelSize = cache.maxDecodePixelSize
        let decoded = await Task.detached(priority: .userInitiated) {
            loadLocalThumbnailImage(from: targetURL, maxPixelSize: maxPixelSize)
        }.value
        guard !Task.isCancelled else { return }
        if let decoded {
            cache.store(decoded, for: targetURL)
            loadState = .loaded(decoded)
        } else {
            cache.recordFailure(for: targetURL)
            loadState = .failed
        }
    }
}

private struct RemoteMarkdownImageView: View {
    let alt: String
    let url: URL

    @Environment(\.openURL) private var openURL

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                markdownImageButton(image, alt: alt, url: url, openURL: openURL)
                    .frame(
                        maxWidth: LocalImageCache.markdown.maxDisplayWidth,
                        maxHeight: LocalImageCache.markdown.maxDisplayHeight,
                        alignment: .leading
                    )
            case .failure:
                markdownImageFailurePlaceholder(url: url)
            default:
                ProgressView()
                    .controlSize(.small)
            }
        }
    }
}

private func markdownImageButton(_ image: Image, alt: String, url: URL, openURL: OpenURLAction) -> some View {
    Button { openURL(url) } label: {
        image
            .resizable()
            .aspectRatio(contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
    }
    .buttonStyle(.plain)
    .pointerStyle(.link)
    .accessibilityLabel(alt.isEmpty ? String(localized: "Image") : alt)
    .help(alt.isEmpty ? displayLocation(of: url) : alt)
}

private func markdownImageFailurePlaceholder(url: URL) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Label("Could not load image", systemImage: "photo")
            .font(.body)
            .foregroundStyle(.secondary)
        Text(displayLocation(of: url))
            .font(.system(.subheadline, design: .monospaced))
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
    }
}

/// 表示用の行き先。ファイルはホームを `~` に縮めたパス、それ以外は URL 全体
func displayLocation(of url: URL) -> String {
    url.isFileURL ? abbreviateHomePath(url.path) : url.absoluteString
}

private struct MarkdownTableView: View {
    let table: MarkdownTable

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow(alignment: .top) {
                ForEach(Array(table.headers.enumerated()), id: \.offset) { colIndex, header in
                    cellView(
                        text: header,
                        alignment: alignment(at: colIndex),
                        isHeader: true,
                        background: Color.primary.opacity(0.05)
                    )
                }
            }

            ForEach(Array(table.rows.enumerated()), id: \.offset) { rowIndex, row in
                Divider()
                    .gridCellUnsizedAxes(.horizontal)

                GridRow(alignment: .top) {
                    ForEach(Array(row.enumerated()), id: \.offset) { colIndex, cell in
                        cellView(
                            text: cell,
                            alignment: alignment(at: colIndex),
                            isHeader: false,
                            background: rowIndex.isMultiple(of: 2) ? .clear : Color.primary.opacity(0.02)
                        )
                    }
                }
            }
        }
        .background(Color.primary.opacity(0.02))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }

    private func alignment(at index: Int) -> MarkdownTableAlignment {
        guard table.alignments.indices.contains(index) else { return .leading }
        return table.alignments[index]
    }

    @ViewBuilder
    private func cellView(
        text: String,
        alignment: MarkdownTableAlignment,
        isHeader: Bool,
        background: Color
    ) -> some View {
        InlineMarkdownText(
            inlineMarkdown(text),
            textStyle: .body,
            fontWeight: isHeader ? .semibold : .regular,
            alignment: textAlignment(for: alignment)
        )
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: frameAlignment(for: alignment))
            .background(background)
    }

    private func frameAlignment(for alignment: MarkdownTableAlignment) -> Alignment {
        switch alignment {
        case .leading: return .topLeading
        case .center: return .top
        case .trailing: return .topTrailing
        }
    }

    private func textAlignment(for alignment: MarkdownTableAlignment) -> TextAlignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

private struct ThoughtBlockView: View {
    let text: String
    let timestamp: Date?
    let strategy: ThoughtTranslationStrategy
    @Environment(\.thoughtTranslationCache) private var translationCache
    @State private var showsOriginal = false

    private var cacheEntry: ThoughtTranslationCache.Entry? {
        translationCache?.entry(for: text, strategy: strategy, target: systemLanguage())
    }

    var body: some View {
        let entry = cacheEntry
        let hasTranslation = entry?.hasTranslations ?? false
        let rendered = entry?.renderedThought(showsOriginal: showsOriginal)
            ?? translatedThoughtParts(text, translations: [:])
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let title = rendered.title {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Thinking")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if hasTranslation {
                    Button(showsOriginal ? "Show Translation" : "Show Original") {
                        showsOriginal.toggle()
                    }
                    .buttonStyle(.link)
                    .font(.subheadline)
                    .fixedSize()
                }
                TimelineTimestampText(timestamp: timestamp)
            }

            if let body = rendered.body {
                InlineMarkdownText(
                    body,
                    lineSpacing: 3,
                    foregroundColor: .secondary
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct LiveDurationTimelineSchedule: TimelineSchedule {
    let startDate: Date

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> UnfoldFirstSequence<Date> {
        let origin = self.startDate
        let lowFrequency = mode == .lowFrequency
        return sequence(first: startDate) { current in
            nextLiveDurationTickDate(after: current, startDate: origin, lowFrequency: lowFrequency)
        }
    }
}

struct LiveDurationText: View {
    let startDate: Date

    var body: some View {
        Text("00m 00s")
            .font(.callout.monospacedDigit())
            .hidden()
            .accessibilityHidden(true)
            .overlay(alignment: .leading) {
                TimelineView(LiveDurationTimelineSchedule(startDate: startDate)) { context in
                    Text(formatLiveDuration(context.date.timeIntervalSince(startDate)))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
            }
    }
}

/// ツール呼び出しグループのサマリー文字列をセル再利用時に再ローカライズしないための揮発性キャッシュ。
@MainActor
private final class ToolCallSummaryCache {
    static let shared = ToolCallSummaryCache()

    private struct Key: Hashable {
        struct Item: Hashable {
            let toolCallId: String
            let name: String
            let title: String
            let kind: String?
            let status: ToolCallStatus
        }
        let items: [Item]
        let localeIdentifier: String
    }

    private let cache = ValueCache<Key, [ToolCallSummarySegment]>(countLimit: 512)

    func segments(for toolCalls: [ToolCallState], locale: Locale) -> [ToolCallSummarySegment] {
        let key = Key(
            items: toolCalls.map {
                Key.Item(
                    toolCallId: $0.toolCallId,
                    name: $0.name,
                    title: $0.title,
                    kind: $0.kind,
                    status: $0.status
                )
            },
            localeIdentifier: locale.identifier
        )
        return cache.getOrInsert(key) {
            summarizeToolCallGroup(toolCalls, locale: locale)
        }
    }
}

struct ToolCallGroupView: View {
    let toolCalls: [ToolCallState]
    var cwd: String? = nil
    var showFileDiffs: Bool = true
    @Environment(\.locale) private var locale
    @State private var isExpanded: Bool
    @State private var probedImagePaths: Set<String> = []

    init(
        toolCalls: [ToolCallState],
        cwd: String? = nil,
        initiallyExpanded: Bool = false,
        showFileDiffs: Bool = true
    ) {
        self.toolCalls = toolCalls
        self.cwd = cwd
        self.showFileDiffs = showFileDiffs
        _isExpanded = State(initialValue: initiallyExpanded)
    }

    private var segments: [ToolCallSummarySegment] {
        ToolCallSummaryCache.shared.segments(for: toolCalls, locale: locale)
    }

    private var diffs: [ACPFileDiff] {
        toolCallGroupDiffs(for: toolCalls)
    }

    private var groupStatus: ToolCallGroupStatus {
        toolCallGroupStatus(toolCalls)
    }

    private var durationText: String? {
        toolCallGroupDuration(toolCalls).map(formatToolCallDuration)
    }

    var body: some View {
        let candidateURLs = isExpanded ? [] : toolCallGroupCandidateImageFileURLs(for: toolCalls, cwd: cwd)
        let resolvedImagePaths = resolvedToolCallImagePaths(for: candidateURLs, probed: probedImagePaths)
        let thumbnails = isExpanded
            ? []
            : toolCallGroupThumbnails(for: toolCalls, cwd: cwd, resolvedImagePaths: resolvedImagePaths)

        VStack(alignment: .leading, spacing: 8) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    switch groupStatus {
                    case .active:
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 12, height: 12)
                    case .failed:
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(.red)
                    case .completed:
                        EmptyView()
                    }

                    HStack(spacing: 0) {
                        ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                            if index > 0 {
                                Text(", ")
                                    .foregroundStyle(.tertiary)
                            }
                            if segment.category == .other {
                                Image(systemName: "wrench.and.screwdriver")
                                    .font(.callout)
                                    .foregroundStyle(.tertiary)
                                    .padding(.trailing, 4)
                            }
                            Text(segment.text)
                                .foregroundStyle(segment.isActive ? HierarchicalShapeStyle.secondary : .tertiary)
                        }
                    }
                    .font(.title3)
                    .lineLimit(1)
                    .truncationMode(.tail)

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.tertiary)

                    if groupStatus == .active, let startDate = toolCallGroupStartDate(toolCalls) {
                        LiveDurationText(startDate: startDate)
                    } else if let durationText {
                        Text(durationText)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .fixedSize()
                    }

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(toolCallGroupRows(toolCalls)) { row in
                        switch row {
                        case .toolCall(let toolCall):
                            ToolCallCardView(toolCall: toolCall, timestamp: nil, cwd: cwd, showFileDiffs: showFileDiffs)
                        case .thinking(_, let duration):
                            ToolCallGroupThinkingRow(duration: duration)
                        }
                    }
                }
                .padding(.leading, 8)
            } else {
                if !thumbnails.isEmpty {
                    ToolCallThumbnailStripView(thumbnails: thumbnails)
                }
                if showFileDiffs {
                    let groupDiffs = diffs
                    if !groupDiffs.isEmpty {
                        ToolCallDiffListView(diffs: groupDiffs, cwd: cwd)
                    }
                }
            }
        }
        .task(id: candidateURLs) {
            guard !candidateURLs.isEmpty else { return }
            let resolved = await probeToolCallCandidateImages(for: candidateURLs)
            if !resolved.isEmpty {
                probedImagePaths.formUnion(resolved)
            }
        }
    }
}

private struct ToolCallGroupThinkingRow: View {
    let duration: TimeInterval

    var body: some View {
        HStack(spacing: 6) {
            Label("Thinking", systemImage: "brain")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(formatToolCallDuration(duration))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.tertiary)
                .fixedSize()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct AskQuestionCardView: View {
    let toolCall: ToolCallState
    let timestamp: Date?

    private var durationText: String? {
        toolCallDuration(toolCall).map(formatToolCallDuration)
    }

    var body: some View {
        let entries = askQuestionEntries(for: toolCall)
        let firstEntryID = entries.first?.id

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if toolCall.status.isActive {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 14, height: 14)
                } else {
                    Image(systemName: "questionmark.bubble.fill")
                        .foregroundStyle(toolCall.status == .failed ? .red : .blue)
                }
                Text("Question")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                if toolCall.status.isActive {
                    Text("Waiting for answer")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.15), in: Capsule())
                        .foregroundStyle(.orange)
                    if let startDate = toolCall.startedAt {
                        LiveDurationText(startDate: startDate)
                    }
                } else if toolCall.status == .failed {
                    Text(toolCall.status.label)
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.red.opacity(0.15), in: Capsule())
                        .foregroundStyle(.red)
                } else if let durationText {
                    Text(durationText)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
                Spacer()
                TimelineTimestampText(timestamp: timestamp)
            }

            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(entries) { entry in
                        if entry.id != firstEntryID {
                            Divider()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            if !entry.question.isEmpty {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    if entries.count > 1 {
                                        Text("Q\(entry.index)")
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.primary.opacity(0.08), in: Capsule())
                                            .fixedSize()
                                    }
                                    Text(entry.question)
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }

                            if let answer = entry.answer, !answer.isEmpty {
                                Text(answer)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.leading, 14)
                                    .padding(.trailing, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        Color.accentColor.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )
                                    .overlay(alignment: .leading) {
                                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                            .fill(Color.accentColor.opacity(0.75))
                                            .frame(width: 3)
                                            .padding(.vertical, 5)
                                            .padding(.leading, 5)
                                    }
                            } else if toolCall.status.isActive {
                                Text("Waiting for your response…")
                                    .font(.callout)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
        }
        .timelineCard()
    }
}

struct ToolCallCardView: View {
    let toolCall: ToolCallState
    let timestamp: Date?
    var cwd: String? = nil
    var showFileDiffs: Bool = true
    @State private var isExpanded = false
    @State private var probedImagePaths: Set<String> = []

    private var durationText: String? {
        toolCallDuration(toolCall).map(formatToolCallDuration)
    }

    var body: some View {
        let candidateURLs = toolCallCandidateImageFileURLs(for: toolCall, cwd: cwd)
        let resolvedImagePaths = resolvedToolCallImagePaths(for: candidateURLs, probed: probedImagePaths)
        let thumbnails = toolCallThumbnails(for: toolCall, cwd: cwd, resolvedImagePaths: resolvedImagePaths)

        VStack(alignment: .leading, spacing: 6) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    statusIcon
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(toolCall.name.isEmpty ? String(localized: "Tool") : toolCall.name)
                                .font(.body.monospaced().weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(toolCall.status.label)
                                .font(.callout.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(statusColor.opacity(0.15), in: Capsule())
                                .foregroundStyle(statusColor)
                            if toolCall.status.isActive, let startDate = toolCall.startedAt {
                                LiveDurationText(startDate: startDate)
                            } else if let durationText {
                                Text(durationText)
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                    .fixedSize()
                            }
                        }
                        if let action = agyTaskAction(of: toolCall) {
                            AgyTaskActionLabel(action: action)
                        } else if let subagent = agySubagentInvocation(of: toolCall) {
                            AgySubagentInvocationLabel(invocation: subagent)
                        } else if let action = agySubagentManagementAction(of: toolCall) {
                            AgySubagentManagementLabel(action: action)
                        } else {
                            Text(toolCall.displayTitle)
                                .font(.body.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(.primary)
                            if let optionsSummary = agyReadFileOptionsSummary(of: toolCall) {
                                Text(verbatim: optionsSummary)
                                    .font(.caption.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer()
                    TimelineTimestampText(timestamp: timestamp)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !thumbnails.isEmpty {
                ToolCallThumbnailStripView(thumbnails: thumbnails)
                    .padding(.top, 2)
            }

            if showFileDiffs, !toolCall.diffs.isEmpty {
                ToolCallDiffListView(diffs: toolCall.diffs, cwd: cwd)
                    .padding(.top, 2)
            }

            if isExpanded {
                Divider()
                if let subagent = agySubagentInvocation(of: toolCall), !subagent.prompt.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Prompt")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(subagent.prompt)
                            .font(.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if let inputText = toolCall.inputText {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Input")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(inputText)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
                if let outputText = toolCall.outputText, !outputText.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Output")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ScrollView([.horizontal, .vertical], showsIndicators: true) {
                            Text(outputText)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 240)
                    }
                }
            }
        }
        .timelineCard()
        .task(id: candidateURLs) {
            guard !candidateURLs.isEmpty else { return }
            let resolved = await probeToolCallCandidateImages(for: candidateURLs)
            if !resolved.isEmpty {
                probedImagePaths.formUnion(resolved)
            }
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch toolCall.status {
        case .inProgress:
            ProgressView()
                .controlSize(.small)
                .frame(width: 14, height: 14)
        case .pending:
            Image(systemName: "clock")
                .foregroundStyle(.orange)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        case .other:
            Image(systemName: "wrench")
                .foregroundStyle(.secondary)
        }
    }

    private var statusColor: Color {
        switch toolCall.status {
        case .pending: return .orange
        case .inProgress: return .blue
        case .completed: return .green
        case .failed: return .red
        case .other: return .secondary
        }
    }
}

private struct AgySubagentInvocationLabel: View {
    let invocation: AgySubagentInvocation

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Label {
                    Text(invocation.displayName)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } icon: {
                    Image(systemName: "person.2")
                        .foregroundStyle(.secondary)
                }
                .font(.body)
                .foregroundStyle(.primary)

                if !invocation.detailLabel.isEmpty {
                    Text(invocation.detailLabel)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
            }
            if !invocation.prompt.isEmpty {
                Text(invocation.prompt)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }
}

private struct AgySubagentManagementLabel: View {
    let action: AgySubagentManagementAction

    var body: some View {
        Label {
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
        } icon: {
            Image(systemName: symbolName)
                .foregroundStyle(tint)
        }
        .font(.body)
    }

    private var title: String {
        switch action {
        case .list: String(localized: "List subagents")
        case .kill(let count): String(localized: "Stop \(count) subagents")
        case .killAll: String(localized: "Stop all subagents")
        }
    }

    private var symbolName: String {
        switch action {
        case .list: "list.bullet"
        case .kill, .killAll: "stop.circle"
        }
    }

    private var tint: Color {
        switch action {
        case .list: .secondary
        case .kill, .killAll: .red
        }
    }
}

private struct ToolCallThumbnailStripView: View {
    let thumbnails: [ToolCallThumbnail]
    @State private var missingFileURL: URL?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(thumbnails) { thumbnail in
                    ToolCallThumbnailView(thumbnail: thumbnail) {
                        QuickLookPreviewController.shared.show(
                            thumbnails: thumbnails,
                            selecting: thumbnail.id
                        ) { missingURL in
                            missingFileURL = missingURL
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .alert(
            "File not found",
            isPresented: Binding(
                get: { missingFileURL != nil },
                set: { isPresented in
                    if !isPresented {
                        missingFileURL = nil
                    }
                }
            ),
            presenting: missingFileURL
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { url in
            Text(displayLocation(of: url))
        }
    }
}

struct ToolCallThumbnailView: View {
    let thumbnail: ToolCallThumbnail
    let onPreview: () -> Void
    @State private var loadedImage: NSImage?

    init(thumbnail: ToolCallThumbnail, onPreview: @escaping () -> Void) {
        self.thumbnail = thumbnail
        self.onPreview = onPreview
        switch thumbnail {
        case .inline(let image):
            _loadedImage = State(initialValue: cachedInlineImage(for: image))
        case .file(let url):
            _loadedImage = State(initialValue: LocalImageCache.toolCallThumbnail.cachedImage(for: url))
        }
    }

    var body: some View {
        ZStack {
            if let nsImage = loadedImage {
                thumbnailContainer(nsImage)
            } else if case .file(let url) = thumbnail,
                      !LocalImageCache.toolCallThumbnail.isKnownFailure(for: url) {
                let placeholderSize = LocalImageCache.toolCallThumbnail.cachedDisplaySize(for: url)
                    ?? CGSize(width: 120, height: 80)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .frame(width: placeholderSize.width, height: placeholderSize.height)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                    )
            }
        }
        .task(id: thumbnail) {
            await loadIfNeeded()
        }
    }

    /// 副作用: メモリキャッシュにないローカル画像サムネイルをバックグラウンドでデコードしてキャッシュへ格納する。
    private func loadIfNeeded() async {
        switch thumbnail {
        case .inline(let image):
            if loadedImage == nil {
                loadedImage = cachedInlineImage(for: image)
            }
        case .file(let url):
            guard let decoded = await LocalImageCache.toolCallThumbnail.loadImage(for: url) else {
                return
            }
            guard !Task.isCancelled else { return }
            loadedImage = decoded
        }
    }

    @ViewBuilder
    private func thumbnailContainer(_ nsImage: NSImage) -> some View {
        let displaySize = thumbnailDisplaySize(for: nsImage.size)
        let styled = Image(nsImage: nsImage)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: displaySize.width, height: displaySize.height)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )

        if let url = thumbnail.fileURL {
            Button {
                onPreview()
            } label: {
                styled
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .accessibilityLabel(thumbnail.label)
            .help(displayLocation(of: url))
        } else {
            styled
                .accessibilityLabel(thumbnail.label)
                .help(thumbnail.label)
        }
    }
}

/// 副作用: 指定した URL が読み取り可能なローカルファイルかどうかを確認する。
nonisolated func isReadableLocalFile(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
          !isDirectory.boolValue else {
        return false
    }
    return FileManager.default.isReadableFile(atPath: url.path)
}

/// `CGImageSource` が PDF 等ではなく画像フォーマットであるかを判定する。
private nonisolated func isImageSource(_ source: CGImageSource) -> Bool {
    guard let typeID = CGImageSourceGetType(source) as String?,
          let type = UTType(typeID) else {
        return false
    }
    return type.conforms(to: .image)
}

@MainActor
private func resolvedToolCallImagePaths(for urls: [URL], probed: Set<String>) -> Set<String> {
    guard !urls.isEmpty else { return probed }
    let cache = LocalImageCache.toolCallThumbnail
    var paths = probed
    for url in urls where cache.cachedImage(for: url) != nil {
        paths.insert(url.standardizedFileURL.path)
    }
    return paths
}

/// 副作用: 拡張子からは画像と断定できない候補ファイルの内容をバックグラウンドで検査・デコードし、
/// 画像だったファイルのみキャッシュへ格納して正規化パスを返す。
@MainActor
private func probeToolCallCandidateImages(for urls: [URL]) async -> Set<String> {
    guard !urls.isEmpty else { return [] }
    let cache = LocalImageCache.toolCallThumbnail
    var resolved = resolvedToolCallImagePaths(for: urls, probed: [])
    let uncached = urls.filter {
        !resolved.contains($0.standardizedFileURL.path) && !cache.isKnownFailure(for: $0)
    }
    guard !uncached.isEmpty else {
        return resolved
    }

    await withTaskGroup(of: String?.self) { group in
        for url in uncached {
            group.addTask { @MainActor in
                guard await cache.loadImage(for: url, priority: .medium) != nil else {
                    return nil
                }
                return url.standardizedFileURL.path
            }
        }
        for await path in group {
            if let path {
                resolved.insert(path)
            }
        }
    }
    return resolved
}

/// 副作用: ローカル画像ファイルからサムネイル用の `NSImage` を読み込む。
nonisolated func loadLocalThumbnailImage(from url: URL, maxPixelSize: Int = 400) -> NSImage? {
    guard isReadableLocalFile(url),
          let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          isImageSource(source) else {
        return nil
    }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        return nil
    }
    return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
}
private struct ErrorBannerView: View {
    let text: String
    let timestamp: Date?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(text)
                .font(.title3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            TimelineTimestampText(timestamp: timestamp)
                .padding(.top, 2)
        }
        .padding(10)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.red.opacity(0.25), lineWidth: 1)
        )
    }
}

struct PermissionRequestCardView: View {
    let request: ACPPermissionRequest
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(.orange)
                Text("Permission Required: \(request.toolName)")
                    .font(.title2.weight(.semibold))
                Spacer()
            }

            if !request.argsText.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(request.argsText)
                        .font(.system(.title3, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            HStack(spacing: 8) {
                Spacer()
                ForEach(request.options) { option in
                    if option.isAllow {
                        Button(option.name) {
                            onSelect(option.optionId)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button(option.name) {
                            onSelect(option.optionId)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }
}

struct ElicitationCardView: View {
    let request: ACPElicitationRequest
    let onRespond: (ElicitationResponse) -> Void
    private let pages: [ElicitationPage]
    @State private var inputs: [String: JSONValue]
    @State private var otherSelectedFields: Set<String>
    @State private var currentPageIndex: Int
    @FocusState private var focusedOtherField: String?

    init(
        request: ACPElicitationRequest,
        initialPageIndex: Int = 0,
        onRespond: @escaping (ElicitationResponse) -> Void
    ) {
        self.request = request
        self.onRespond = onRespond
        let grouped = groupElicitationFields(request.fields)
        self.pages = grouped
        let initialInputs = initialElicitationInputs(for: request.fields)
        _inputs = State(initialValue: initialInputs)
        _otherSelectedFields = State(
            initialValue: initialElicitationOtherSelections(for: request.fields, inputs: initialInputs)
        )
        let maxIndex = max(grouped.count - 1, 0)
        _currentPageIndex = State(initialValue: min(max(initialPageIndex, 0), maxIndex))
    }

    private var content: [String: JSONValue]? {
        elicitationContent(fields: request.fields, inputs: inputs)
    }

    private var safePageIndex: Int {
        min(max(currentPageIndex, 0), max(pages.count - 1, 0))
    }

    private var hasMultiplePages: Bool {
        pages.count > 1
    }

    private var isFirstPage: Bool {
        safePageIndex == 0
    }

    private var isLastPage: Bool {
        safePageIndex >= pages.count - 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "questionmark.bubble.fill")
                    .foregroundStyle(.blue)
                Text(request.message)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                Spacer()
                if hasMultiplePages {
                    HStack(spacing: 6) {
                        Button {
                            currentPageIndex = max(safePageIndex - 1, 0)
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isFirstPage)
                        .help("Previous Question")
                        .accessibilityLabel("Previous Question")

                        Text("\(safePageIndex + 1) / \(pages.count)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 36)

                        Button {
                            currentPageIndex = min(safePageIndex + 1, pages.count - 1)
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isLastPage)
                        .help("Next Question")
                        .accessibilityLabel("Next Question")
                    }
                }
            }

            if pages.indices.contains(safePageIndex) {
                ForEach(pages[safePageIndex].items) { item in
                    pageItemView(item)
                }
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Decline") {
                    onRespond(.decline)
                }
                .buttonStyle(.bordered)
                if hasMultiplePages && !isLastPage {
                    Button("Submit") {
                        if let content { onRespond(.accept(content)) }
                    }
                    .buttonStyle(.bordered)
                    .disabled(content == nil)

                    Button {
                        currentPageIndex = min(safePageIndex + 1, pages.count - 1)
                    } label: {
                        HStack(spacing: 4) {
                            Text("Next")
                            Image(systemName: "chevron.right")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Submit") {
                        if let content { onRespond(.accept(content)) }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(content == nil)
                }
            }
        }
        .padding(12)
        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.blue.opacity(0.35), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func pageItemView(_ item: ElicitationPageItem) -> some View {
        switch item {
        case .field(let field):
            fieldView(field)
        case .singleSelectWithOther(let select, let options, let other):
            singleSelectWithOtherView(select: select, options: options, other: other)
        }
    }

    @ViewBuilder
    private func singleSelectWithOtherView(
        select: ElicitationField,
        options: [ElicitationOption],
        other: ElicitationField
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            fieldLabel(select)
            Picker(select.label, selection: singleSelectWithOtherBinding(selectName: select.name, otherName: other.name)) {
                ForEach(options) { option in
                    Text(option.title)
                        .tag(Optional(ElicitationSingleSelectChoice.option(option.value)))
                }
                Text(other.label)
                    .tag(Optional(ElicitationSingleSelectChoice.other))
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 4) {
                TextField(other.label, text: otherTextBinding(selectName: select.name, otherName: other.name))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($focusedOtherField, equals: other.name)
                    .simultaneousGesture(
                        TapGesture().onEnded {
                            selectOther(selectName: select.name)
                        }
                    )
                fieldDescription(other.description)
            }
            .padding(.leading, 20)

            fieldDescription(select.description)
        }
    }

    @ViewBuilder
    private func fieldView(_ field: ElicitationField) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            switch field.kind {
            case .boolean:
                Toggle(field.label, isOn: boolBinding(field.name))
                    .toggleStyle(.checkbox)
            case .text, .number:
                fieldLabel(field)
                TextField(field.label, text: textBinding(field.name))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
            case .singleSelect(let options):
                fieldLabel(field)
                Picker(field.label, selection: selectionBinding(field.name)) {
                    ForEach(options) { option in
                        Text(option.title).tag(Optional(option.value))
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            case .multiSelect(let options):
                fieldLabel(field)
                ForEach(options) { option in
                    Toggle(option.title, isOn: multiSelectionBinding(field.name, value: option.value))
                        .toggleStyle(.checkbox)
                }
            }
            fieldDescription(field.description)
        }
    }

    @ViewBuilder
    private func fieldDescription(_ description: String?) -> some View {
        if let description, !description.isEmpty {
            Text(description)
                .font(.body)
                .foregroundStyle(.secondary)
        }
    }

    /// 表示名のない 1 項目だけのフォームでは、質問文が見出しを兼ねるので項目名は出さない
    @ViewBuilder
    private func fieldLabel(_ field: ElicitationField) -> some View {
        if request.fields.count > 1 || field.title != nil {
            Text(field.isRequired ? "\(field.label) *" : field.label)
                .font(.title3.weight(.medium))
        }
    }

    private func selectOther(selectName: String) {
        if !otherSelectedFields.contains(selectName) {
            otherSelectedFields.insert(selectName)
        }
        if inputs[selectName] != nil {
            inputs.removeValue(forKey: selectName)
        }
    }

    private func singleSelectWithOtherBinding(
        selectName: String,
        otherName: String
    ) -> Binding<ElicitationSingleSelectChoice?> {
        Binding(
            get: {
                singleSelectChoice(
                    for: selectName,
                    inputs: inputs,
                    otherSelectedFields: otherSelectedFields
                )
            },
            set: { choice in
                switch choice {
                case .option(let value):
                    otherSelectedFields.remove(selectName)
                    inputs[selectName] = .string(value)
                    if focusedOtherField == otherName {
                        focusedOtherField = nil
                    }
                case .other:
                    selectOther(selectName: selectName)
                    focusedOtherField = otherName
                case nil:
                    otherSelectedFields.remove(selectName)
                    inputs.removeValue(forKey: selectName)
                }
            }
        )
    }

    private func otherTextBinding(selectName: String, otherName: String) -> Binding<String> {
        Binding(
            get: { inputs[otherName]?.stringValue ?? "" },
            set: { newValue in
                let current = inputs[otherName]?.stringValue ?? ""
                if newValue != current {
                    selectOther(selectName: selectName)
                }
                inputs[otherName] = .string(newValue)
            }
        )
    }

    private func textBinding(_ name: String) -> Binding<String> {
        Binding(
            get: { inputs[name]?.stringValue ?? "" },
            set: { inputs[name] = .string($0) }
        )
    }

    private func boolBinding(_ name: String) -> Binding<Bool> {
        Binding(
            get: { inputs[name]?.boolValue ?? false },
            set: { inputs[name] = .bool($0) }
        )
    }

    private func selectionBinding(_ name: String) -> Binding<String?> {
        Binding(
            get: { inputs[name]?.stringValue },
            set: { inputs[name] = $0.map(JSONValue.string) }
        )
    }

    private func multiSelectionBinding(_ name: String, value: String) -> Binding<Bool> {
        Binding(
            get: { inputs[name]?.arrayValue?.contains(.string(value)) ?? false },
            set: { isOn in
                let others = (inputs[name]?.arrayValue ?? []).filter { $0 != .string(value) }
                inputs[name] = .array(isOn ? others + [.string(value)] : others)
            }
        )
    }
}

// MARK: - Lightweight Markdown Block Splitter

nonisolated enum MarkdownTableAlignment: Hashable, Sendable {
    case leading
    case center
    case trailing
}

nonisolated struct MarkdownTable: Hashable, Sendable {
    let headers: [String]
    let alignments: [MarkdownTableAlignment]
    let rows: [[String]]
}

nonisolated enum MarkdownListMarker: Hashable, Sendable {
    case bullet
    /// 原文どおりの番号（`1.`、`2)` など）
    case ordered(String)
}

nonisolated struct MarkdownListItem: Hashable, Sendable {
    let marker: MarkdownListMarker
    /// 入れ子の深さ（0 が最上位）
    let depth: Int
    var text: String
}

nonisolated enum MarkdownBlock: Hashable, Sendable {
    case heading(level: Int, text: String)
    case thematicBreak
    case prose(String)
    case list([MarkdownListItem])
    case blockquote([MarkdownBlock])
    case code(language: String, content: String)
    case table(MarkdownTable)
    case image(alt: String, url: URL)
}

nonisolated func splitMarkdownBlocks(_ markdown: String) -> [MarkdownBlock] {
    let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
    return splitMarkdownBlocks(lines: normalized.components(separatedBy: "\n"), blockquoteDepth: 0)
}

private nonisolated let maxMarkdownBlockquoteDepth = 8

private nonisolated func splitMarkdownBlocks(
    lines: [String],
    blockquoteDepth: Int
) -> [MarkdownBlock] {
    var blocks: [MarkdownBlock] = []
    var proseLines: [String] = []
    var listItems: [MarkdownListItem] = []
    /// 開いているリスト項目のマーカーのインデント（入れ子の深さを決める）
    var listIndents: [Int] = []
    var codeLines: [String] = []
    var openFence: CodeFence?

    func flushProse() {
        let joined = proseLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        if !joined.isEmpty {
            blocks.append(.prose(joined))
        }
        proseLines.removeAll()
    }

    func flushList() {
        if !listItems.isEmpty {
            blocks.append(.list(listItems))
        }
        listItems.removeAll()
        listIndents.removeAll()
    }

    func flushOpenBlocks() {
        flushProse()
        flushList()
    }

    var index = 0

    while index < lines.count {
        let line = lines[index]
        if let fence = openFence {
            if isCodeFenceClose(line, matching: fence) {
                blocks.append(.code(language: fence.language, content: codeLines.joined(separator: "\n")))
                codeLines.removeAll()
                openFence = nil
            } else {
                codeLines.append(stripLeadingIndent(line, upTo: fence.indent))
            }
            index += 1
        } else if let fence = parseCodeFenceOpen(line) {
            flushOpenBlocks()
            openFence = fence
            index += 1
        } else if index + 1 < lines.count,
                  let (headers, alignments) = parseMarkdownTableHeader(
                    headerLine: line,
                    separatorLine: lines[index + 1]
                  ) {
            flushOpenBlocks()
            index += 2
            var rows: [[String]] = []
            while index < lines.count {
                let rowLine = lines[index]
                let trimmed = rowLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty
                    || parseCodeFenceOpen(rowLine) != nil
                    || parseMarkdownHeading(rowLine) != nil
                    || parseBlockquoteLine(rowLine) != nil
                    || isThematicBreak(rowLine)
                    || !rowLine.contains("|") {
                    break
                }
                let rawCells = splitMarkdownTableCells(rowLine)
                let normalizedRow: [String]
                if rawCells.count < headers.count {
                    normalizedRow = rawCells + Array(repeating: "", count: headers.count - rawCells.count)
                } else if rawCells.count > headers.count {
                    normalizedRow = Array(rawCells.prefix(headers.count))
                } else {
                    normalizedRow = rawCells
                }
                rows.append(normalizedRow)
                index += 1
            }
            blocks.append(.table(MarkdownTable(headers: headers, alignments: alignments, rows: rows)))
        } else if blockquoteDepth < maxMarkdownBlockquoteDepth,
                  let firstQuoted = parseBlockquoteLine(line) {
            flushOpenBlocks()
            var quotedLines = [String(firstQuoted)]
            index += 1
            while index < lines.count, let nextQuoted = parseBlockquoteLine(lines[index]) {
                quotedLines.append(String(nextQuoted))
                index += 1
            }
            let innerBlocks = splitMarkdownBlocks(
                lines: quotedLines,
                blockquoteDepth: blockquoteDepth + 1
            )
            if !innerBlocks.isEmpty {
                blocks.append(.blockquote(innerBlocks))
            }
        } else if let heading = parseMarkdownHeading(line) {
            flushOpenBlocks()
            blocks.append(.heading(level: heading.level, text: heading.text))
            index += 1
        } else if isThematicBreak(line) {
            flushOpenBlocks()
            blocks.append(.thematicBreak)
            index += 1
        } else if let image = parseMarkdownImageLine(line) {
            flushOpenBlocks()
            blocks.append(.image(alt: image.alt, url: image.url))
            index += 1
        } else if let item = parseMarkdownListItem(line) {
            flushProse()
            while let last = listIndents.last, last >= item.indent {
                listIndents.removeLast()
            }
            // 最上位のマーカーの種類（箇条書き・番号付き）が変わったら別のリストにする
            if listIndents.isEmpty,
               let previous = listItems.last(where: { $0.depth == 0 }),
               (previous.marker == .bullet) != (item.marker == .bullet) {
                flushList()
            }
            listItems.append(MarkdownListItem(marker: item.marker, depth: listIndents.count, text: item.text))
            listIndents.append(item.indent)
            index += 1
        } else if line.allSatisfy(\.isWhitespace) {
            // 空行を挟んでも次の行がリスト項目なら同じリストが続く
            let nextLine = lines[(index + 1)...].first { !$0.allSatisfy(\.isWhitespace) }
            if nextLine.flatMap(parseMarkdownListItem) == nil {
                flushList()
            }
            proseLines.append(line)
            index += 1
        } else if !listItems.isEmpty {
            // リスト項目の継続行（遅延継続行を含む）は直前の項目の本文に続ける
            listItems[listItems.count - 1].text += "\n" + line.trimmingCharacters(in: .whitespaces)
            index += 1
        } else {
            proseLines.append(line)
            index += 1
        }
    }

    if let fence = openFence {
        blocks.append(.code(language: fence.language, content: codeLines.joined(separator: "\n")))
    } else {
        flushOpenBlocks()
    }

    return blocks
}

private nonisolated struct CodeFence: Equatable {
    let character: Character
    let length: Int
    let indent: Int
    let language: String
}

/// インデントされたものを含むコードフェンス開始行（```` ``` ```` / `~~~`、3 文字以上）を解釈する
private nonisolated func parseCodeFenceOpen(_ line: String) -> CodeFence? {
    let leading = line.prefix(while: { $0 == " " || $0 == "\t" })
    let rest = line.dropFirst(leading.count)
    guard let fenceChar = rest.first, fenceChar == "`" || fenceChar == "~" else { return nil }
    let fenceRun = rest.prefix(while: { $0 == fenceChar })
    guard fenceRun.count >= 3 else { return nil }
    let info = rest.dropFirst(fenceRun.count)
    // CommonMark 4.5: バッククォートフェンスの info string にバッククォートは含めない（```inline``` の誤検出を防ぐ）
    if fenceChar == "`", info.contains("`") {
        return nil
    }
    let indent = leading.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    let language = info.trimmingCharacters(in: .whitespaces)
    return CodeFence(character: fenceChar, length: fenceRun.count, indent: indent, language: language)
}

/// 開いているコードフェンスを閉じる行か判定する（同じ文字が開始時以上の長さで続き、残りは空白のみ）
private nonisolated func isCodeFenceClose(_ line: String, matching fence: CodeFence) -> Bool {
    let rest = line.drop(while: { $0 == " " || $0 == "\t" })
    let fenceRun = rest.prefix(while: { $0 == fence.character })
    guard fenceRun.count >= fence.length else { return false }
    return rest.dropFirst(fenceRun.count).allSatisfy(\.isWhitespace)
}

/// コードフェンスの開始インデントに合わせて、行頭から最大 `columns` カラム分の空白を取り除く
private nonisolated func stripLeadingIndent(_ line: String, upTo columns: Int) -> String {
    guard columns > 0 else { return line }
    var remaining = columns
    var index = line.startIndex
    while index < line.endIndex, remaining > 0 {
        switch line[index] {
        case " ":
            remaining -= 1
            index = line.index(after: index)
        case "\t":
            index = line.index(after: index)
            if remaining >= 4 {
                remaining -= 4
            } else {
                return String(repeating: " ", count: 4 - remaining) + line[index...]
            }
        default:
            return String(line[index...])
        }
    }
    return String(line[index...])
}

private nonisolated func parseMarkdownTableHeader(
    headerLine: String,
    separatorLine: String
) -> (headers: [String], alignments: [MarkdownTableAlignment])? {
    let trimmedHeader = headerLine.trimmingCharacters(in: .whitespaces)
    guard !trimmedHeader.isEmpty,
          headerLine.contains("|") || separatorLine.contains("|"),
          parseMarkdownHeading(headerLine) == nil,
          parseBlockquoteLine(headerLine) == nil,
          !isThematicBreak(headerLine) else {
        return nil
    }
    guard let alignments = parseMarkdownTableAlignments(separatorLine), !alignments.isEmpty else {
        return nil
    }
    let headers = splitMarkdownTableCells(headerLine)
    guard headers.count == alignments.count else {
        return nil
    }
    return (headers, alignments)
}

private nonisolated func parseMarkdownTableAlignments(_ line: String) -> [MarkdownTableAlignment]? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty, trimmed.contains("-") else { return nil }
    let cells = splitMarkdownTableCells(trimmed)
    guard !cells.isEmpty else { return nil }

    var alignments: [MarkdownTableAlignment] = []
    alignments.reserveCapacity(cells.count)

    for cell in cells {
        var slice = Substring(cell)
        let leadingColon = slice.first == ":"
        if leadingColon {
            slice = slice.dropFirst()
        }
        let trailingColon = slice.last == ":"
        if trailingColon {
            slice = slice.dropLast()
        }
        guard !slice.isEmpty, slice.allSatisfy({ $0 == "-" }) else {
            return nil
        }
        if leadingColon && trailingColon {
            alignments.append(.center)
        } else if trailingColon {
            alignments.append(.trailing)
        } else {
            alignments.append(.leading)
        }
    }

    return alignments
}

private nonisolated func splitMarkdownTableCells(_ line: String) -> [String] {
    var content = Substring(line.trimmingCharacters(in: .whitespaces))
    if content.first == "|" {
        content = content.dropFirst()
    }
    if content.last == "|" {
        // Only strip trailing pipe when not escaped by an odd number of backslashes.
        var backslashCount = 0
        var cursor = content.index(before: content.endIndex)
        while cursor > content.startIndex {
            let prev = content.index(before: cursor)
            if content[prev] == "\\" {
                backslashCount += 1
                cursor = prev
            } else {
                break
            }
        }
        if backslashCount.isMultiple(of: 2) {
            content = content.dropLast()
        }
    }

    var cells: [String] = []
    var current = ""
    var codeFenceTicks = 0
    var idx = content.startIndex

    while idx < content.endIndex {
        let ch = content[idx]
        if ch == "`" {
            var tickEnd = idx
            var tickCount = 0
            while tickEnd < content.endIndex && content[tickEnd] == "`" {
                tickCount += 1
                tickEnd = content.index(after: tickEnd)
            }
            if codeFenceTicks == 0 {
                codeFenceTicks = tickCount
            } else if codeFenceTicks == tickCount {
                codeFenceTicks = 0
            }
            current.append(contentsOf: content[idx..<tickEnd])
            idx = tickEnd
            continue
        }

        if codeFenceTicks == 0 && ch == "\\" {
            let nextIdx = content.index(after: idx)
            if nextIdx < content.endIndex {
                let nextCh = content[nextIdx]
                if nextCh == "|" {
                    current.append("|")
                    idx = content.index(after: nextIdx)
                    continue
                }
                if nextCh == "\\" || nextCh == "<" {
                    current.append(ch)
                    current.append(nextCh)
                    idx = content.index(after: nextIdx)
                    continue
                }
            }
        }

        if codeFenceTicks == 0, ch == "<",
           let match = content[idx...].prefixMatch(of: #/(?i)<br[ \t]*(?:/[ \t]*)?>[ \t]*/#) {
            while current.last == " " || current.last == "\t" {
                current.removeLast()
            }
            current.append("\n")
            idx = match.range.upperBound
            continue
        }

        if codeFenceTicks == 0 && ch == "|" {
            cells.append(current.trimmingCharacters(in: .whitespaces))
            current.removeAll(keepingCapacity: true)
            idx = content.index(after: idx)
            continue
        }

        current.append(ch)
        idx = content.index(after: idx)
    }

    cells.append(current.trimmingCharacters(in: .whitespaces))
    return cells
}

private nonisolated func parseMarkdownHeading(_ line: String) -> (level: Int, text: String)? {
    let hashes = line.prefix(while: { $0 == "#" })
    let level = hashes.count
    guard (1...6).contains(level) else { return nil }
    let rest = line.dropFirst(level)
    guard rest.first == " " else { return nil }
    let text = rest.dropFirst().trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return nil }
    return (level, text)
}

/// `- 項目`・`* 項目`・`+ 項目`・`1. 項目`・`1) 項目` の形のリスト項目なら、マーカーのインデント・マーカー・本文を返す
private nonisolated func parseMarkdownListItem(_ line: String) -> (indent: Int, marker: MarkdownListMarker, text: String)? {
    let leading = line.prefix(while: { $0 == " " || $0 == "\t" })
    let rest = line.dropFirst(leading.count)
    // ストリーミング中は毎チャンク全行を走査するので、正規表現の前に安く弾く
    guard let first = rest.first, "-*+".contains(first) || first.isASCII && first.isNumber else { return nil }
    let indent = leading.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    guard let match = rest.wholeMatch(of: #/([-*+]|\d{1,9}[.)])(?:[ \t]+(.*))?/#) else {
        return nil
    }
    let marker: MarkdownListMarker = first.isNumber ? .ordered(String(match.1)) : .bullet
    return (indent, marker, String(match.2 ?? "").trimmingCharacters(in: .whitespaces))
}

/// 1 行まるごとが `![alt](url)` の画像記法で、ローカルファイルの画像なら alt と URL を返す。
/// スキームのない絶対パス（`/path/to.png`）もファイル URL として扱う。
/// リモートの画像は URL 経由でデータが漏れうるため（ACP の "Rendering Agent Content"）、自動では読み込まず扱わない。
nonisolated func parseMarkdownImageLine(_ line: String) -> (alt: String, url: URL)? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    // ストリーミング中は毎チャンク全行を走査するので、正規表現の前に安く弾く
    guard trimmed.hasPrefix("![") else { return nil }
    guard let closeBracket = trimmed.firstIndex(of: "]") else { return nil }
    let openParenIndex = trimmed.index(after: closeBracket)
    guard openParenIndex < trimmed.endIndex,
          trimmed[openParenIndex] == "(",
          trimmed.last == ")" else {
        return nil
    }
    let targetStart = trimmed.index(after: openParenIndex)
    let targetEnd = trimmed.index(before: trimmed.endIndex)
    guard targetStart < targetEnd else { return nil }
    let target = trimmed[targetStart..<targetEnd]
    guard target.hasPrefix("/") || target.hasPrefix("file://"),
          hasBalancedParenthesesWithoutEarlyClose(target),
          let url = resolveLocalFileURL(from: String(target), cwd: nil) else {
        return nil
    }
    let alt = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<closeBracket])
    return (alt, url)
}

/// `![alt](target)` の `target` が途中で `)` により閉じられないか確認する。
/// `app/(dashboard)/a.png` や `notes (1).png` のような均衡した括弧を許容する。
private nonisolated func hasBalancedParenthesesWithoutEarlyClose(_ target: Substring) -> Bool {
    var depth = 0
    for character in target {
        if character == "(" {
            depth += 1
        } else if character == ")" {
            depth -= 1
            if depth < 0 { return false }
        }
    }
    return depth == 0
}

/// CommonMark の区切り文字の規則では、`）**に` のように約物と文字に挟まれた `**` は強調にならず文字のまま残る。
/// 日本語の文章では頻出するので、パース後も文字として残った `**…**` を太字にする
nonisolated func applyingUnparsedStrongEmphasis(_ text: AttributedString) -> AttributedString {
    // ストリーミング中は毎チャンク呼ばれるので、`*` がなければすぐ返す
    guard text.characters.contains("*") else { return text }

    // コード内の文字は `**` として拾わないよう、別の文字に置き換えて走査する
    var characters: [Character] = []
    for run in text.runs {
        let runCharacters = text.characters[run.range]
        if run.inlinePresentationIntent?.contains(.code) == true {
            characters.append(contentsOf: repeatElement(" ", count: runCharacters.count))
        } else {
            characters.append(contentsOf: runCharacters)
        }
    }
    let pairs = strongDelimiterPairs(in: characters)
    guard !pairs.isEmpty else { return text }

    let indices = Array(text.characters.indices) + [text.endIndex]
    // ランの境界が書記素の途中にあると文字数がずれるので、その場合は何もしない
    guard indices.count == characters.count + 1 else { return text }
    var result = AttributedString()
    var cursor = 0
    for pair in pairs {
        result.append(text[indices[cursor]..<indices[pair.open]])
        // 内側の既存の装飾（斜体・コードなど）は保ったまま太字を足す
        result.append(
            AttributedString(text[indices[pair.open + 2]..<indices[pair.close]])
                .transformingAttributes(\.inlinePresentationIntent) { intent in
                    intent.value = (intent.value ?? []).union(.stronglyEmphasized)
                }
        )
        cursor = pair.close + 2
    }
    result.append(text[indices[cursor]..<text.endIndex])
    return result
}

/// 文字として残った `**` を開きと閉じの組にし、それぞれの先頭の位置を返す。
/// 空白に接する向きの `**` と、空行をまたぐ組は対象にしない
private nonisolated func strongDelimiterPairs(in characters: [Character]) -> [(open: Int, close: Int)] {
    var pairs: [(open: Int, close: Int)] = []
    var opener: Int?
    var offset = 0
    while offset < characters.count {
        if characters[offset] == "\n", offset > 0, characters[offset - 1] == "\n" {
            opener = nil
        }
        guard offset + 1 < characters.count,
              characters[offset] == "*", characters[offset + 1] == "*" else {
            offset += 1
            continue
        }
        let before = offset > 0 ? characters[offset - 1] : nil
        let after = offset + 2 < characters.count ? characters[offset + 2] : nil
        if let open = opener, offset > open + 2, let before, !before.isWhitespace {
            pairs.append((open, offset))
            opener = nil
        } else if let after, !after.isWhitespace {
            opener = offset
        }
        offset += 2
    }
    return pairs
}

/// Markdown でリンク化されなかった `http(s)://` URL（`localhost` などの裸 URL や URL 単体のインラインコード）に
/// リンク属性を付与し、日本語の約物等を巻き込んだ自動リンクも正しい範囲に整える。
nonisolated func applyingDetectedLinks(_ text: AttributedString) -> AttributedString {
    var updates: [(Range<AttributedString.Index>, URL?)] = []

    for run in text.runs {
        let runCharacters = text.characters[run.range]
        guard runCharacters.contains(":") else { continue }
        let substring = String(runCharacters)
        guard substring.contains("://") else { continue }
        guard runCharacters.count == substring.count else { continue }

        let isCode = run.inlinePresentationIntent?.contains(.code) == true
        if isCode {
            guard run.link == nil else { continue }
            let trimmed = substring.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let match = detectedHTTPURLMatches(in: trimmed).first,
                  match.range == trimmed.startIndex..<trimmed.endIndex else {
                continue
            }
            updates.append((run.range, match.url))
            continue
        }

        if let existingLink = run.link, URL(string: substring) != existingLink {
            // 明示的な [label](url) は尊重する
            continue
        }
        let matches = detectedHTTPURLMatches(in: substring)
        guard !matches.isEmpty else { continue }
        if run.link != nil {
            if matches.count == 1, matches[0].range == substring.startIndex..<substring.endIndex {
                continue
            }
            updates.append((run.range, nil))
        }
        appendDetectedLinkUpdates(matches, in: substring, runStart: run.range.lowerBound, text: text, to: &updates)
    }

    guard !updates.isEmpty else { return text }
    var result = text
    for (range, url) in updates {
        result[range].link = url
    }
    return result
}

private nonisolated func appendDetectedLinkUpdates(
    _ matches: [(range: Range<String.Index>, url: URL)],
    in substring: String,
    runStart: AttributedString.Index,
    text: AttributedString,
    to updates: inout [(Range<AttributedString.Index>, URL?)]
) {
    var prevStrIndex = substring.startIndex
    var prevAttrIndex = runStart
    for match in matches {
        let lowerDelta = substring.distance(from: prevStrIndex, to: match.range.lowerBound)
        let attrLower = text.characters.index(prevAttrIndex, offsetBy: lowerDelta)
        let length = substring.distance(from: match.range.lowerBound, to: match.range.upperBound)
        let attrUpper = text.characters.index(attrLower, offsetBy: length)
        updates.append((attrLower..<attrUpper, match.url))
        prevStrIndex = match.range.upperBound
        prevAttrIndex = attrUpper
    }
}

private nonisolated func detectedHTTPURLMatches(in text: String) -> [(range: Range<String.Index>, url: URL)] {
    var matches: [(range: Range<String.Index>, url: URL)] = []
    var searchStart = text.startIndex

    while searchStart < text.endIndex,
          let schemeRange = text.range(of: "://", range: searchStart..<text.endIndex) {
        guard let start = httpSchemeStart(before: schemeRange.lowerBound, in: text) else {
            searchStart = schemeRange.upperBound
            continue
        }

        if start > text.startIndex {
            let prev = text[text.index(before: start)]
            if prev.isASCII && (prev.isLetter || prev.isNumber) {
                searchStart = schemeRange.upperBound
                continue
            }
        }

        var end = schemeRange.upperBound
        while end < text.endIndex, isAllowedHTTPURLCharacter(text[end]) {
            end = text.index(after: end)
        }

        while end > schemeRange.upperBound {
            let lastIndex = text.index(before: end)
            if shouldTrimTrailingURLCharacter(text[lastIndex], in: text[start..<end]) {
                end = lastIndex
            } else {
                break
            }
        }

        let candidate = String(text[start..<end])
        if let url = URL(string: candidate),
           let host = url.host(),
           host.contains(where: { $0.isLetter || $0.isNumber }) {
            matches.append((start..<end, url))
            searchStart = end
        } else {
            searchStart = schemeRange.upperBound
        }
    }

    return matches
}

private nonisolated func httpSchemeStart(before colonIndex: String.Index, in text: String) -> String.Index? {
    for scheme in ["https", "http"] {
        guard let start = text.index(colonIndex, offsetBy: -scheme.count, limitedBy: text.startIndex) else {
            continue
        }
        let slice = text[start..<colonIndex].utf8
        if slice.count == scheme.utf8.count,
           zip(slice, scheme.utf8).allSatisfy({ ($0 | 0x20) == $1 }) {
            return start
        }
    }
    return nil
}

private nonisolated func isAllowedHTTPURLCharacter(_ character: Character) -> Bool {
    guard let ascii = character.asciiValue, ascii >= 0x21, ascii <= 0x7E else {
        return false
    }
    switch character {
    case "<", ">", "\"", "`", "{", "}", "|", "\\", "^":
        return false
    default:
        return true
    }
}

private nonisolated func shouldTrimTrailingURLCharacter(_ last: Character, in candidate: Substring) -> Bool {
    switch last {
    case ".", ",", ";", ":", "!", "?", "'":
        return true
    case ")", "]":
        let open: Character = last == ")" ? "(" : "["
        return candidate.count(where: { $0 == last }) > candidate.count(where: { $0 == open })
    default:
        return false
    }
}

extension NSAttributedString.Key {
    nonisolated static let inlineCode = NSAttributedString.Key("HypergravityInlineCode")
    nonisolated static let thematicBreak = NSAttributedString.Key("HypergravityThematicBreak")
}

/// CommonMark のブロッククォート行（0〜3 個の先頭スペース + `>` + 任意の 1 スペース）を解釈し、
/// マーカーを取り除いた内側テキストを返す。
private nonisolated func parseBlockquoteLine(_ line: String) -> Substring? {
    var cursor = line.startIndex
    var leadingSpaces = 0
    while cursor < line.endIndex, line[cursor] == " ", leadingSpaces < 3 {
        cursor = line.index(after: cursor)
        leadingSpaces += 1
    }
    guard cursor < line.endIndex, line[cursor] == ">" else { return nil }
    cursor = line.index(after: cursor)
    if cursor < line.endIndex, line[cursor] == " " {
        cursor = line.index(after: cursor)
    }
    return line[cursor...]
}

/// 連続するテキスト系ブロックを1つの選択可能領域にまとめたセグメント。
nonisolated enum MarkdownSegment: Equatable, Sendable {
    case text([MarkdownBlock])
    case blockquote([MarkdownSegment])
    case code(language: String, content: String)
    case table(MarkdownTable)
    case image(alt: String, url: URL)
}

/// 連続する見出し・本文・リスト・水平線を `.text` セグメントにまとめる。
/// 引用ブロック・コードブロック・テーブル・画像は独立したセグメントとして保持する。
nonisolated func groupMarkdownSegments(_ blocks: [MarkdownBlock]) -> [MarkdownSegment] {
    var segments: [MarkdownSegment] = []
    var pendingTextBlocks: [MarkdownBlock] = []

    func flushText() {
        if !pendingTextBlocks.isEmpty {
            segments.append(.text(pendingTextBlocks))
            pendingTextBlocks.removeAll()
        }
    }

    for block in blocks {
        switch block {
        case .heading, .prose, .list, .thematicBreak:
            pendingTextBlocks.append(block)
        case .blockquote(let innerBlocks):
            flushText()
            let innerSegments = groupMarkdownSegments(innerBlocks)
            if !innerSegments.isEmpty {
                segments.append(.blockquote(innerSegments))
            }
        case .code(let language, let content):
            flushText()
            segments.append(.code(language: language, content: content))
        case .table(let table):
            flushText()
            segments.append(.table(table))
        case .image(let alt, let url):
            flushText()
            segments.append(.image(alt: alt, url: url))
        }
    }
    flushText()
    return segments
}

/// 連続するテキスト系 `MarkdownBlock` 群を、ブロックを跨いで選択・コピー可能な単一の `NSAttributedString` に変換する。
nonisolated func makeMarkdownNSAttributedString(
    from blocks: [MarkdownBlock],
    listIndentWidth: CGFloat = 18,
    foregroundColor: NSColor = .labelColor,
    horizontalPadding: CGFloat = 4,
    outerSpacing: CGFloat = 1.5
) -> NSAttributedString {
    let blockSpacing: CGFloat = 8
    let textBlocks = blocks.filter {
        switch $0 {
        case .heading, .prose, .list, .thematicBreak: true
        case .blockquote, .code, .table, .image: false
        }
    }

    let result = NSMutableAttributedString()
    for (position, block) in textBlocks.enumerated() {
        let hasNext = position + 1 < textBlocks.count

        switch block {
        case .heading(let level, let headingText):
            let part = makeInlineCodeNSMutableAttributedString(
                from: inlineMarkdown(headingText),
                textStyle: markdownHeadingTextStyle(for: level),
                fontWeight: markdownHeadingFontWeight(for: level),
                foregroundColor: foregroundColor,
                horizontalPadding: horizontalPadding,
                outerSpacing: outerSpacing
            )
            let topPadding: CGFloat = level <= 2 ? 4 : 2
            let fullRange = NSRange(location: 0, length: part.length)
            applyParagraphStyle(to: part, in: fullRange) { style in
                style.paragraphSpacingBefore = topPadding
                style.paragraphSpacing = hasNext ? blockSpacing : 0
            }
            if hasNext {
                appendNewlinePreservingTrailingStyle(to: part)
            }
            result.append(part)

        case .prose(let prose):
            let part = makeInlineCodeNSMutableAttributedString(
                from: inlineMarkdown(prose),
                textStyle: .title3,
                fontWeight: .regular,
                lineSpacing: 3,
                foregroundColor: foregroundColor,
                horizontalPadding: horizontalPadding,
                outerSpacing: outerSpacing
            )
            if hasNext, part.length > 0 {
                let tailRange = lastParagraphRange(in: part.string as NSString)
                applyParagraphStyle(to: part, in: tailRange) { style in
                    style.paragraphSpacing = blockSpacing
                }
                appendNewlinePreservingTrailingStyle(to: part)
            }
            result.append(part)

        case .list(let items):
            result.append(makeMarkdownListAttributedString(
                items: items,
                hasNextBlock: hasNext,
                listIndentWidth: listIndentWidth,
                blockSpacing: blockSpacing,
                foregroundColor: foregroundColor,
                horizontalPadding: horizontalPadding,
                outerSpacing: outerSpacing
            ))

        case .thematicBreak:
            let breakStyle = NSMutableParagraphStyle()
            breakStyle.minimumLineHeight = 1
            breakStyle.maximumLineHeight = 1
            breakStyle.paragraphSpacingBefore = 4
            breakStyle.paragraphSpacing = hasNext ? 4 + blockSpacing : 4
            result.append(NSAttributedString(string: "\n", attributes: [
                .font: NSFont.preferredFont(forTextStyle: .caption2),
                .paragraphStyle: breakStyle,
                .thematicBreak: true,
            ]))

        case .blockquote, .code, .table, .image:
            break
        }
    }

    return result
}

private nonisolated func makeMarkdownListAttributedString(
    items: [MarkdownListItem],
    hasNextBlock: Bool,
    listIndentWidth: CGFloat,
    blockSpacing: CGFloat,
    foregroundColor: NSColor,
    horizontalPadding: CGFloat,
    outerSpacing: CGFloat
) -> NSAttributedString {
    let listItemSpacing: CGFloat = 4
    let listMarkerSpacing: CGFloat = 6
    let markerFont = monospacedDigitNSFont(for: .title3)
    let spaceWidth = (" " as NSString).size(withAttributes: [.font: markerFont]).width
    let spaceKern = listMarkerSpacing - spaceWidth

    // 同じ深さで最も幅の広いマーカーに揃え、番号の桁数が違っても本文の開始位置をそろえる
    var markerWidthCache: [String: CGFloat] = [:]
    var widestMarkerWidths: [Int: CGFloat] = [:]
    let measuredItems: [(item: MarkdownListItem, marker: String, width: CGFloat)] = items.map { item in
        let marker = markdownListMarkerText(for: item)
        let width = markerWidthCache[marker] ?? {
            let measured = ceil((marker as NSString).size(withAttributes: [.font: markerFont]).width)
            markerWidthCache[marker] = measured
            return measured
        }()
        widestMarkerWidths[item.depth] = max(widestMarkerWidths[item.depth] ?? 0, width)
        return (item, marker, width)
    }

    let result = NSMutableAttributedString()
    for (itemIndex, measured) in measuredItems.enumerated() {
        let isLastItem = itemIndex + 1 == measuredItems.count
        let hasFollowingParagraph = !isLastItem || hasNextBlock
        let trailingSpacing: CGFloat = if !isLastItem {
            listItemSpacing
        } else if hasNextBlock {
            blockSpacing
        } else {
            0
        }

        let item = measured.item
        let widestWidth = widestMarkerWidths[item.depth] ?? measured.width
        let baseIndent = CGFloat(item.depth) * listIndentWidth
        let firstLineIndent = baseIndent + max(0, widestWidth - measured.width)
        let contentIndent = baseIndent + widestWidth + listMarkerSpacing

        let itemAttributed = NSMutableAttributedString()
        itemAttributed.append(NSAttributedString(string: measured.marker, attributes: [
            .font: markerFont,
            .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        itemAttributed.append(NSAttributedString(string: " ", attributes: [
            .font: markerFont,
            .foregroundColor: NSColor.secondaryLabelColor,
            .kern: spaceKern,
        ]))
        itemAttributed.append(makeInlineCodeNSMutableAttributedString(
            from: inlineMarkdown(item.text),
            textStyle: .title3,
            fontWeight: .regular,
            lineSpacing: 3,
            foregroundColor: foregroundColor,
            horizontalPadding: horizontalPadding,
            outerSpacing: outerSpacing
        ))

        let nsString = itemAttributed.string as NSString
        let firstParagraph = nsString.paragraphRange(for: NSRange(location: 0, length: 0))
        let hasContinuation = NSMaxRange(firstParagraph) < nsString.length

        applyParagraphStyle(to: itemAttributed, in: firstParagraph) { style in
            style.lineSpacing = 3
            style.firstLineHeadIndent = firstLineIndent
            style.headIndent = contentIndent
            style.paragraphSpacing = hasContinuation ? 0 : trailingSpacing
        }

        if hasContinuation {
            let restStart = NSMaxRange(firstParagraph)
            let restRange = NSRange(location: restStart, length: nsString.length - restStart)
            applyParagraphStyle(to: itemAttributed, in: restRange) { style in
                style.lineSpacing = 3
                style.firstLineHeadIndent = contentIndent
                style.headIndent = contentIndent
                style.paragraphSpacing = 0
            }
            let tailRange = lastParagraphRange(in: nsString)
            applyParagraphStyle(to: itemAttributed, in: tailRange) { style in
                style.paragraphSpacing = trailingSpacing
            }
        }

        if hasFollowingParagraph {
            appendNewlinePreservingTrailingStyle(to: itemAttributed)
        }
        result.append(itemAttributed)
    }

    return result
}

private nonisolated func markdownHeadingTextStyle(for level: Int) -> NSFont.TextStyle {
    switch level {
    case 1: return .largeTitle
    case 2: return .title1
    case 3: return .title2
    default: return .title3
    }
}

private nonisolated func markdownHeadingFontWeight(for level: Int) -> NSFont.Weight {
    switch level {
    case 3: return .semibold
    default: return .bold
    }
}

private nonisolated func markdownListMarkerText(for item: MarkdownListItem) -> String {
    switch item.marker {
    case .ordered(let number): number
    case .bullet:
        switch item.depth % 3 {
        case 0: "•"
        case 1: "◦"
        default: "▪"
        }
    }
}

private nonisolated func monospacedDigitNSFont(for textStyle: NSFont.TextStyle) -> NSFont {
    let base = NSFont.preferredFont(forTextStyle: textStyle)
    let descriptor = base.fontDescriptor.addingAttributes([
        .featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
        ]]
    ])
    return NSFont(descriptor: descriptor, size: 0) ?? base
}

private nonisolated func lastParagraphRange(in string: NSString) -> NSRange {
    guard string.length > 0 else { return NSRange(location: 0, length: 0) }
    return string.paragraphRange(for: NSRange(location: string.length - 1, length: 0))
}

private nonisolated func applyParagraphStyle(
    to attributed: NSMutableAttributedString,
    in range: NSRange,
    transform: (NSMutableParagraphStyle) -> Void
) {
    guard range.length > 0 else { return }
    attributed.enumerateAttribute(.paragraphStyle, in: range, options: []) { value, subrange, _ in
        let mutable = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        transform(mutable)
        attributed.addAttribute(.paragraphStyle, value: mutable, range: subrange)
    }
}

private nonisolated func appendNewlinePreservingTrailingStyle(to attributed: NSMutableAttributedString) {
    var attrs: [NSAttributedString.Key: Any] = [:]
    if attributed.length > 0 {
        let trailing = attributed.attributes(at: attributed.length - 1, effectiveRange: nil)
        if let font = trailing[.font] {
            attrs[.font] = font
        }
        if let style = trailing[.paragraphStyle] {
            attrs[.paragraphStyle] = style
        }
    }
    attributed.append(NSAttributedString(string: "\n", attributes: attrs))
}

/// インラインコードの背景描画用に、パディングと末尾カーニングを考慮した矩形を返す。
nonisolated func inlineCodeBackgroundRect(
    for rawRect: CGRect,
    horizontalPadding: CGFloat = 4,
    verticalPadding: CGFloat = 1,
    trailingKern: CGFloat = 0,
    outerSpacing: CGFloat = 1.5
) -> CGRect {
    let minX = rawRect.minX - horizontalPadding
    // trailingKern がある場合、rawRect.maxX はすでに文字の右端 + trailingKern になっている
    let maxX = trailingKern > 0
        ? rawRect.maxX - outerSpacing
        : rawRect.maxX + horizontalPadding
    return CGRect(
        x: minX,
        y: rawRect.minY - verticalPadding,
        width: max(0, maxX - minX),
        height: rawRect.height + verticalPadding * 2
    )
}

/// `AttributedString` を GitHub 風インラインコード描画用の `NSAttributedString` に変換する。
nonisolated func makeInlineCodeNSAttributedString(
    from attributed: AttributedString,
    textStyle: NSFont.TextStyle = .title3,
    fontWeight: NSFont.Weight = .regular,
    lineSpacing: CGFloat = 0,
    foregroundColor: NSColor = .labelColor,
    alignment: NSTextAlignment = .natural,
    horizontalPadding: CGFloat = 4,
    outerSpacing: CGFloat = 1.5,
    paragraphStyle customParagraphStyle: NSParagraphStyle? = nil
) -> NSAttributedString {
    makeInlineCodeNSMutableAttributedString(
        from: attributed,
        textStyle: textStyle,
        fontWeight: fontWeight,
        lineSpacing: lineSpacing,
        foregroundColor: foregroundColor,
        alignment: alignment,
        horizontalPadding: horizontalPadding,
        outerSpacing: outerSpacing,
        paragraphStyle: customParagraphStyle
    )
}

private nonisolated func makeInlineCodeNSMutableAttributedString(
    from attributed: AttributedString,
    textStyle: NSFont.TextStyle = .title3,
    fontWeight: NSFont.Weight = .regular,
    lineSpacing: CGFloat = 0,
    foregroundColor: NSColor = .labelColor,
    alignment: NSTextAlignment = .natural,
    horizontalPadding: CGFloat = 4,
    outerSpacing: CGFloat = 1.5,
    paragraphStyle customParagraphStyle: NSParagraphStyle? = nil
) -> NSMutableAttributedString {
    let paragraphStyle: NSParagraphStyle
    if let customParagraphStyle {
        paragraphStyle = customParagraphStyle
    } else {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.alignment = alignment
        paragraphStyle = style
    }

    let result = NSMutableAttributedString()
    var codeRanges: [NSRange] = []

    for run in attributed.runs {
        let substring = String(attributed[run.range].characters)
        guard !substring.isEmpty else { continue }

        let intent = run.inlinePresentationIntent ?? []
        let isCode = intent.contains(.code)
        let isBold = intent.contains(.stronglyEmphasized)
        let isItalic = intent.contains(.emphasized)
        let isStrikethrough = intent.contains(.strikethrough)

        let font = inlineMarkdownNSFont(
            textStyle: textStyle,
            weight: fontWeight,
            isCode: isCode,
            isBold: isBold,
            isItalic: isItalic
        )

        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraphStyle,
            .foregroundColor: run.link != nil ? NSColor.linkColor : foregroundColor,
        ]
        if isCode {
            attrs[.inlineCode] = true
        }
        if isStrikethrough {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        if let link = run.link {
            attrs[.link] = link
        }

        let start = result.length
        result.append(NSAttributedString(string: substring, attributes: attrs))
        if isCode {
            let newRange = NSRange(location: start, length: result.length - start)
            if let last = codeRanges.last, NSMaxRange(last) == start {
                codeRanges[codeRanges.count - 1] = NSRange(
                    location: last.location,
                    length: last.length + newRange.length
                )
            } else {
                codeRanges.append(newRange)
            }
        }
    }

    // コード片の前後が周囲の文字と重ならないよう、コピー時に空白を増やさずカーニングで余白を作る
    let kernAmount = horizontalPadding + outerSpacing
    let fullString = result.string as NSString
    for range in codeRanges {
        if range.location > 0 {
            let prevRange = fullString.rangeOfComposedCharacterSequence(at: range.location - 1)
            let prevChar = fullString.substring(with: prevRange)
            if prevChar != "\n" {
                let existing = (result.attribute(.kern, at: prevRange.location, effectiveRange: nil) as? CGFloat) ?? 0
                result.addAttribute(.kern, value: existing + kernAmount, range: prevRange)
            }
        }
        let end = NSMaxRange(range)
        if end < fullString.length {
            let nextRange = fullString.rangeOfComposedCharacterSequence(at: end)
            let nextChar = fullString.substring(with: nextRange)
            if nextChar != "\n" {
                let lastRange = fullString.rangeOfComposedCharacterSequence(at: end - 1)
                let existing = (result.attribute(.kern, at: lastRange.location, effectiveRange: nil) as? CGFloat) ?? 0
                result.addAttribute(.kern, value: existing + kernAmount, range: lastRange)
            }
        }
    }

    return result
}

/// 箇条書き／番号付きリスト全体を 1 つの `NSAttributedString` に組み立てる。
/// ネストされたインデントとマーカー揃えを `NSParagraphStyle` で表現し、インラインコードの装飾も保つ。
nonisolated func makeMarkdownListNSAttributedString(
    items: [MarkdownListItem],
    indentWidth: CGFloat = 18.0,
    textStyle: NSFont.TextStyle = .title3,
    lineSpacing: CGFloat = 3,
    itemSpacing: CGFloat = 4,
    markerSpacing: CGFloat = 6,
    horizontalPadding: CGFloat = 4,
    outerSpacing: CGFloat = 1.5
) -> NSAttributedString {
    guard !items.isEmpty else { return NSAttributedString() }

    let markerFont = inlineMarkdownNSFont(
        textStyle: textStyle,
        weight: .regular,
        isCode: false,
        isBold: false,
        isItalic: false,
        monospacedDigits: true
    )

    // 同じ深さで最も幅の広いマーカーに合わせて本文開始位置を揃える
    var widthByMarker: [String: CGFloat] = [:]
    var maxMarkerWidthByDepth: [Int: CGFloat] = [:]
    for item in items {
        let marker = markdownListMarkerText(for: item)
        let width: CGFloat
        if let cached = widthByMarker[marker] {
            width = cached
        } else {
            let measured = ceil((marker as NSString).size(withAttributes: [.font: markerFont]).width)
            widthByMarker[marker] = measured
            width = measured
        }
        maxMarkerWidthByDepth[item.depth] = max(maxMarkerWidthByDepth[item.depth] ?? 0, width)
    }

    let result = NSMutableAttributedString()
    for (index, item) in items.enumerated() {
        if index > 0 {
            result.append(NSAttributedString(string: "\n"))
        }
        let leading = CGFloat(item.depth) * indentWidth
        let markerColumnWidth = maxMarkerWidthByDepth[item.depth] ?? 0
        let bodyIndent = leading + markerColumnWidth + markerSpacing

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        paragraphStyle.paragraphSpacing = index < items.count - 1 ? itemSpacing : 0
        paragraphStyle.firstLineHeadIndent = leading
        paragraphStyle.headIndent = bodyIndent
        paragraphStyle.tabStops = [NSTextTab(textAlignment: .left, location: bodyIndent)]

        let markerString = markdownListMarkerText(for: item) + "\t"
        result.append(NSAttributedString(
            string: markerString,
            attributes: [
                .font: markerFont,
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraphStyle,
            ]
        ))

        // 項目内の改行は Line Separator (U+2028) にし、同じぶら下げインデントと段落間余白を維持する
        let normalizedBodyText = item.text.replacingOccurrences(of: "\n", with: "\u{2028}")
        let bodyAttributed = inlineMarkdown(normalizedBodyText)
        let bodyNS = makeInlineCodeNSAttributedString(
            from: bodyAttributed,
            textStyle: textStyle,
            fontWeight: .regular,
            lineSpacing: lineSpacing,
            foregroundColor: .labelColor,
            alignment: .natural,
            horizontalPadding: horizontalPadding,
            outerSpacing: outerSpacing,
            paragraphStyle: paragraphStyle
        )
        if bodyNS.length > 0 {
            result.append(bodyNS)
        }
    }

    return result
}

private nonisolated struct InlineMarkdownFontKey: Hashable, Sendable {
    let textStyleRaw: String
    let weightRaw: CGFloat
    let isCode: Bool
    let isBold: Bool
    let isItalic: Bool
    let monospacedDigits: Bool
}

private nonisolated let inlineMarkdownFontCache = OSAllocatedUnfairLock<[InlineMarkdownFontKey: NSFont]>(uncheckedState: [:])

private nonisolated func inlineMarkdownNSFont(
    textStyle: NSFont.TextStyle,
    weight: NSFont.Weight,
    isCode: Bool,
    isBold: Bool,
    isItalic: Bool,
    monospacedDigits: Bool = false
) -> NSFont {
    let key = InlineMarkdownFontKey(
        textStyleRaw: textStyle.rawValue,
        weightRaw: weight.rawValue,
        isCode: isCode,
        isBold: isBold,
        isItalic: isItalic,
        monospacedDigits: monospacedDigits
    )
    if let cached = inlineMarkdownFontCache.withLockUnchecked({ $0[key] }) {
        return cached
    }
    let effectiveStyle: NSFont.TextStyle = (isCode && textStyle == .title3) ? .body : textStyle
    let baseFont = NSFont.preferredFont(forTextStyle: effectiveStyle)
    var descriptor = baseFont.fontDescriptor
    if isCode, let monospaced = descriptor.withDesign(.monospaced) {
        descriptor = monospaced
    }
    var traits = descriptor.symbolicTraits
    if isBold {
        traits.insert(.bold)
    }
    if isItalic {
        traits.insert(.italic)
    }
    descriptor = descriptor.withSymbolicTraits(traits)
    if !isBold && weight != .regular {
        descriptor = descriptor.addingAttributes([
            .traits: [NSFontDescriptor.TraitKey.weight: weight]
        ])
    }
    if monospacedDigits {
        descriptor = descriptor.addingAttributes([
            .featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
            ]]
        ])
    }
    let font = NSFont(descriptor: descriptor, size: 0) ?? NSFont.preferredFont(forTextStyle: effectiveStyle)
    inlineMarkdownFontCache.withLockUnchecked { $0[key] = font }
    return font
}

struct OpenSessionAction: Equatable {
    private let ownerId: ObjectIdentifier
    private let handler: @MainActor (String) -> Void

    init(owner: AnyObject, handler: @escaping @MainActor (String) -> Void) {
        self.ownerId = ObjectIdentifier(owner)
        self.handler = handler
    }

    @MainActor
    func callAsFunction(_ sessionId: String) {
        handler(sessionId)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.ownerId == rhs.ownerId
    }
}

struct OpenMarkdownPreviewAction: Equatable {
    private let ownerId: ObjectIdentifier
    private let handler: @MainActor (URL) -> Void

    init(owner: AnyObject, handler: @escaping @MainActor (URL) -> Void) {
        self.ownerId = ObjectIdentifier(owner)
        self.handler = handler
    }

    @MainActor
    func callAsFunction(_ fileURL: URL) {
        handler(fileURL)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.ownerId == rhs.ownerId
    }
}

extension EnvironmentValues {
    @Entry var openSession: OpenSessionAction? = nil
    @Entry var openMarkdownPreview: OpenMarkdownPreviewAction? = nil
}

nonisolated enum TimelineLinkAction: Equatable, Sendable {
    case system
    case markdownPreview(URL)
    case browser(URL)
    case quickLook(URL)
    case session(String)
    case confirm(URL)
}

private nonisolated let markdownFileExtensions: Set<String> = [
    "md", "markdown", "mdown", "mkd",
]

private nonisolated let htmlFileExtensions: Set<String> = [
    "html", "htm",
]

/// ファイル URL が Markdown ドキュメントかどうかを拡張子から判定する。
nonisolated func isMarkdownFileURL(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    return markdownFileExtensions.contains(url.pathExtension.lowercased())
}

/// ファイル URL が HTML ドキュメントかどうかを拡張子から判定する。
nonisolated func isHTMLFileURL(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    return htmlFileExtensions.contains(url.pathExtension.lowercased())
}

/// 副作用: ローカルの HTML ファイルを既定の Web ブラウザで開く。
/// `.html` の既定アプリがエディタになっている環境でもブラウザで開くため、`https://` の既定アプリを優先する。
@MainActor
func openLocalHTMLInBrowser(_ fileURL: URL) {
    if let probeURL = URL(string: "https://"),
       let browserURL = NSWorkspace.shared.urlForApplication(toOpen: probeURL) {
        NSWorkspace.shared.open(
            [fileURL],
            withApplicationAt: browserURL,
            configuration: NSWorkspace.OpenConfiguration()
        )
        return
    }
    NSWorkspace.shared.open(fileURL)
}

/// タイムライン上のリンクをクリックしたときの処理を決める。
/// http(s) はシステムに任せ、conversation:// は対象セッションへ移動し、
/// 読み取り可能なローカル Markdown ファイルはアプリ内プレビュー、HTML ファイルは既定ブラウザ、
/// その他は Quick Look 表示する。
/// それ以外は ACP の "Rendering Agent Content" に従い開く前にユーザーの確認を求める。
nonisolated func timelineLinkAction(
    for url: URL,
    isReadableFile: (URL) -> Bool = isReadableLocalFile
) -> TimelineLinkAction {
    if ["http", "https"].contains(url.scheme?.lowercased()) {
        return .system
    }
    if let sessionId = conversationSessionId(for: url) {
        return .session(sessionId)
    }
    if let fileURL = normalizedLocalFileURL(for: url), isReadableFile(fileURL) {
        if isMarkdownFileURL(fileURL) {
            return .markdownPreview(fileURL)
        }
        if isHTMLFileURL(fileURL) {
            return .browser(fileURL)
        }
        return .quickLook(fileURL)
    }
    return .confirm(url)
}

private nonisolated func conversationSessionId(for url: URL) -> String? {
    guard url.scheme?.lowercased() == "conversation" else { return nil }
    let path = url.path(percentEncoded: false)
    let rawId: String
    if let host = url.host(percentEncoded: false), !host.isEmpty {
        guard path.isEmpty || path == "/" else { return nil }
        rawId = host
    } else {
        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmedPath.contains("/") else { return nil }
        rawId = trimmedPath
    }
    let trimmed = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

nonisolated func normalizedLocalFileURL(for url: URL) -> URL? {
    guard url.isFileURL else { return nil }
    let path = url.path(percentEncoded: false)
    guard !path.isEmpty else { return nil }
    return URL(filePath: path)
}

private nonisolated func isThematicBreak(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.count >= 3 else { return false }
    return trimmed.allSatisfy({ $0 == "-" })
        || trimmed.allSatisfy({ $0 == "*" })
        || trimmed.allSatisfy({ $0 == "_" })
}

#if DEBUG
private struct ToolCallImageThumbnailsPreview: View {
    private static func makePreviewPNG(top: NSColor, bottom: NSColor) -> Data {
        let size = NSSize(width: 320, height: 200)
        let image = NSImage(size: size)
        image.lockFocus()
        NSGradient(starting: top, ending: bottom)?.draw(in: NSRect(origin: .zero, size: size), angle: -45)
        NSColor.white.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: NSRect(x: 24, y: 36, width: 272, height: 128), xRadius: 12, yRadius: 12).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            return Data()
        }
        return png
    }

    private let fileReadCall: ToolCallState
    private let inlineReadCall: ToolCallState

    init() {
        let fileURL = FileManager.default.temporaryDirectory
            .appending(path: "hypergravity-preview-screenshot.png")
        try? Self.makePreviewPNG(top: .systemIndigo, bottom: .systemTeal).write(to: fileURL)

        let inlineImage = ACPImageContent(
            data: Self.makePreviewPNG(top: .systemOrange, bottom: .systemPink),
            mimeType: "image/png",
            filename: "mockup.png"
        )

        self.fileReadCall = ToolCallState(
            toolCallId: "preview-read-file",
            name: "read_file",
            title: "File \(fileURL.path)",
            kind: "read",
            status: .completed,
            locations: [],
            rawInput: .object(["Path": .string(fileURL.path)]),
            outputText: "Showing binary file of type image/png"
        )
        self.inlineReadCall = ToolCallState(
            toolCallId: "preview-read-inline",
            name: "read_file",
            title: "File mockup.png",
            kind: "read",
            status: .completed,
            images: [inlineImage],
            rawInput: nil,
            outputText: nil
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Grouped (Collapsed)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ToolCallGroupView(toolCalls: [fileReadCall, inlineReadCall])

            Divider()

            Text("Single Card (Collapsed)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ToolCallCardView(toolCall: fileReadCall, timestamp: Date())
        }
        .padding(20)
        .frame(width: 560)
    }
}

#Preview("Tool Call Image Thumbnails") {
    ToolCallImageThumbnailsPreview()
}

#Preview("Tool Call Group Duration") {
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    let readCall = ToolCallState(
        toolCallId: "d1",
        name: "read_file",
        title: "File HypergravityKit/Sources/HypergravityKit/TimelineViews.swift",
        kind: "read",
        status: .completed,
        outputText: nil,
        startedAt: base,
        completedAt: base.addingTimeInterval(0.3)
    )
    let commandCall = ToolCallState(
        toolCallId: "d2",
        name: "run_command",
        title: "swift test --filter HypergravityKitTests",
        kind: "execute",
        status: .completed,
        outputText: nil,
        startedAt: base.addingTimeInterval(0.3),
        completedAt: base.addingTimeInterval(2.7)
    )
    let multiTurnCommand = ToolCallState(
        toolCallId: "d5",
        name: "run_command",
        title: "git status; git branch --show-current",
        kind: "execute",
        status: .completed,
        outputText: nil,
        startedAt: base,
        completedAt: base.addingTimeInterval(0.4)
    )
    let multiTurnRead1 = ToolCallState(
        toolCallId: "d6",
        name: "read_file",
        title: "File web/core/package.json",
        kind: "read",
        status: .completed,
        outputText: nil,
        startedAt: base.addingTimeInterval(4.8),
        completedAt: base.addingTimeInterval(4.8)
    )
    let multiTurnRead2 = ToolCallState(
        toolCallId: "d7",
        name: "read_file",
        title: "File web/core/src/domain/region/regionXpLookup.test.ts",
        kind: "read",
        status: .completed,
        outputText: nil,
        startedAt: base.addingTimeInterval(4.8),
        completedAt: base.addingTimeInterval(4.8)
    )
    let runningCall = ToolCallState(
        toolCallId: "d4",
        name: "run_command",
        title: "swift build",
        kind: "execute",
        status: .inProgress,
        outputText: nil,
        startedAt: Date().addingTimeInterval(-4.2),
        completedAt: nil
    )
    VStack(alignment: .leading, spacing: 12) {
        ToolCallGroupView(
            toolCalls: [multiTurnCommand, multiTurnRead1, multiTurnRead2],
            initiallyExpanded: true
        )
        ToolCallGroupView(toolCalls: [readCall, commandCall])
        ToolCallGroupView(toolCalls: [runningCall])
        VStack(alignment: .leading, spacing: 6) {
            ToolCallCardView(toolCall: readCall, timestamp: nil)
            ToolCallCardView(toolCall: commandCall, timestamp: nil)
            ToolCallCardView(toolCall: runningCall, timestamp: nil)
        }
        .padding(.leading, 8)
        ToolCallGroupView(toolCalls: [
            ToolCallState(
                toolCallId: "d3",
                name: "run_command",
                title: "Long Build",
                kind: "execute",
                status: .completed,
                outputText: nil,
                startedAt: base,
                completedAt: base.addingTimeInterval(85.2)
            )
        ])
    }
    .padding(20)
    .frame(width: 560, alignment: .leading)
}

#Preview("Indented Code Block in List") {
    AgentMessageView(
        text: """
        - **Guided Generation（`@Generable` / `@Guide` マクロ）**
          - 自由文をパースする必要がなく、Swift の構造体でそのまま候補配列を受け取れます。
          ```swift
          import FoundationModels

          @Generable
          struct SuggestedPrompts {
              @Guide(description: "ユーザーが次に送りそうな短い返信・指示の候補", .count(3))
              var suggestions: [String]
          }
          ```
          - `streamResponse(to:generating:)` を使えば、候補が 1 件ずつ生成されるたびに段階的に表示することもできます。
        """,
        timestamp: Date()
    )
    .padding(20)
    .frame(width: 640)
}
#Preview("Inline Code Dark") {
    AgentMessageView(
        text: """
        - Eliminates the `<OnScrollGeometryChange Modifier> tried to update multiple times per frame.` SwiftUI runtime fault observed on app launch and session switches.
        - Removes `.onScrollGeometryChange` from `TimelineScrollView` (reproduction confirmed that multi-pass `ScrollView`/`LazyVStack` initial layout flips even discrete `Bool` values multiple times within a single frame).
        - Consolidates user scroll / bottom-pinning tracking into `.onScrollPhaseChange` (including phase end transitions `interacting`/`decelerating` -> `idle`) and suppresses auto-scroll while `isUserScrolling` is active.
        - Tracks content height growth via `.onGeometryChange` on the `LazyVStack` content container using `shouldFollowContentHeightGrowth(from:to:)`.
        - Updates `TimelineScrollTests` accordingly.
        - 日本語でも `inlineMarkdown(_:)` や **`@Generable`**、[`TimelineViews.swift`](https://example.com) のようなインラインコードが明確に見えます。
        - 開発サーバーは `http://localhost:3001` と http://localhost:3001/ で確認できます。
        """,
        timestamp: Date()
    )
    .padding(20)
    .frame(width: 680)
    .preferredColorScheme(.dark)
}

#Preview("Inline Code Light") {
    AgentMessageView(
        text: """
        - Eliminates the `<OnScrollGeometryChange Modifier> tried to update multiple times per frame.` SwiftUI runtime fault observed on app launch and session switches.
        - Removes `.onScrollGeometryChange` from `TimelineScrollView` (`ScrollView`/`LazyVStack`, `Bool`).
        - 日本語でも `inlineMarkdown(_:)` や **`@Generable`**、[`TimelineViews.swift`](https://example.com) のようなインラインコードが明確に見えます。
        - 開発サーバーは `http://localhost:3001` と http://localhost:3001/ で確認できます。
        """,
        timestamp: Date()
    )
    .padding(20)
    .frame(width: 680)
    .preferredColorScheme(.light)
}

#Preview("Thought Block Translated") {
    let thought1 = """
    **Integrating feedback and constraints**

    I'm integrating very valuable user feedback to synchronize sheet detents directly with the push animation. After carefully reviewing their exact requirements for the `SpotDetail` view, I'm adjusting the layout logic to achieve the seamless, simultaneous transition they envision.
    """
    let thought2 = """
    **Isolating core architectural differences**

    I'm now building on this breakthrough to compare the working `SpotDetail` to `AreaDetail` transition against our broken flow. By analyzing implementation details, detent changes, and push mechanics side by side, I'll pinpoint the exact structural delta causing the animation glitch.
    """
    let thought3 = """
    **Verifying conditions in `actionLogSpec.test.ts`**

    I confirmed that `status: Outdated`, `ios_since: 2.0.0`, and `ios_until: 2.3.0` satisfy all conditions in `actionLogSpec.test.ts`.
    """
    let thoughtTitleOnly = """
    **Checking git status**
    """
    let thoughtBodyOnly = """
    Looking through the existing timeline views to see how headers and timestamps are aligned across cards.
    """
    let thoughtLongTitle = """
    **Synchronizing sheet detent transitions with navigation push animations across `SpotDetail` and `AreaDetail` views**

    Checking how the presentation controller coordinates layout updates during interactive transitions.
    """

    let cache = ThoughtTranslationCache()
    let target = systemLanguage()
    cache.store(
        [
            "**Integrating feedback and constraints**": inlineMarkdown("**フィードバックと制約を統合する**"),
            "I'm integrating very valuable user feedback to synchronize sheet detents directly with the push animation. After carefully reviewing their exact requirements for the `SpotDetail` view, I'm adjusting the layout logic to achieve the seamless, simultaneous transition they envision.": inlineMarkdown("シートのデテントをプッシュアニメーションと直接同期させるという、非常に貴重なユーザーフィードバックを統合しています。`SpotDetail` ビューに対する正確な要件を綿密に検討した結果、現在、想定されたシームレスで同時の遷移を実現するためにレイアウトロジックを調整しています。"),
        ],
        for: thought1,
        strategy: .highFidelity,
        target: target
    )
    cache.store(
        [
            "**Isolating core architectural differences**": inlineMarkdown("**コアアーキテクチャの違いの分離**"),
            "I'm now building on this breakthrough to compare the working `SpotDetail` to `AreaDetail` transition against our broken flow. By analyzing implementation details, detent changes, and push mechanics side by side, I'll pinpoint the exact structural delta causing the animation glitch.": inlineMarkdown("この画期的な成果を活かし、作業中の `SpotDetail` から `AreaDetail` への移行を、途切れたフローと比較しています。実装の詳細、デテントの変更、プッシュメカニクスを並べて解析することにより、アニメーションの不具合を引き起こす正確な構造的デルタを特定します。"),
        ],
        for: thought2,
        strategy: .highFidelity,
        target: target
    )
    cache.store(
        [
            "**Verifying conditions in `actionLogSpec.test.ts`**": inlineMarkdown("**`actionLogSpec.test.ts` の条件を検証しています**"),
            "I confirmed that `status: Outdated`, `ios_since: 2.0.0`, and `ios_until: 2.3.0` satisfy all conditions in `actionLogSpec.test.ts`.": inlineMarkdown("`status: Outdated`、`ios_since: 2.0.0`、`ios_until: 2.3.0` が `actionLogSpec.test.ts` のすべての条件を満たしていることを確認しました。"),
        ],
        for: thought3,
        strategy: .highFidelity,
        target: target
    )

    return VStack(alignment: .leading, spacing: 12) {
        ThoughtBlockView(text: thought1, timestamp: Date(), strategy: .highFidelity)
        ThoughtBlockView(text: thought2, timestamp: Date(), strategy: .highFidelity)
        ThoughtBlockView(text: thought3, timestamp: Date(), strategy: .highFidelity)
        ThoughtBlockView(text: thoughtTitleOnly, timestamp: Date(), strategy: .highFidelity)
        ThoughtBlockView(text: thoughtBodyOnly, timestamp: Date(), strategy: .highFidelity)
        ThoughtBlockView(text: thoughtLongTitle, timestamp: Date(), strategy: .highFidelity)
    }
    .environment(\.thoughtTranslationCache, cache)
    .padding(20)
    .frame(width: 720)
}

#Preview("Elicitation - Multiple Questions") {
    let request = ACPElicitationRequest(
        requestID: .int(1),
        sessionId: "preview",
        message: "The agent has 3 questions.",
        fields: [
            ElicitationField(
                name: "q1",
                title: "AutoFix の対象にするコメントの範囲はどれにしますか？",
                description: nil,
                isRequired: false,
                kind: .singleSelect([
                    ElicitationOption(value: "all", title: "(Recommended) 未解決のインラインレビュー + 通常の PR コメント"),
                    ElicitationOption(value: "inline", title: "未解決のインラインレビューのみ"),
                ]),
                defaultValue: nil
            ),
            ElicitationField(
                name: "q1_other",
                title: "Other",
                description: "Optional free-form answer to: AutoFix の対象にするコメントの範囲はどれにしますか？",
                isRequired: false,
                kind: .text,
                defaultValue: nil
            ),
            ElicitationField(
                name: "q2",
                title: "CI 失敗を検知したとき、いつ AutoFix を走らせますか？",
                description: nil,
                isRequired: false,
                kind: .singleSelect([
                    ElicitationOption(value: "after", title: "(Recommended) 全チェック完了後に実行"),
                    ElicitationOption(value: "immediate", title: "失敗が出た瞬間にすぐ実行"),
                ]),
                defaultValue: nil
            ),
            ElicitationField(
                name: "q2_other",
                title: "Other",
                description: "Optional free-form answer to: CI 失敗を検知したとき、いつ AutoFix を走らせますか？",
                isRequired: false,
                kind: .text,
                defaultValue: nil
            ),
            ElicitationField(
                name: "q3",
                title: "AutoFix の ON/OFF 切替 UI はどうしますか？",
                description: nil,
                isRequired: false,
                kind: .singleSelect([
                    ElicitationOption(value: "toggle", title: "(Recommended) デフォルト ON で切替可能にする"),
                    ElicitationOption(value: "always", title: "常に ON"),
                ]),
                defaultValue: nil
            ),
            ElicitationField(
                name: "q3_other",
                title: "Other",
                description: "Optional free-form answer to: AutoFix の ON/OFF 切替 UI はどうしますか？",
                isRequired: false,
                kind: .text,
                defaultValue: nil
            ),
        ]
    )
    VStack(spacing: 16) {
        ElicitationCardView(request: request, initialPageIndex: 0) { _ in }
        ElicitationCardView(request: request, initialPageIndex: 2) { _ in }
    }
    .padding(20)
    .frame(width: 680)
    .preferredColorScheme(.dark)
}

#Preview("Elicitation - Single Question") {
    let request = ACPElicitationRequest(
        requestID: .int(2),
        sessionId: "preview",
        message: "The agent has a question.",
        fields: [
            ElicitationField(
                name: "q1",
                title: "Which approach should we take?",
                description: nil,
                isRequired: false,
                kind: .singleSelect([
                    ElicitationOption(value: "a", title: "(Recommended) Option A"),
                    ElicitationOption(value: "b", title: "Option B"),
                ]),
                defaultValue: nil
            ),
            ElicitationField(
                name: "q1_other",
                title: "Other",
                description: "Optional free-form answer to: Which approach should we take?",
                isRequired: false,
                kind: .text,
                defaultValue: nil
            ),
        ]
    )
    ElicitationCardView(request: request) { _ in }
        .padding(20)
        .frame(width: 680)
        .preferredColorScheme(.dark)
}

#Preview("Ask Question Card") {
    let now = Date()
    let singleAnswered = ToolCallState(
        toolCallId: "q-single",
        name: "ask_question",
        title: "Run ask_question",
        kind: "other",
        status: .completed,
        rawInput: .object([
            "questions": .array([
                .object([
                    "question": .string("RouteDetailView はスタンプラリー（イベント）と通常のツアー詳細の両方で使われています。地図コンポーネントの削除範囲はどれにしますか？"),
                    "options": .array([
                        .string("(Recommended) スタンプラリー／スタンプツアーのみ地図を削除し、通常のツアー詳細の地図は残す"),
                        .string("通常のツアー詳細も含めて RouteDetailView から地図コンポーネントを完全に削除する")
                    ]),
                    "is_multi_select": .bool(false)
                ])
            ])
        ]),
        outputText: "A1: たしかに、モーダルではなくて全画面のスポット詳細から遷移した時など、背景に地図がない時には、スポット詳細画面でやってるように最上部に地図を配置するようにしよう",
        startedAt: now.addingTimeInterval(-76),
        completedAt: now
    )
    let multiAnswered = ToolCallState(
        toolCallId: "q-multi",
        name: "ask_question",
        title: "Run ask_question",
        kind: "other",
        status: .completed,
        rawInput: .object([
            "questions": .array([
                .object([
                    "question": .string("未読ドットを付ける条件はどれにしますか？"),
                    "options": .array([.string("(Recommended) 他のセッションや別画面を見ているときだけ")]),
                    "is_multi_select": .bool(false)
                ]),
                .object([
                    "question": .string("通知対象のアラート種別を選んでください。"),
                    "options": .array([.string("New fatal issue"), .string("Regressed issue")]),
                    "is_multi_select": .bool(true)
                ])
            ])
        ]),
        outputText: "A1: (Recommended) 他のセッションや別画面を見ているときだけ\nA2: New fatal issue, Regressed issue",
        startedAt: now.addingTimeInterval(-21),
        completedAt: now
    )
    let waiting = ToolCallState(
        toolCallId: "q-waiting",
        name: "ask_question",
        title: "Run ask_question",
        kind: "other",
        status: .inProgress,
        rawInput: .object([
            "questions": .array([
                .object([
                    "question": .string("Which approach should we take?"),
                    "options": .array([.string("(Recommended) Option A"), .string("Option B")]),
                    "is_multi_select": .bool(false)
                ])
            ])
        ]),
        outputText: nil,
        startedAt: now.addingTimeInterval(-12),
        completedAt: nil
    )

    VStack(alignment: .leading, spacing: 12) {
        AskQuestionCardView(toolCall: singleAnswered, timestamp: now)
        AskQuestionCardView(toolCall: multiAnswered, timestamp: now)
        AskQuestionCardView(toolCall: waiting, timestamp: now)
    }
    .padding(20)
    .frame(width: 680)
    .preferredColorScheme(.dark)
}

#Preview("Markdown Table Long Cells") {
    ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
            AgentMessageView(
                text: """
                | 案 | ポイント設計 | プレイ感 (目安) | 特徴 |
                | --- | :---: | --- | ---: |
                | A. 初回 / 再訪で分ける (おすすめ) | 初回 100 pt / 再訪 30 pt (または 50 pt) | 初回チェックイン1回で Lv 1→2 (30 pt達成)。街歩きで新規5スポット回ると 500 pt でしっかり貯まる | レポートの「初回 / 再訪」設計と揃う。新しい場所に行く動機が強まる |
                | B. シンプルに一律 100 pt | 一律 100 pt | 2回で Lv 3、5回で Lv 4。1日の上限 (50回) まで回ると 5,000 pt | ルールが最も分かりやすい。ただし6時間おきの再チェックインで自宅でも稼げてしまう |
                | C. 控えめに一律 50 pt | 一律 50 pt | 初回1回で Lv 2、4回で Lv 3、10回で初回レポート1本分 | My Land コインのインフレを最も抑えられる。「現地に行ったご褒美」としてちょうどよい |
                | D. インラインコード付き | `100 pt` / `30 pt` | `checkIn()` を初回実行すると `Lv 1→2` になり、さらに新規5スポット回ると `500 pt` に到達する | `MarkdownTableView` の `InlineMarkdownText` が折り返されても省略されないことの確認 |
                | E. セル内改行 (`<br>`) | 多い (新宿で約 48 回)<br>・ `theaters/{areaId}.json`：1 回<br/>・ `common.json`：1 回 | 少ない (実質 1〜2 回)<br>・ `movie/{id}.json`<br />・ `common.json` | コード内の `<br>` は変換されない |
                """,
                timestamp: Date()
            )
        }
        .padding(20)
    }
    .frame(width: 680, height: 820)
    .preferredColorScheme(.dark)
}
#Preview("Markdown Code Block Copy") {
    ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
            AgentMessageView(
                text: """
                そのままコピーして使えるプロンプトです。

                ```markdown
                Hypergravity の Git worktree 作成機能を、リポジトリルートの `.worktreeinclude` に対応させてください。

                ## 背景・目的
                現在、Hypergravity で worktree を作成すると Git 管理下のファイルのみが展開されます。
                ```

                ```swift
                #Preview("スタンプラリー") {
                    ZStack {
                        SpotCheckInView(spotName: "深大寺", count: 1) // 確認用
                    }
                }
                ```

                ```bash
                git status
                ```

                ```
                plain code block without language
                ```
                """,
                timestamp: Date()
            )
        }
        .padding(20)
    }
    .frame(width: 640, height: 480)
    .preferredColorScheme(.dark)
}

#Preview("Markdown Blockquote") {
    ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
            AgentMessageView(
                text: """
                ### 1. スポットチェックイン時：完了ダイアログが出る

                - ボタン：「シェアする」（共有リンクがある場合）と「OK」
                - 閉じた後：足あと XP を獲得していれば、`XpFeedbackOverlay` が表示される

                > 注意点（以前との違い）
                > PR #6282（分割時）に外された以下の陣地系演出は、PR #6388 の再統合では完了ダイアログには戻っていません（裏のホーム地図側でヘックスが塗られてフラッシュするだけです）：
                > - ハニカムが塗られる Lottie アニメーション
                > - ダイアログ内マップ上の陣地ヘックス表示・タイル数ラベル
                > - 自治体の達成率ピル（「渋谷区 2.8% 達成！」）
                >
                > （※ [spot-check-in.md](https://example.com) にはこれらが残っているような古い記述がそのまま残っています）

                ### 2. ネストとコードブロックを含む引用

                > 外側の引用ブロックです。
                > > 入れ子の引用ブロックで `inlineCode` も使えます。
                >
                > ```swift
                > let quoted = true
                > ```
                """,
                timestamp: Date()
            )
        }
        .padding(20)
    }
    .frame(width: 680, height: 640)
    .preferredColorScheme(.dark)
}

#Preview("Tool Call Group Status") {
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    let failedFirst = ToolCallState(
        toolCallId: "s1",
        name: "run_command",
        title: "gh pr checks 6362 --required",
        kind: "execute",
        status: .failed,
        outputText: nil,
        startedAt: base,
        completedAt: base.addingTimeInterval(2.1)
    )
    let succeededLast = ToolCallState(
        toolCallId: "s2",
        name: "run_command",
        title: "gh pr checks 6362 --watch",
        kind: "execute",
        status: .completed,
        outputText: nil,
        startedAt: base.addingTimeInterval(5.7),
        completedAt: base.addingTimeInterval(61.0)
    )
    let failedLast = ToolCallState(
        toolCallId: "s3",
        name: "run_command",
        title: "swift test",
        kind: "execute",
        status: .failed,
        outputText: nil,
        startedAt: base.addingTimeInterval(65.0),
        completedAt: base.addingTimeInterval(70.0)
    )
    VStack(alignment: .leading, spacing: 16) {
        ToolCallGroupView(toolCalls: [failedFirst, succeededLast], initiallyExpanded: true)
        ToolCallGroupView(toolCalls: [succeededLast, failedLast], initiallyExpanded: true)
    }
    .padding(20)
    .frame(width: 560, alignment: .leading)
    .preferredColorScheme(.dark)
}
#endif
