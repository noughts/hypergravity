import AppKit
import Foundation
import QuickLook
import QuickLookUI
import SwiftTerm
import SwiftUI
import UniformTypeIdentifiers

/// 入力欄だけを独立した View に分離し、`composerText` の更新で
/// `ContentView`（タイムライン・サイドバー・セッションレール）全体が再評価されるのを防ぐ。
struct ComposerAreaView: View {
    @Bindable var store: HypergravityStore
    let workspacePath: String
    let isRunning: Bool
    let errorMessage: String?
    let replySuggestionSource: ReplySuggestionSource?
    var replySuggestionCache: ReplySuggestionCache = .shared
    var pasteboard: NSPasteboard = .general
    @Binding var isFocused: Bool

    private struct MentionSearchTrigger: Equatable {
        let isActive: Bool
        let query: String
        let indexID: UUID
    }

    @State private var isImageDropTargeted = false
    @State private var keyDownMonitor: Any?
    @State private var hostWindowBox = WeakWindowBox()
    @State private var composerSelection: TextSelection?
    @State private var workspaceFileIndex: FileMentionIndex = .empty
    @State private var mentionCandidates: [FileMentionCandidate] = []
    @State private var loadedWorkspacePath: String = ""
    @State private var isLoadingWorkspaceFiles = false
    @State private var selectedMentionIndex = 0
    @State private var dismissedMentionStartOffset: Int?
    @State private var selectedSlashCommandIndex = 0
    @State private var isSlashCommandPickerDismissed = false

    private var canSend: Bool {
        canSendPrompt(
            isReady: store.isConnected,
            text: store.composerText,
            images: store.supportsImagePrompt ? store.composerImages : []
        )
    }

    private var displayedReplySuggestion: String? {
        guard !isRunning,
              store.composerText.isEmpty,
              store.composerImages.isEmpty,
              let source = replySuggestionSource,
              case .some(let suggestion) = replySuggestionCache.cachedSuggestion(for: source) else {
            return nil
        }
        return suggestion
    }

    private var currentActiveMention: ActiveFileMention? {
        let text = store.composerText
        let cursor: String.Index? = {
            guard let selection = composerSelection,
                  case .selection(let range) = selection.indices,
                  range.lowerBound == range.upperBound else {
                return nil
            }
            return range.upperBound
        }()
        return activeFileMention(in: text, cursor: cursor)
    }

    private func mentionStartOffset(for mention: ActiveFileMention?) -> Int? {
        mention.map {
            store.composerText.distance(from: store.composerText.startIndex, to: $0.range.lowerBound)
        }
    }

    private func isMentionDismissed(_ mention: ActiveFileMention?) -> Bool {
        guard let startOffset = mentionStartOffset(for: mention) else { return false }
        return dismissedMentionStartOffset == startOffset
    }

    private func selectFileMention(_ candidate: FileMentionCandidate) {
        guard let mention = currentActiveMention else { return }
        let replacement = applyingFileMention(
            candidate.relativePath,
            replacing: mention,
            in: store.composerText
        )
        store.composerText = replacement.text
        let safeOffset = min(replacement.cursorOffset, replacement.text.count)
        let cursorIndex = replacement.text.index(replacement.text.startIndex, offsetBy: safeOffset)
        composerSelection = TextSelection(insertionPoint: cursorIndex)
        selectedMentionIndex = 0
        dismissedMentionStartOffset = nil
        isFocused = true
    }

    private func selectSlashCommand(_ command: ACPSlashCommand) {
        store.applySlashCommand(command)
        composerSelection = TextSelection(insertionPoint: store.composerText.endIndex)
        selectedSlashCommandIndex = 0
        isSlashCommandPickerDismissed = false
        isFocused = true
    }

