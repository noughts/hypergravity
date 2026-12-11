import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// `NSTextView` の UTF-16 カーソル位置を `String.Index` へ安全に変換する。
nonisolated func composerCursorIndex(in text: String, utf16Offset: Int?) -> String.Index? {
    guard let utf16Offset,
          utf16Offset >= 0,
          let utf16Index = text.utf16.index(
              text.utf16.startIndex,
              offsetBy: utf16Offset,
              limitedBy: text.utf16.endIndex
          ) else {
        return nil
    }
    return utf16Index.samePosition(in: text)
}

/// 入力欄だけを独立した View に分離し、`composerText` の更新で
/// `ContentView`（タイムライン・サイドバー・セッションレール）全体が再評価されるのを防ぐ。
struct ComposerAreaView: View {
    @Bindable var store: HypergravityStore
    let workspacePath: String
    let isRunning: Bool
    let errorMessage: String?
    let replySuggestionSource: ReplySuggestionSource?
    var replySuggestionCache: ReplySuggestionCache = .shared
    var isFocused: FocusState<Bool>.Binding

    private struct MentionSearchTrigger: Equatable {
        let isActive: Bool
        let query: String
        let indexID: UUID
    }

    @State private var isImageDropTargeted = false
    @State private var keyDownMonitor: Any?
    @State private var composerCursorUTF16Offset: Int?
    @State private var workspaceFileIndex: FileMentionIndex = .empty
    @State private var mentionCandidates: [FileMentionCandidate] = []
    @State private var loadedWorkspacePath: String = ""
    @State private var isLoadingWorkspaceFiles = false
    @State private var selectedMentionIndex = 0
    @State private var dismissedMentionStartOffset: Int?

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
        let cursor = composerCursorIndex(in: text, utf16Offset: composerCursorUTF16Offset)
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

    private func moveComposerCaret(toCharacterOffset offset: Int, in text: String) {
        let safeOffset = min(max(offset, 0), text.count)
        let cursorIndex = text.index(text.startIndex, offsetBy: safeOffset)
        let utf16Offset = cursorIndex.utf16Offset(in: text)
        composerCursorUTF16Offset = text.utf8.contains(UInt8(ascii: "@")) ? utf16Offset : nil
        DispatchQueue.main.async {
            guard let textView = NSApp.keyWindow?.firstResponder as? NSTextView,
                  textView.isEditable,
                  !textView.hasMarkedText() else {
                return
            }
            let maxLength = textView.textStorage?.length ?? textView.string.utf16.count
            let clamped = min(utf16Offset, maxLength)
            textView.setSelectedRange(NSRange(location: clamped, length: 0))
        }
    }

    private func selectFileMention(_ candidate: FileMentionCandidate) {
        guard let mention = currentActiveMention else { return }
        let replacement = applyingFileMention(
            candidate.relativePath,
            replacing: mention,
            in: store.composerText
        )
        store.composerText = replacement.text
        selectedMentionIndex = 0
        dismissedMentionStartOffset = nil
        isFocused.wrappedValue = true
        moveComposerCaret(toCharacterOffset: replacement.cursorOffset, in: replacement.text)
    }