    var body: some View {
        let activeSlashCommands = isSlashCommandPickerDismissed ? [] : store.filteredSlashCommands
        let clampedSlashCommandIndex = clampedPickerIndex(selectedSlashCommandIndex, count: activeSlashCommands.count)
        let shouldShowSlashCommandPicker = !activeSlashCommands.isEmpty
        let activeMention = currentActiveMention
        let mentionStartOffset = mentionStartOffset(for: activeMention)
        let isMentionActive = activeMention != nil && !isMentionDismissed(activeMention)
        let activeCandidates = isMentionActive ? mentionCandidates : []
        let clampedMentionIndex = clampedPickerIndex(selectedMentionIndex, count: activeCandidates.count)
        let shouldShowFileMentionPicker = isMentionActive && (!activeCandidates.isEmpty || isLoadingWorkspaceFiles)
        let mentionLoadTrigger = isMentionActive ? workspacePath : ""
        let mentionSearchTrigger = MentionSearchTrigger(
            isActive: isMentionActive,
            query: activeMention?.query ?? "",
            indexID: workspaceFileIndex.id
        )

        let queuedPrompts = store.activeQueuedPrompts
        let fieldShape = RoundedRectangle(cornerRadius: 19, style: .continuous)
        let isDropHighlighted = isImageDropTargeted && store.supportsImagePrompt
        let placeholderString: String = if !isRunning {
            String(localized: "Enter a prompt...")
        } else if !queuedPrompts.isEmpty {
            switch store.sendKeyBehavior {
            case .returnKey:
                String(localized: "Press Return to steer, or type to queue...")
            case .commandReturn:
                String(localized: "Press Command+Return to steer, or type to queue...")
            }
        } else {
            String(localized: "Queue a follow-up...")
        }

        VStack(alignment: .leading, spacing: 8) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.body)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .padding(.horizontal, 4)
            }

            if !queuedPrompts.isEmpty {
                QueuedPromptsStripView(
                    prompts: queuedPrompts,
                    onSteer: { store.steerQueuedPrompt(id: $0) },
                    onRemove: { store.removeQueuedPrompt(id: $0) }
                )
            }

            GlassEffectContainer(spacing: 10) {
                HStack(alignment: .bottom, spacing: 10) {
                    if store.supportsImagePrompt {
                        Button {
                            store.chooseImages()
                        } label: {
                            Image(systemName: "plus")
                                .font(.title3.weight(.medium))
                                .foregroundStyle(.primary)
                                .frame(width: 36, height: 36)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("Attach Images")
                        .help("Attach Images (or paste / drag & drop)")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        if !store.composerImages.isEmpty {
                            ComposerImagesStripView(
                                images: store.composerImages,
                                onReplace: { store.replaceComposerImage($0) },
                                onRemove: { store.removeComposerImage(id: $0) }
                            )
                        }

                        ZStack(alignment: .topLeading) {
                            if let suggestion = displayedReplySuggestion {
                                HStack(spacing: 6) {
                                    Text(suggestion)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Text(verbatim: "Tab")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.tertiary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .strokeBorder(.quaternary, lineWidth: 0.75)
                                        )
                                        .fixedSize()
                                }
                                .allowsHitTesting(false)
                            } else {
                                Text(verbatim: placeholderString)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .allowsHitTesting(false)
                                    .opacity(store.composerText.isEmpty ? 1 : 0)
                            }

                            ComposerTextView(
                                text: $store.composerText,
                                selection: $composerSelection,
                                isFocused: $isFocused,
                                accessibilityLabel: placeholderString,
                                minLines: 1,
                                maxLines: 8,
                                sendKeyBehavior: store.sendKeyBehavior,
                                pasteboard: pasteboard,
                                canPasteImages: { store.canPasteImagesFromPasteboard(pasteboard) },
                                onPasteImages: { store.pasteImagesFromPasteboard(pasteboard) },
                                onWindowChange: { hostWindowBox.window = $0 },
                                onSubmit: {
                                    if shouldShowFileMentionPicker, !activeCandidates.isEmpty {
                                        selectFileMention(activeCandidates[clampedMentionIndex])
                                    } else if shouldShowSlashCommandPicker {
                                        selectSlashCommand(activeSlashCommands[clampedSlashCommandIndex])
                                    } else if canSend {
                                        store.sendCurrentPrompt()
                                    } else if isRunning, !queuedPrompts.isEmpty {
                                        store.steerNextQueuedPrompt()
                                    }
                                }
                            )
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 20, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        isDropHighlighted
                            ? Color.accentColor.opacity(0.08)
                            : Color.primary.opacity(0.03),
                        in: fieldShape
                    )
                    .overlay(
                        fieldShape.strokeBorder(
                            isDropHighlighted
                                ? Color.accentColor
                                : Color.primary.opacity(0.14),
                            lineWidth: isDropHighlighted ? 1.5 : 1
                        )
                    )

                    if isRunning {
                        if canSend {
                            Button {
                                store.sendCurrentPrompt()
                            } label: {
                                Image(systemName: "arrow.up")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.white)
                                    .frame(width: 36, height: 36)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.tint(.accentColor).interactive(), in: .circle)
                            .accessibilityLabel("Queue Prompt")
                            .help("Queue Prompt")
                        }

                        Button {
                            store.cancelActiveTurn()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 36, height: 36)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("Stop Generation")
                        .help("Stop Generation")
                    } else {
                        Button {
                            store.sendCurrentPrompt()
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(canSend ? Color.white : Color.secondary.opacity(0.5))
                                .frame(width: 36, height: 36)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            canSend ? .regular.tint(.accentColor).interactive() : .regular,
                            in: .circle
                        )
                        .disabled(!canSend)
                        .accessibilityLabel("Send Prompt")
                        .help("Send Prompt")
                    }
                }
            }
            .overlay(alignment: .top) {
                Color.clear
                    .frame(height: 0)
                    .overlay(alignment: .bottom) {
                        if shouldShowFileMentionPicker {
                            FileMentionPickerView(
                                candidates: activeCandidates,
                                selectedIndex: clampedMentionIndex,
                                isLoading: isLoadingWorkspaceFiles,
                                onSelect: { selectFileMention($0) },
                                onHover: { selectedMentionIndex = $0 }
                            )
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 8)
                        } else if shouldShowSlashCommandPicker {
                            SlashCommandPickerView(
                                commands: activeSlashCommands,
                                selectedIndex: clampedSlashCommandIndex,
                                onSelect: { selectSlashCommand($0) },
                                onHover: { selectedSlashCommandIndex = $0 }
                            )
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 8)
                        }
                    }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .onChange(of: store.composerText) { _, newText in
            if newText.isEmpty {
                composerSelection = nil
            }
            if selectedSlashCommandIndex != 0 {
                selectedSlashCommandIndex = 0
            }
            if !newText.hasPrefix("/"), isSlashCommandPickerDismissed {
                isSlashCommandPickerDismissed = false
            }
        }
        .onChange(of: activeMention?.query) { _, _ in
            selectedMentionIndex = 0
        }
        .onChange(of: mentionStartOffset) { _, newOffset in
            if newOffset != dismissedMentionStartOffset {
                dismissedMentionStartOffset = nil
            }
        }
        .task(id: replySuggestionSource) {
            guard let source = replySuggestionSource else { return }
            guard replySuggestionCache.cachedSuggestion(for: source) == nil else { return }
            let generated = await generateReplySuggestion(for: source)
            guard !Task.isCancelled else { return }
            replySuggestionCache.store(generated, for: source)
        }
        .task(id: mentionLoadTrigger) {
            guard !mentionLoadTrigger.isEmpty else { return }
            let needsSpinner = workspaceFileIndex.isEmpty || loadedWorkspacePath != mentionLoadTrigger
            if needsSpinner {
                isLoadingWorkspaceFiles = true
            }
            let files = await listWorkspaceFiles(in: mentionLoadTrigger)
            guard !Task.isCancelled else { return }
            let index = await Task.detached(priority: .userInitiated) {
                FileMentionIndex(paths: files)
            }.value
            guard !Task.isCancelled else { return }
            workspaceFileIndex = index
            loadedWorkspacePath = mentionLoadTrigger
            isLoadingWorkspaceFiles = false
        }
        .task(id: mentionSearchTrigger) {
            guard mentionSearchTrigger.isActive, !workspaceFileIndex.isEmpty else {
                mentionCandidates = []
                return
            }
            let index = workspaceFileIndex
            let query = mentionSearchTrigger.query
            let searchTask = Task.detached(priority: .userInitiated) {
                index.matchCandidates(query: query)
            }
            let results = await withTaskCancellationHandler {
                await searchTask.value
            } onCancel: {
                searchTask.cancel()
            }
            guard !Task.isCancelled else { return }
            mentionCandidates = results
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $isImageDropTargeted) { providers in
            store.handleDroppedImageProviders(providers)
        }
        .onAppear {
            installKeyDownMonitor()
        }
        .onDisappear {
            removeKeyDownMonitor()
        }
    }

    private func installKeyDownMonitor() {
        removeKeyDownMonitor()
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if handleFocusedComposerKeyDown(event) {
                return nil
            }
            if handleEscapeCancelKeyDown(event) {
                return nil
            }
            return event
        }
    }

    private func handleFocusedComposerKeyDown(_ event: NSEvent) -> Bool {
        guard isFocused else { return false }
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView,
           textView.hasMarkedText() {
            return false
        }

        if let action = fileMentionPickerKeyAction(
            keyCode: event.keyCode,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifierFlags: event.modifierFlags
        ),
           handlePickerKeyAction(action) {
            return true
        }

        let flags = event.modifierFlags.intersection([.shift, .control, .option, .command])
        if flags.isEmpty,
           event.keyCode == 48,
           store.composerText.isEmpty,
           store.composerImages.isEmpty,
           let session = store.activeSession,
           let source = HypergravityKit.replySuggestionSource(
               in: session.timeline,
               isRunning: session.isActivelyRunning
           ),
           case .some(.some(let suggestion)) = replySuggestionCache.cachedSuggestion(for: source) {
            store.composerText = suggestion
            composerSelection = TextSelection(insertionPoint: suggestion.endIndex)
            return true
        }

        return false
    }

    private func handlePickerKeyAction(_ action: FileMentionPickerKeyAction) -> Bool {
        if let mention = currentActiveMention, !isMentionDismissed(mention) {
            if action == .dismiss {
                guard !mentionCandidates.isEmpty || isLoadingWorkspaceFiles else { return false }
                dismissedMentionStartOffset = mentionStartOffset(for: mention)
                return true
            }
            guard !mentionCandidates.isEmpty else { return false }
            switch action {
            case .moveDown:
                selectedMentionIndex = steppedPickerIndex(selectedMentionIndex, delta: 1, count: mentionCandidates.count)
            case .moveUp:
                selectedMentionIndex = steppedPickerIndex(selectedMentionIndex, delta: -1, count: mentionCandidates.count)
            case .confirm:
                selectFileMention(mentionCandidates[clampedPickerIndex(selectedMentionIndex, count: mentionCandidates.count)])
            case .dismiss:
                break
            }
            return true
        }

        guard !isSlashCommandPickerDismissed else { return false }
        let commands = store.filteredSlashCommands
        guard !commands.isEmpty else { return false }
        switch action {
        case .dismiss:
            isSlashCommandPickerDismissed = true
        case .moveDown:
            selectedSlashCommandIndex = steppedPickerIndex(selectedSlashCommandIndex, delta: 1, count: commands.count)
        case .moveUp:
            selectedSlashCommandIndex = steppedPickerIndex(selectedSlashCommandIndex, delta: -1, count: commands.count)
        case .confirm:
            selectSlashCommand(commands[clampedPickerIndex(selectedSlashCommandIndex, count: commands.count)])
        }
        return true
    }

    private func handleEscapeCancelKeyDown(_ event: NSEvent) -> Bool {
        guard event.keyCode == 53,
              !event.isARepeat,
              store.activeSession?.isActivelyRunning == true,
              let hostWindow = hostWindowBox.window,
              event.window === hostWindow else {
            return false
        }

        let firstResponder = hostWindow.firstResponder
        let hasMarkedText = (firstResponder as? NSTextView)?.hasMarkedText() == true
        let isTerminalFocused = firstResponder is TerminalView
        let hasBlockingModalOrPopover = hostWindow.attachedSheet != nil
            || (hostWindow.childWindows?.contains(where: { $0.isVisible && $0 is NSPanel && !$0.ignoresMouseEvents }) ?? false)

        guard shouldCancelActiveTurnOnKeyDown(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags,
            isRepeat: event.isARepeat,
            isRunning: true,
            hasMarkedText: hasMarkedText,
            isTerminalFocused: isTerminalFocused,
            hasBlockingModalOrPopover: hasBlockingModalOrPopover
        ) else {
            return false
        }

        store.cancelActiveTurn()
        return true
    }

    private func removeKeyDownMonitor() {
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
            keyDownMonitor = nil
        }
    }
}

/// プロンプト送信に使う Return キーの挙動。設定画面で選ぶ。
nonisolated enum SendKeyBehavior: String, Sendable {
    /// Return で送信、Shift + Return 等で改行。
    case returnKey
    /// Command + Return で送信、Return で改行。
    case commandReturn
}

/// 入力欄で Return キーを押したときの動作。
nonisolated enum ComposerReturnKeyAction: Equatable, Sendable {
    case submit
    case insertNewline
}

/// 修飾キーと設定から、Return キー押下時の動作を判定する純粋関数。
nonisolated func composerReturnKeyAction(
    modifierFlags: NSEvent.ModifierFlags,
    behavior: SendKeyBehavior
) -> ComposerReturnKeyAction {
    let modifiers = modifierFlags.intersection([.shift, .option, .control, .command])
    let isSubmit = modifiers == .command || (behavior == .returnKey && modifiers.isEmpty)
    return isSubmit ? .submit : .insertNewline
}

/// キーイベントが実行中セッションの推論停止（Escape）に該当するかを判定する純粋関数。
nonisolated func shouldCancelActiveTurnOnKeyDown(
    keyCode: UInt16,
    modifierFlags: NSEvent.ModifierFlags,
    isRepeat: Bool,
    isRunning: Bool,
    hasMarkedText: Bool,
    isTerminalFocused: Bool,
    hasBlockingModalOrPopover: Bool
) -> Bool {
    guard isRunning,
          !isRepeat,
          !hasMarkedText,
          !isTerminalFocused,
          !hasBlockingModalOrPopover else {
        return false
    }
    let modifiers = modifierFlags.intersection([.shift, .option, .control, .command])
    return modifiers.isEmpty && keyCode == 53
}