    var body: some View {
        let filteredCommands = store.filteredSlashCommands
        let activeMention = currentActiveMention
        let mentionStartOffset = mentionStartOffset(for: activeMention)
        let isMentionActive = activeMention != nil && !isMentionDismissed(activeMention)
        let activeCandidates = isMentionActive ? mentionCandidates : []
        let clampedMentionIndex = activeCandidates.isEmpty
            ? 0
            : min(max(selectedMentionIndex, 0), activeCandidates.count - 1)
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
        let placeholderText: LocalizedStringKey = if !isRunning {
            "Ask anything..."
        } else if !queuedPrompts.isEmpty {
            "Press Return to steer, or type to queue..."
        } else {
            "Queue a follow-up..."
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

            if !filteredCommands.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(filteredCommands) { cmd in
                            Button {
                                store.applySlashCommand(cmd)
                                moveComposerCaret(toCharacterOffset: store.composerText.count, in: store.composerText)
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("/\(cmd.name)")
                                        .font(.body.monospaced().weight(.semibold))
                                    if !cmd.description.isEmpty {
                                        Text(cmd.description)
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .frame(maxWidth: 220, alignment: .leading)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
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
                                Text(placeholderText)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .allowsHitTesting(false)
                                    .opacity(store.composerText.isEmpty ? 1 : 0)
                            }

                            TextField("", text: $store.composerText, axis: .vertical)
                                .labelsHidden()
                                .textFieldStyle(.plain)
                                .lineLimit(1...8)
                                .focused(isFocused)
                                .accessibilityLabel(Text(placeholderText))
                                .onSubmit {
                                    if shouldShowFileMentionPicker, !activeCandidates.isEmpty {
                                        selectFileMention(activeCandidates[clampedMentionIndex])
                                    } else if canSend {
                                        store.sendCurrentPrompt()
                                    } else if isRunning, !queuedPrompts.isEmpty {
                                        store.steerNextQueuedPrompt()
                                    }
                                }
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
                        }
                    }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .onChange(of: store.composerText) { _, newText in
            if newText.isEmpty {
                composerCursorUTF16Offset = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { notification in
            guard isFocused.wrappedValue,
                  let textView = notification.object as? NSTextView,
                  textView.isEditable,
                  textView.window?.firstResponder === textView,
                  !textView.hasMarkedText() else {
                return
            }
            let range = textView.selectedRange()
            let nextOffset: Int? = (range.length == 0 && textView.string.utf8.contains(UInt8(ascii: "@")))
                ? range.location
                : nil
            if composerCursorUTF16Offset != nextOffset {
                composerCursorUTF16Offset = nextOffset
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
            installPasteMonitor()
        }
        .onDisappear {
            removePasteMonitor()
        }
    }

    private func installPasteMonitor() {
        removePasteMonitor()
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.shift, .control, .option, .command])
            guard isFocused.wrappedValue else {
                return event
            }
            if let textView = NSApp.keyWindow?.firstResponder as? NSTextView,
               textView.hasMarkedText() {
                return event
            }

            if let action = fileMentionPickerKeyAction(
                keyCode: event.keyCode,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                modifierFlags: event.modifierFlags
            ),
               let mention = currentActiveMention,
               !isMentionDismissed(mention) {
                let clampedIndex = mentionCandidates.isEmpty
                    ? nil
                    : min(max(selectedMentionIndex, 0), mentionCandidates.count - 1)
                switch (action, clampedIndex) {
                case (.dismiss, _) where !mentionCandidates.isEmpty || isLoadingWorkspaceFiles:
                    dismissedMentionStartOffset = store.composerText.distance(
                        from: store.composerText.startIndex,
                        to: mention.range.lowerBound
                    )
                    return nil
                case (.moveDown, let index?):
                    selectedMentionIndex = (index + 1) % mentionCandidates.count
                    return nil
                case (.moveUp, let index?):
                    selectedMentionIndex = (index - 1 + mentionCandidates.count) % mentionCandidates.count
                    return nil
                case (.confirm, let index?):
                    selectFileMention(mentionCandidates[index])
                    return nil
                default:
                    break
                }
            }

            if flags.isEmpty,
               event.keyCode == 48,
               store.composerText.isEmpty,
               store.composerImages.isEmpty,
               let session = store.activeSession,
               let source = HypergravityKit.replySuggestionSource(
                   in: session.timeline,
                   isRunning: session.isRunning
               ),
               case .some(.some(let suggestion)) = replySuggestionCache.cachedSuggestion(for: source) {
                store.composerText = suggestion
                moveComposerCaret(toCharacterOffset: suggestion.count, in: suggestion)
                return nil
            }

            if flags.isEmpty,
               (event.keyCode == 36 || event.keyCode == 76),
               isRunning,
               !canSend,
               !store.activeQueuedPrompts.isEmpty {
                store.steerNextQueuedPrompt()
                return nil
            }
            if flags == .command,
               event.charactersIgnoringModifiers?.lowercased() == "v",
               store.supportsImagePrompt {
                if store.pasteImagesFromPasteboard() {
                    return nil
                }
            }
            return event
        }
    }

    private func removePasteMonitor() {
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
            keyDownMonitor = nil
        }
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
    let onRemove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(images) { image in
                    ComposerImageThumbnailView(image: image) {
                        onRemove(image.id)
                    }
                }
            }
        }
    }
}

private struct ComposerImageThumbnailView: View {
    let image: ACPImageContent
    let onRemove: () -> Void
    @State private var nsImage: NSImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let nsImage {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                    )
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
        .help(image.filename ?? String(localized: "Attached Image"))
        .onAppear {
            if nsImage == nil {
                nsImage = NSImage(data: image.data)
            }
        }
    }
}

#Preview("Queued Prompts") {
    @Previewable @FocusState var isFocused: Bool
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
    @Previewable @FocusState var isFocused: Bool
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