private final class WeakWindowBox {
    weak var window: NSWindow?
}

/// 入力欄の高さを最小行数〜最大行数の範囲に収める純粋関数。
nonisolated func composerTextViewHeight(
    usedHeight: CGFloat,
    lineHeight: CGFloat,
    minLines: Int = 1,
    maxLines: Int = 8
) -> CGFloat {
    let safeLineHeight = max(lineHeight, 1)
    let minHeight = ceil(safeLineHeight * CGFloat(max(minLines, 1)))
    let maxHeight = ceil(safeLineHeight * CGFloat(max(maxLines, minLines)))
    return min(max(ceil(usedHeight), minHeight), maxHeight)
}

/// `NSTextView` の UTF-16 `NSRange` を SwiftUI の `TextSelection` へ変換する純粋関数。
nonisolated func composerTextSelection(from nsRange: NSRange, in text: String) -> TextSelection? {
    guard nsRange.location != NSNotFound,
          let range = Range(nsRange, in: text) else {
        return nil
    }
    return TextSelection(range: range)
}

/// SwiftUI の `TextSelection` を `NSTextView` の UTF-16 `NSRange` へ変換する純粋関数。
/// `selection` が古い文字列由来の範囲外インデックスや異なるエンコーディング（UTF-8 / UTF-16）の
/// `String.Index` を持っていても安全に正規化し、無効な場合は `nil` を返す。
nonisolated func composerNSRange(from selection: TextSelection?, in text: String) -> NSRange? {
    guard let selection,
          case .selection(let range) = selection.indices,
          let lower = normalizedStringIndex(range.lowerBound, in: text) else {
        return nil
    }
    let upper: String.Index
    if range.upperBound == range.lowerBound {
        upper = lower
    } else if let normalizedUpper = normalizedStringIndex(range.upperBound, in: text),
              lower <= normalizedUpper {
        upper = normalizedUpper
    } else {
        return nil
    }
    return NSRange(lower..<upper, in: text)
}

/// TextKit 1 (`NSLayoutManager`) を使うプロンプト入力欄。
/// SwiftUI の `TextField(axis: .vertical)` は内部で TextKit 2 を使うため、macOS 26 で複数行になると
/// 各行を均等幅に縮めて右側に不自然な余白を作る。TextKit 1 の `NSTextView` を使うことで、
/// 単語境界と禁則処理を守りつつ右端まで自然に埋めて折り返す。
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var selection: TextSelection?
    @Binding var isFocused: Bool
    let accessibilityLabel: String
    let minLines: Int
    let maxLines: Int
    let sendKeyBehavior: SendKeyBehavior
    var pasteboard: NSPasteboard = .general
    let canPasteImages: () -> Bool
    let onPasteImages: () -> Bool
    let onWindowChange: (NSWindow?) -> Void
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let textContainer = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        textContainer.lineFragmentPadding = 0
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)

        let font = NSFont.preferredFont(forTextStyle: .title2)
        let initialLineHeight = ceil(layoutManager.defaultLineHeight(for: font))
        let textView = ComposerNSTextView(
            frame: NSRect(x: 0, y: 0, width: 1, height: initialLineHeight),
            textContainer: textContainer
        )
        textView.font = font
        textView.textColor = .labelColor
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: initialLineHeight)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.textContainerInset = .zero
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.unregisterDraggedTypes()
        textView.setAccessibilityLabel(accessibilityLabel)
        textView.delegate = context.coordinator
        textView.onFocusChange = { [weak coordinator = context.coordinator, weak textView] in
            guard let textView else { return }
            coordinator?.syncFocusState(from: textView)
        }
        textView.onCommandReturn = { [weak coordinator = context.coordinator] event in
            coordinator?.handleCommandReturn(event) ?? false
        }
        textView.pasteboard = pasteboard
        textView.canPasteImages = { [weak coordinator = context.coordinator] in
            coordinator?.parent.canPasteImages() ?? false
        }
        textView.onPasteImages = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onPasteImages() ?? false
        }
        textView.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.parent.onWindowChange(window)
        }

        let scrollView = ComposerScrollView()
        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let textView = scrollView.documentView as? ComposerNSTextView else { return }
        textView.pasteboard = pasteboard

        if textView.accessibilityLabel() != accessibilityLabel {
            textView.setAccessibilityLabel(accessibilityLabel)
        }

        let font = NSFont.preferredFont(forTextStyle: .title2)
        if textView.font != font {
            textView.font = font
            coordinator.lastReportedHeight = nil
            scrollView.invalidateIntrinsicContentSize()
        }

        if !textView.hasMarkedText() {
            coordinator.isApplyingExternalUpdate = true
            defer { coordinator.isApplyingExternalUpdate = false }
            if textView.string != text {
                textView.string = text
                coordinator.lastReportedHeight = nil
                scrollView.invalidateIntrinsicContentSize()
            }
            if let targetRange = composerNSRange(from: selection, in: textView.string),
               textView.selectedRange() != targetRange {
                textView.setSelectedRange(targetRange)
                textView.scrollRangeToVisible(targetRange)
            }
        }

        if isFocused,
           !coordinator.lastSyncedIsFocused,
           let window = textView.window,
           window.firstResponder !== textView,
           !coordinator.pendingFocusRequest {
            coordinator.pendingFocusRequest = true
            DispatchQueue.main.async {
                coordinator.pendingFocusRequest = false
                guard coordinator.parent.isFocused,
                      let window = textView.window,
                      window.firstResponder !== textView else {
                    return
                }
                window.makeFirstResponder(textView)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scrollView: NSScrollView, context: Context) -> CGSize? {
        guard let textView = scrollView.documentView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return nil
        }
        let font = textView.font ?? NSFont.preferredFont(forTextStyle: .title2)
        let lineHeight = layoutManager.defaultLineHeight(for: font)
        let proposedWidth = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let targetWidth = proposedWidth ?? scrollView.contentSize.width
        guard targetWidth > 0 else {
            let minHeight = composerTextViewHeight(usedHeight: 0, lineHeight: lineHeight, minLines: minLines, maxLines: maxLines)
            return CGSize(width: 1, height: minHeight)
        }

        let previousSize = textContainer.containerSize
        if abs(previousSize.width - targetWidth) > 0.01 || previousSize.height != .greatestFiniteMagnitude {
            textContainer.containerSize = NSSize(width: targetWidth, height: .greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: textContainer)
        let usedHeight = layoutManager.usedRect(for: textContainer).height
        if abs(textContainer.containerSize.width - previousSize.width) > 0.01
            || textContainer.containerSize.height != previousSize.height {
            textContainer.containerSize = previousSize
        }

        let height = composerTextViewHeight(
            usedHeight: usedHeight,
            lineHeight: lineHeight,
            minLines: minLines,
            maxLines: maxLines
        )
        context.coordinator.lastReportedHeight = height
        return CGSize(width: targetWidth, height: height)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        var pendingFocusRequest = false
        var lastSyncedIsFocused = false
        var isApplyingExternalUpdate = false
        var lastReportedHeight: CGFloat?

        init(parent: ComposerTextView) {
            self.parent = parent
        }

        func syncFocusState(from textView: NSTextView) {
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView else { return }
                let actualFocused = textView.window?.firstResponder === textView
                self.lastSyncedIsFocused = actualFocused
                if self.parent.isFocused != actualFocused {
                    self.parent.isFocused = actualFocused
                }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let currentText = textView.string
            if parent.text != currentText {
                parent.text = currentText
            }
            if !textView.hasMarkedText() {
                let nextSelection = composerTextSelection(from: textView.selectedRange(), in: currentText)
                if parent.selection != nextSelection {
                    parent.selection = nextSelection
                }
            }
            if let layoutManager = textView.layoutManager,
               let textContainer = textView.textContainer {
                layoutManager.ensureLayout(for: textContainer)
                let usedHeight = layoutManager.usedRect(for: textContainer).height
                let font = textView.font ?? NSFont.preferredFont(forTextStyle: .title2)
                let nextHeight = composerTextViewHeight(
                    usedHeight: usedHeight,
                    lineHeight: layoutManager.defaultLineHeight(for: font),
                    minLines: parent.minLines,
                    maxLines: parent.maxLines
                )
                if lastReportedHeight != nextHeight {
                    lastReportedHeight = nextHeight
                    textView.enclosingScrollView?.invalidateIntrinsicContentSize()
                }
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplyingExternalUpdate,
                  let textView = notification.object as? NSTextView,
                  !textView.hasMarkedText() else { return }
            let nextSelection = composerTextSelection(from: textView.selectedRange(), in: textView.string)
            if parent.selection != nextSelection {
                parent.selection = nextSelection
            }
        }

        func handleCommandReturn(_ event: NSEvent) -> Bool {
            guard composerReturnKeyAction(modifierFlags: event.modifierFlags, behavior: parent.sendKeyBehavior) == .submit else {
                return false
            }
            parent.onSubmit()
            return true
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)),
                  !textView.hasMarkedText() else {
                return false
            }
            let modifiers = NSApp.currentEvent?.modifierFlags ?? []
            switch composerReturnKeyAction(modifierFlags: modifiers, behavior: parent.sendKeyBehavior) {
            case .submit:
                parent.onSubmit()
            case .insertNewline:
                textView.insertNewlineIgnoringFieldEditor(nil)
            }
            return true
        }
    }
}

private final class ComposerScrollView: NSScrollView {
    override func layout() {
        super.layout()
        guard let textView = documentView as? NSTextView else { return }
        let width = contentSize.width
        let minHeight = contentSize.height
        if width > 0, abs(textView.frame.width - width) > 0.01 {
            textView.frame.size.width = width
        }
        if minHeight > 0, abs(textView.minSize.height - minHeight) > 0.01 {
            textView.minSize = NSSize(width: 0, height: minHeight)
        }
        if minHeight > 0, textView.frame.height < minHeight {
            textView.frame.size.height = minHeight
        }
    }
}

final class ComposerNSTextView: NSTextView {
    var onFocusChange: (() -> Void)?
    var onCommandReturn: ((NSEvent) -> Bool)?
    var canPasteImages: (() -> Bool)?
    var onPasteImages: (() -> Bool)?
    var onWindowChange: ((NSWindow?) -> Void)?
    var pasteboard: NSPasteboard = .general

    /// 入力欄にフォーカスがある状態でツールコールサムネイル等の Quick Look を開いた際に、
    /// `NSTextView` の既定実装が `QLPreviewPanel` のデータソースを乗っ取るのを防ぐ。
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSText.paste(_:)) {
            guard isEditable, !hasMarkedText() else { return false }
            if canPasteImages?() == true {
                return true
            }
            if pasteboard === NSPasteboard.general {
                return super.validateUserInterfaceItem(item)
            }
            return pasteboard.availableType(from: readablePasteboardTypes) != nil
        }
        return super.validateUserInterfaceItem(item)
    }

    override func paste(_ sender: Any?) {
        if !hasMarkedText(), onPasteImages?() == true {
            return
        }
        if pasteboard === NSPasteboard.general {
            super.paste(sender)
            return
        }
        _ = readSelection(from: pasteboard)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self,
           !hasMarkedText(),
           event.keyCode == 36 || event.keyCode == 76,
           onCommandReturn?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result {
            onFocusChange?()
        }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result {
            onFocusChange?()
        }
        return result
    }
}

private struct QueuedPromptsStripView: View {
    let prompts: [QueuedPrompt]
    let onSteer: (UUID) -> Void
    let onRemove: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(prompts) { item in
                HStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.body)
                        .foregroundStyle(.secondary)

                    if !item.text.isEmpty {
                        Text(item.text)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        Text("Image attachment")
                            .foregroundStyle(.secondary)
                    }

                    if !item.images.isEmpty {
                        Label("\(item.images.count)", systemImage: "photo")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    Button {
                        onSteer(item.id)
                    } label: {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Send Immediately (Steer)")
                    .help("Send Immediately (Steer)")

                    Button {
                        onRemove(item.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove Queued Prompt")
                    .help("Remove Queued Prompt")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }
        }
    }
}

private struct ComposerImagesStripView: View {
    let images: [ACPImageContent]
    let onReplace: (ACPImageContent) -> Void
    let onRemove: (String) -> Void

    @State private var editingImage: ACPImageContent?
    @State private var previewURL: URL?
    @State private var previewURLs: [URL] = []
    @State private var previewTask: Task<Void, Never>?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(images) { image in
                    ComposerImageThumbnailView(
                        image: image,
                        onEdit: { editingImage = image },
                        onPreview: { openQuickLook(for: image) },
                        onRemove: { onRemove(image.id) }
                    )
                }
            }
        }
        .sheet(item: $editingImage) { image in
            ImageMarkupSheetView(
                image: image,
                onSave: onReplace
            )
        }
        .quickLookPreview($previewURL, in: previewURLs)
        .onDisappear {
            previewTask?.cancel()
            previewTask = nil
        }
    }

    private func openQuickLook(for selectedImage: ACPImageContent) {
        previewTask?.cancel()
        let currentImages = images
        let selectedId = selectedImage.id
        previewTask = Task {
            let resolved = await Task.detached(priority: .userInitiated) {
                quickLookPreviewURLs(for: currentImages, selecting: selectedId)
            }.value
            guard !Task.isCancelled, let selectedURL = resolved.selectedURL else { return }
            previewURLs = resolved.urls
            previewURL = selectedURL
        }
    }
}

private struct ComposerImageThumbnailView: View {
    let image: ACPImageContent
    let onEdit: () -> Void
    let onPreview: () -> Void
    let onRemove: () -> Void
    @State private var nsImage: NSImage?
    @State private var isHovering = false

    var body: some View {
        let label = image.filename ?? String(localized: "Attached Image")

        ZStack(alignment: .topTrailing) {
            if let nsImage {
                Button(action: onEdit) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 64, height: 64)
                        .overlay(alignment: .bottomTrailing) {
                            if isHovering {
                                Image(systemName: "pencil.tip.crop.circle.fill")
                                    .font(.callout)
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.75))
                                    .padding(4)
                                    .transition(.opacity)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .accessibilityLabel(label)
                .help("\(label) — \(String(localized: "Markup"))")
                .contextMenu {
                    Button {
                        onEdit()
                    } label: {
                        Label("Markup", systemImage: "pencil.tip.crop.circle")
                    }
                    Button {
                        onPreview()
                    } label: {
                        Label("Quick Look", systemImage: "eye")
                    }
                    Divider()
                    Button(role: .destructive) {
                        onRemove()
                    } label: {
                        Label("Remove Image", systemImage: "trash")
                    }
                }
            }

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.75))
            }
            .buttonStyle(.plain)
            .offset(x: 4, y: -4)
            .accessibilityLabel("Remove Image")
            .help("Remove Image")
        }
        .padding(.top, 4)
        .padding(.trailing, 4)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .onChange(of: image.data, initial: true) { _, newData in
            nsImage = NSImage(data: newData)
        }
    }
}

#Preview("Queued Prompts") {
    @Previewable @State var isFocused = false
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    let now = ISO8601DateFormatter().string(from: Date())
    let cwd = "/Users/noughts/Developer/hypergravity"

    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.27",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    store.loadedSessions["s-queue-demo"] = SessionState(
        sessionId: "s-queue-demo",
        cwd: cwd,
        title: "Queue & Steer Demo",
        updatedAt: now,
        isRunning: true
    )
    store.activeSessionId = "s-queue-demo"
    store.queuedPromptsBySession["s-queue-demo"] = [
        QueuedPrompt(text: "あ、先に ContentView.swift のレイアウトだけ確認して"),
        QueuedPrompt(text: "終わったら変更内容のサマリーも書いてください")
    ]

    return VStack(spacing: 0) {
        Spacer()
        ComposerAreaView(
            store: store,
            workspacePath: "/tmp/demo-workspace",
            isRunning: true,
            errorMessage: nil,
            replySuggestionSource: nil,
            isFocused: $isFocused
        )
    }
    .font(.title2)
    .frame(width: 680, height: 220)
}

#Preview("Composer Reply Suggestion") {
    @Previewable @State var isFocused = false
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.27",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    let source = ReplySuggestionSource(
        messageId: "preview-agent-1",
        agentMessage: "テストを追加しました。このまま進めますか？",
        previousUserMessage: nil
    )
    let cache = ReplySuggestionCache()
    cache.store("はい、その方針で進めてテストも実行してください", for: source)

    return VStack(spacing: 0) {
        Spacer()
        ComposerAreaView(
            store: store,
            workspacePath: "/tmp/demo-workspace",
            isRunning: false,
            errorMessage: nil,
            replySuggestionSource: source,
            replySuggestionCache: cache,
            isFocused: $isFocused
        )
    }
    .frame(width: 680, height: 140)
}

#Preview("Composer Multiline Wrapping") {
    @Previewable @State var isFocused = false
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.27",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    store.composerText = "これ、なんでこんな中途半端な場所で改行してるんだろう？プロンプトのテキスト入力ボックスでも同様に、まだ右に隙間があるのに改行するケースがある気がする。原因わかる？問題再現して修正してください。"

    return VStack(spacing: 0) {
        Spacer()
        ComposerAreaView(
            store: store,
            workspacePath: "/tmp/demo-workspace",
            isRunning: false,
            errorMessage: nil,
            replySuggestionSource: nil,
            isFocused: $isFocused
        )
    }
    .font(.title2)
    .frame(width: 780, height: 180)
    .preferredColorScheme(.dark)
}

#Preview("Composer Attached Images") {
    @Previewable @State var isFocused = false
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.27",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    let samplePNG: (NSColor) -> Data = { color in
        let image = NSImage(size: NSSize(width: 120, height: 120))
        image.lockFocus()
        color.setFill()
        NSRect(x: 0, y: 0, width: 120, height: 120).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            return Data()
        }
        return png
    }
    store.composerImages = [
        ACPImageContent(id: "preview-img-1", data: samplePNG(.systemIndigo), mimeType: "image/png", filename: "map.png"),
        ACPImageContent(id: "preview-img-2", data: samplePNG(.systemTeal), mimeType: "image/png", filename: "detail.png")
    ]
    store.composerText = "この画面の"

    return VStack(spacing: 0) {
        Spacer()
        ComposerAreaView(
            store: store,
            workspacePath: "/tmp/demo-workspace",
            isRunning: false,
            errorMessage: nil,
            replySuggestionSource: nil,
            isFocused: $isFocused
        )
    }
    .font(.title2)
    .frame(width: 680, height: 220)
    .preferredColorScheme(.dark)
}
