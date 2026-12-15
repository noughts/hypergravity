import AppKit
import Foundation
import Observation
import os
import SwiftUI
import Testing
@testable import HypergravityKit

@Suite("ComposerObservationTests")
struct ComposerObservationTests {
    @MainActor
    @Test func contentViewBodyDoesNotTrackComposerText() {
        let defaults = UserDefaults(suiteName: "HypergravityObsTest.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        let sessionId = "obs-session-1"

        store.connectionState = .ready(
            serverName: "Antigravity ACP Server",
            serverVersion: "1.5.27",
            promptCapabilities: ACPPromptCapabilities(image: true)
        )
        store.loadedSessions[sessionId] = SessionState(
            sessionId: sessionId,
            cwd: "/tmp/obs-workspace",
            title: "Observation Test",
            updatedAt: "2026-12-10T04:00:00Z"
        )
        store.activeSessionId = sessionId

        let view = ContentView(store: store)
        let invalidated = OSAllocatedUnfairLock(initialState: false)

        withObservationTracking {
            _ = view.body
        } onChange: {
            invalidated.withLock { $0 = true }
        }

        store.composerText = "hello"
        #expect(!invalidated.withLock { $0 })
    }

    @MainActor
    @Test func filteredSlashCommandsDoesNotTrackLoadedSessionsForNormalText() {
        let defaults = UserDefaults(suiteName: "HypergravityObsTest.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        let sessionId = "obs-session-2"

        store.loadedSessions[sessionId] = SessionState(
            sessionId: sessionId,
            cwd: "/tmp/obs-workspace",
            title: "Slash Command Test",
            updatedAt: "2026-12-10T04:00:00Z",
            availableCommands: [
                ACPSlashCommand(name: "compact", description: "Compact conversation")
            ]
        )
        store.activeSessionId = sessionId
        store.composerText = "normal prompt"

        let invalidated = OSAllocatedUnfairLock(initialState: false)
        let commands = withObservationTracking {
            store.filteredSlashCommands
        } onChange: {
            invalidated.withLock { $0 = true }
        }

        #expect(commands.isEmpty)
        store.loadedSessions[sessionId] = SessionState(
            sessionId: sessionId,
            cwd: "/tmp/obs-workspace",
            title: "Slash Command Test",
            updatedAt: "2026-12-10T04:00:00Z",
            timeline: [.agentMessage(id: "a1", text: "streaming chunk")],
            availableCommands: [
                ACPSlashCommand(name: "compact", description: "Compact conversation")
            ]
        )
        #expect(!invalidated.withLock { $0 })

        store.composerText = "/com"
        #expect(store.filteredSlashCommands.map(\.name) == ["compact"])
    }

    @Test func composerReturnKeyActionRespectsSendKeyBehavior() {
        // デフォルト（Return で送信）
        #expect(composerReturnKeyAction(modifierFlags: [], behavior: .returnKey) == .submit)
        #expect(composerReturnKeyAction(modifierFlags: [.numericPad], behavior: .returnKey) == .submit)
        #expect(composerReturnKeyAction(modifierFlags: [.command], behavior: .returnKey) == .submit)
        #expect(composerReturnKeyAction(modifierFlags: [.shift], behavior: .returnKey) == .insertNewline)
        #expect(composerReturnKeyAction(modifierFlags: [.option], behavior: .returnKey) == .insertNewline)
        #expect(composerReturnKeyAction(modifierFlags: [.control], behavior: .returnKey) == .insertNewline)
        #expect(composerReturnKeyAction(modifierFlags: [.command, .shift], behavior: .returnKey) == .insertNewline)

        // Command + Return で送信
        #expect(composerReturnKeyAction(modifierFlags: [], behavior: .commandReturn) == .insertNewline)
        #expect(composerReturnKeyAction(modifierFlags: [.numericPad], behavior: .commandReturn) == .insertNewline)
        #expect(composerReturnKeyAction(modifierFlags: [.shift], behavior: .commandReturn) == .insertNewline)
        #expect(composerReturnKeyAction(modifierFlags: [.option], behavior: .commandReturn) == .insertNewline)
        #expect(composerReturnKeyAction(modifierFlags: [.control], behavior: .commandReturn) == .insertNewline)
        #expect(composerReturnKeyAction(modifierFlags: [.command], behavior: .commandReturn) == .submit)
        #expect(composerReturnKeyAction(modifierFlags: [.command, .numericPad], behavior: .commandReturn) == .submit)
        #expect(composerReturnKeyAction(modifierFlags: [.command, .shift], behavior: .commandReturn) == .insertNewline)
    }

    @Test func shouldCancelActiveTurnOnKeyDownOnlyMatchesPlainEscapeWhileRunning() {
        func canCancel(
            keyCode: UInt16 = 53,
            modifierFlags: NSEvent.ModifierFlags = [],
            isRepeat: Bool = false,
            isRunning: Bool = true,
            hasMarkedText: Bool = false,
            isTerminalFocused: Bool = false,
            hasBlockingModalOrPopover: Bool = false
        ) -> Bool {
            shouldCancelActiveTurnOnKeyDown(
                keyCode: keyCode,
                modifierFlags: modifierFlags,
                isRepeat: isRepeat,
                isRunning: isRunning,
                hasMarkedText: hasMarkedText,
                isTerminalFocused: isTerminalFocused,
                hasBlockingModalOrPopover: hasBlockingModalOrPopover
            )
        }

        #expect(canCancel())
        #expect(canCancel(modifierFlags: [.function]))

        // 推論中でないとき・キーリピート・IME 変換中・ターミナルフォーカス中・モーダル/ポップオーバー表示中は反応しない
        #expect(!canCancel(isRunning: false))
        #expect(!canCancel(isRepeat: true))
        #expect(!canCancel(hasMarkedText: true))
        #expect(!canCancel(isTerminalFocused: true))
        #expect(!canCancel(hasBlockingModalOrPopover: true))

        // 修飾キー付きや Escape 以外のキーには反応しない
        for modifier: NSEvent.ModifierFlags in [.shift, .control, .option, .command] {
            #expect(!canCancel(modifierFlags: modifier))
        }
        #expect(!canCancel(keyCode: 36))
    }

    @MainActor
    @Test func sendKeyBehaviorPersistsToUserDefaults() {
        let suiteName = "HypergravitySendKeyTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        #expect(store.sendKeyBehavior == .returnKey)

        store.sendKeyBehavior = .commandReturn
        let reloaded = HypergravityStore(userDefaults: defaults)
        #expect(reloaded.sendKeyBehavior == .commandReturn)

        reloaded.sendKeyBehavior = .returnKey
        let reloadedAgain = HypergravityStore(userDefaults: defaults)
        #expect(reloadedAgain.sendKeyBehavior == .returnKey)
    }

    @Test func composerTextViewHeightClampsBetweenMinAndMaxLines() {
        #expect(composerTextViewHeight(usedHeight: 0, lineHeight: 20, minLines: 1, maxLines: 8) == 20)
        #expect(composerTextViewHeight(usedHeight: 12.2, lineHeight: 20, minLines: 1, maxLines: 8) == 20)
        #expect(composerTextViewHeight(usedHeight: 60.4, lineHeight: 20, minLines: 1, maxLines: 8) == 61)
        #expect(composerTextViewHeight(usedHeight: 240, lineHeight: 20, minLines: 1, maxLines: 8) == 160)
    }

    @Test func composerSelectionRoundTripsUTF16RangesIncludingEmoji() {
        let text = "こんにちは🚀世界"
        let rocketEndUTF16 = (text as NSString).range(of: "世界").location
        let range = NSRange(location: rocketEndUTF16, length: 2)

        let selection = composerTextSelection(from: range, in: text)
        #expect(selection != nil)
        #expect(composerNSRange(from: selection, in: text) == range)

        #expect(composerTextSelection(from: NSRange(location: NSNotFound, length: 0), in: text) == nil)
        #expect(composerTextSelection(from: NSRange(location: 999, length: 1), in: text) == nil)
        #expect(composerNSRange(from: nil, in: text) == nil)
    }

    @Test func composerNSRangeHandlesStaleAndCrossEncodingSelectionsWithoutCrashing() {
        // 送信直後など: text が空になった瞬間に、直前の非空文字列由来の selection が残っているケース
        let previousText = "こんにちは世界"
        let staleEndSelection = TextSelection(insertionPoint: previousText.endIndex)
        #expect(composerNSRange(from: staleEndSelection, in: "") == nil)

        // 古い長い文字列（UTF-16 bridged NSString）の selection が短い文字列へ渡されるケース
        let olderNSText = NSString(string: "あいうえおかきくけこ") as String
        let staleNSSelection = TextSelection(insertionPoint: olderNSText.endIndex)
        #expect(composerNSRange(from: staleNSSelection, in: "") == nil)
        #expect(composerNSRange(from: staleNSSelection, in: "あいう") == nil)
        #expect(composerNSRange(from: staleNSSelection, in: NSString(string: "あいう") as String) == nil)

        // ネイティブ UTF-8 文字列由来の selection（返信サジェスト・ファイルメンション挿入等）を
        // NSTextView.string（UTF-16 bridged NSString）へ適用するケース
        let nativeJP = "こんにちは🚀世界"
        let bridgedJP = NSString(string: nativeJP) as String
        let nativeEndSelection = TextSelection(insertionPoint: nativeJP.endIndex)
        #expect(
            composerNSRange(from: nativeEndSelection, in: bridgedJP)
                == NSRange(location: bridgedJP.utf16.count, length: 0)
        )

        let nativeRangeStart = nativeJP.index(nativeJP.startIndex, offsetBy: 5) // "🚀" の先頭
        let nativeRangeSelection = TextSelection(range: nativeRangeStart..<nativeJP.endIndex)
        let expectedRange = (nativeJP as NSString).range(of: "🚀世界")
        #expect(composerNSRange(from: nativeRangeSelection, in: bridgedJP) == expectedRange)

        // 逆方向: UTF-16 bridged NSString 由来の selection をネイティブ UTF-8 文字列へ適用するケース
        let bridgedRange = Range(expectedRange, in: bridgedJP)!
        let bridgedSelection = TextSelection(range: bridgedRange)
        #expect(composerNSRange(from: bridgedSelection, in: nativeJP) == expectedRange)
    }

    @MainActor
    @Test func composerAreaViewClearingTextAfterSelectionDoesNotCrash() throws {
        struct HostWrapper: View {
            @Bindable var store: HypergravityStore
            @State var isFocused = false

            var body: some View {
                ComposerAreaView(
                    store: store,
                    workspacePath: "/tmp/test-workspace",
                    isRunning: false,
                    errorMessage: nil,
                    replySuggestionSource: nil,
                    isFocused: $isFocused
                )
                .font(.title2)
                .frame(width: 680)
            }
        }

        let defaults = UserDefaults(suiteName: "HypergravityComposerClear.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        store.connectionState = .ready(
            serverName: "Antigravity ACP Server",
            serverVersion: "1.5.27",
            promptCapabilities: ACPPromptCapabilities(image: true)
        )
        store.composerText = "こんにちは🚀世界"

        let hosting = NSHostingView(rootView: HostWrapper(store: store))
        hosting.frame = NSRect(origin: .zero, size: CGSize(width: 680, height: 120))
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()

        func findTextView(in view: NSView) -> NSTextView? {
            if let tv = view as? NSTextView { return tv }
            for sub in view.subviews {
                if let found = findTextView(in: sub) { return found }
            }
            return nil
        }

        let textView = try #require(findTextView(in: hosting))
        // ユーザーがテキスト末尾にキャレットを動かして選択状態を更新した状況を再現
        let endRange = NSRange(location: (textView.string as NSString).length, length: 0)
        textView.setSelectedRange(endRange)
        NotificationCenter.default.post(
            name: NSTextView.didChangeSelectionNotification,
            object: textView
        )

        // プロンプト送信時と同様に store.composerText を空にして即時再レイアウトしてもクラッシュしないこと
        store.composerText = ""
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        #expect(textView.string == "")
    }

    @MainActor
    @Test func composerAreaViewUsesTextKit1AndFillsAvailableWidth() throws {
        struct HostWrapper: View {
            @Bindable var store: HypergravityStore
            @State var isFocused = false

            var body: some View {
                VStack(spacing: 12) {
                    TimelineItemView(
                        item: .agentThought(
                            id: "t1",
                            text: """
                            **パフォーマンスと視覚品質の測定**

                            リリースビルドを準備し、二段階評価を実施しています。まず、空白行やレイアウトの欠陥がゼロであることを視覚的に確認するために、複数のスクロールスクリーンショットを撮ります。同時に、xctrace を利用してパフォーマンス指標をプロファイルし、現実的なユーザー操作条件下でスムーズなレンダリングを実現します。
                            """,
                            timestamp: Date()
                        ),
                        thoughtTranslationStrategy: .highFidelity
                    )
                    .padding(.horizontal, 16)

                    ComposerAreaView(
                        store: store,
                        workspacePath: "/tmp/test-workspace",
                        isRunning: false,
                        errorMessage: nil,
                        replySuggestionSource: nil,
                        isFocused: $isFocused
                    )
                }
                .font(.title2)
                .frame(width: 820)
                .padding(.vertical, 12)
                .background(Color(white: 0.12))
                .preferredColorScheme(.dark)
            }
        }

        let defaults = UserDefaults(suiteName: "HypergravityComposerLayout.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        store.connectionState = .ready(
            serverName: "Antigravity ACP Server",
            serverVersion: "1.5.27",
            promptCapabilities: ACPPromptCapabilities(image: true)
        )
        store.composerText = "これ、なんでこんな中途半端な場所で改行してるんだろう？プロンプトのテキスト入力ボックスでも同様に、まだ右に隙間があるのに改行するケースがある気がする。原因わかる？問題再現して修正してください。"

        let hosting = NSHostingView(rootView: HostWrapper(store: store))
        let fitting = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: CGSize(width: 820, height: max(fitting.height, 260)))
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()

        func collectTextViews(in view: NSView) -> [NSTextView] {
            var result: [NSTextView] = []
            if let tv = view as? NSTextView {
                result.append(tv)
            }
            for sub in view.subviews {
                result.append(contentsOf: collectTextViews(in: sub))
            }
            return result
        }

        // macOS 27 ではインラインコードを含まない ThoughtBlockView は SwiftUI.Text で描画され、
        // NSTextView は ComposerAreaView の 1 つだけになる
        let textViews = collectTextViews(in: hosting)
        #expect(textViews.count == 1)

        for tv in textViews {
            let layoutManager = try #require(tv.layoutManager)
            let textContainer = try #require(tv.textContainer)
            layoutManager.ensureLayout(for: textContainer)
            let containerWidth = textContainer.containerSize.width
            #expect(containerWidth > 500)

            var lineWidths: [CGFloat] = []
            layoutManager.enumerateLineFragments(
                forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)
            ) { _, usedRect, _, _, _ in
                if usedRect.width > 1 {
                    lineWidths.append(usedRect.width)
                }
            }
            // 複数行段落の非最終行が右端付近（85% 以上）まで埋まっていること
            let maxLineWidth = try #require(lineWidths.max())
            #expect(maxLineWidth > containerWidth * 0.85)
        }
    }

    @MainActor
    @Test func updatingSiblingNSTextViewPreservesComposerMarkedTextAndCaret() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let defaults = UserDefaults(suiteName: "HypergravityIMETest.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        store.connectionState = .ready(
            serverName: "Antigravity ACP Server",
            serverVersion: "1.5.27",
            promptCapabilities: ACPPromptCapabilities(image: true)
        )

        let siblingTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        siblingTextView.isEditable = false
        siblingTextView.isSelectable = true
        siblingTextView.textStorage?.setAttributedString(NSAttributedString(string: "初期テキスト"))

        let rootView = IMEReproHostView(store: store, siblingTextView: siblingTextView)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(x: 0, y: 0, width: 680, height: 320)

        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.orderBack(nil)
        window.layoutIfNeeded()
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        let composerTextView = try #require(await waitForValue(timeout: .milliseconds(500)) {
            window.layoutIfNeeded()
            return findEditableTextView(in: hostingView)
        })
        _ = window.makeFirstResponder(composerTextView)
        try await Task.sleep(for: .milliseconds(20))

        composerTextView.insertText("どうかな？これはテストです。", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(20))

        composerTextView.setMarkedText(
            "はやくさいげんするといいけど",
            selectedRange: NSRange(location: 14, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        try await Task.sleep(for: .milliseconds(20))

        #expect(composerTextView.hasMarkedText())
        #expect(composerTextView.selectedRange() == NSRange(location: 28, length: 0))

        // タイムライン側の NSTextView がストリーミングで更新された状況を再現
        siblingTextView.textStorage?.setAttributedString(NSAttributedString(string: "エージェント応答チャンク1234567890"))
        try await Task.sleep(for: .milliseconds(40))

        #expect(composerTextView.hasMarkedText(), "Sibling NSTextView update committed composer marked text")
        #expect(composerTextView.markedRange() == NSRange(location: 14, length: 14))
        #expect(composerTextView.selectedRange() == NSRange(location: 28, length: 0))

        // タイムライン側の NSTextView が空になって選択位置が 0 になっても、コンポーザーの変換・キャレットは壊れない
        siblingTextView.textStorage?.setAttributedString(NSAttributedString(string: ""))
        try await Task.sleep(for: .milliseconds(40))

        #expect(composerTextView.hasMarkedText(), "Empty sibling NSTextView update committed composer marked text")
        #expect(composerTextView.markedRange() == NSRange(location: 14, length: 14))
        #expect(composerTextView.selectedRange() == NSRange(location: 28, length: 0))
    }

    @MainActor
    @Test func pasteboardMayContainImageDetectsImageTypesAndRejectsPlainTextAndRTF() throws {
        let pngData = try makeSamplePNGData()

        let pngPasteboard = NSPasteboard.withUniqueName()
        defer { pngPasteboard.releaseGlobally() }
        pngPasteboard.setData(pngData, forType: .png)
        #expect(pasteboardMayContainImage(pngPasteboard))

        let tiffOnlyPasteboard = NSPasteboard.withUniqueName()
        defer { tiffOnlyPasteboard.releaseGlobally() }
        tiffOnlyPasteboard.setData(Data([0x49, 0x49]), forType: .tiff)
        #expect(pasteboardMayContainImage(tiffOnlyPasteboard))

        let rtfWithTiffPasteboard = NSPasteboard.withUniqueName()
        defer { rtfWithTiffPasteboard.releaseGlobally() }
        rtfWithTiffPasteboard.setData(Data([0x49, 0x49]), forType: .tiff)
        rtfWithTiffPasteboard.setString("{\\rtf1 hello}", forType: .rtf)
        #expect(!pasteboardMayContainImage(rtfWithTiffPasteboard))

        let textPasteboard = NSPasteboard.withUniqueName()
        defer { textPasteboard.releaseGlobally() }
        textPasteboard.setString("plain text", forType: .string)
        #expect(!pasteboardMayContainImage(textPasteboard))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HypergravityPasteboardTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let imageURL = tempDir.appendingPathComponent("sample.png")
        try pngData.write(to: imageURL)
        let imageFilePasteboard = NSPasteboard.withUniqueName()
        defer { imageFilePasteboard.releaseGlobally() }
        imageFilePasteboard.writeObjects([imageURL as NSURL])
        #expect(pasteboardMayContainImage(imageFilePasteboard))

        let textURL = tempDir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: textURL)
        let textFilePasteboard = NSPasteboard.withUniqueName()
        defer { textFilePasteboard.releaseGlobally() }
        textFilePasteboard.writeObjects([textURL as NSURL])
        #expect(!pasteboardMayContainImage(textFilePasteboard))
    }

    @MainActor
    @Test func composerTextViewPastesImagesAndValidatesPasteMenuItem() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let pngData = try makeSamplePNGData()
        pasteboard.setData(pngData, forType: .png)

        let hosted = try makeHostedComposer(pasteboard: pasteboard)
        let pasteMenuItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")

        // 画像のみのクリップボードでも「編集 > ペースト」が有効になり、paste(_:) で画像が添付される
        #expect(hosted.textView.validateUserInterfaceItem(pasteMenuItem))
        hosted.textView.paste(nil)
        #expect(hosted.store.composerImages.count == 1)
        #expect(hosted.store.composerImages.first?.mimeType == "image/png")
        #expect(hosted.store.composerText.isEmpty)

        // 画像非対応のエージェントではメニューも無効になり、ペーストしても添付されない
        hosted.store.connectionState = .ready(
            serverName: "Antigravity ACP Server",
            serverVersion: "1.5.27",
            promptCapabilities: ACPPromptCapabilities(image: false)
        )
        #expect(!hosted.textView.validateUserInterfaceItem(pasteMenuItem))
        hosted.textView.paste(nil)
        #expect(hosted.store.composerImages.count == 1)
    }

    @MainActor
    @Test func composerAreaViewSynchronizesFocusBindingWithFirstResponder() async throws {
        let hosted = try makeHostedComposer()
        #expect(!hosted.focusBox.isFocused)

        // 入力欄が firstResponder になると isFocused が true に同期される
        #expect(hosted.window.makeFirstResponder(hosted.textView))
        await Task.yield()
        try await Task.sleep(for: .milliseconds(30))
        #expect(hosted.focusBox.isFocused)

        // フォーカスが外れると isFocused が false に同期される
        #expect(hosted.window.makeFirstResponder(nil))
        await Task.yield()
        try await Task.sleep(for: .milliseconds(30))
        #expect(!hosted.focusBox.isFocused)

        // 外部から isFocused = true を設定すると firstResponder が入力欄に戻る
        hosted.focusBox.isFocused = true
        hosted.window.layoutIfNeeded()
        hosted.hosting.layoutSubtreeIfNeeded()
        await Task.yield()
        try await Task.sleep(for: .milliseconds(30))
        #expect(hosted.window.firstResponder === hosted.textView)
    }

    @MainActor
    @Test func composerTextViewDoesNotMutateSelectionDuringInitialLayout() throws {
        for initialText in ["", "existing draft"] {
            var selectionSetCount = 0

            let view = ComposerTextView(
                text: .constant(initialText),
                selection: Binding(get: { nil }, set: { _ in selectionSetCount += 1 }),
                isFocused: .constant(false),
                accessibilityLabel: "Prompt",
                minLines: 1,
                maxLines: 8,
                sendKeyBehavior: .returnKey,
                canPasteImages: { false },
                onPasteImages: { false },
                onWindowChange: { _ in },
                onSubmit: {}
            )
            .frame(width: 480)

            let hostingView = NSHostingView(rootView: view)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 120),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.contentView = hostingView
            window.layoutIfNeeded()
            hostingView.layoutSubtreeIfNeeded()

            let textView = try #require(findEditableTextView(in: hostingView))
            #expect(textView.string == initialText)
            #expect(selectionSetCount == 0)
        }
    }

    @MainActor
    @Test func composerDraftIsIsolatedBetweenNewSessionAndExistingSessions() {
        let defaults = UserDefaults(suiteName: "HypergravityDraftIsolation.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        store.connectionState = .ready(
            serverName: "Antigravity ACP Server",
            serverVersion: "1.5.27",
            promptCapabilities: ACPPromptCapabilities(image: true)
        )
        let newImage = ACPImageContent(id: "img-new", data: Data([1, 2, 3]), mimeType: "image/png", filename: "new.png")
        let sessionAImage = ACPImageContent(id: "img-a", data: Data([4, 5, 6]), mimeType: "image/png", filename: "a.png")

        // 新規セッション画面で入力
        store.activeSessionId = nil
        store.composerText = "Draft for new session"
        store.addComposerImages([newImage])

        // 既存セッション A へ切り替え → 新規セッションの入力は持ち越されない
        store.activeSessionId = "session-a"
        #expect(store.composerText.isEmpty)
        #expect(store.composerImages.isEmpty)

        // セッション A で入力
        store.composerText = "Draft for session A"
        store.addComposerImages([sessionAImage])

        // 既存セッション B へ切り替え → セッション A の入力は持ち越されない
        store.activeSessionId = "session-b"
        #expect(store.composerText.isEmpty)
        #expect(store.composerImages.isEmpty)

        // セッション A に戻る → セッション A の入力が復元される
        store.activeSessionId = "session-a"
        #expect(store.composerText == "Draft for session A")
        #expect(store.composerImages == [sessionAImage])

        // 新規セッション画面に戻る → 新規セッション画面の入力が復元される
        store.startNewSessionDraft()
        #expect(store.activeSessionId == nil)
        #expect(store.composerText == "Draft for new session")
        #expect(store.composerImages == [newImage])

        // 空に戻すと辞書から削除される
        store.composerText = ""
        store.removeComposerImage(id: newImage.id)
        #expect(store.composerDrafts[.newSession] == nil)
    }

    @MainActor
    @Test func archivingSessionClearsOnlyArchivedSessionDraft() async {
        let defaults = UserDefaults(suiteName: "HypergravityDraftArchive.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        let summaryA = ACPSessionSummary(sessionId: "session-a", cwd: "/tmp/a", title: "A", updatedAt: nil)
        let summaryB = ACPSessionSummary(sessionId: "session-b", cwd: "/tmp/b", title: "B", updatedAt: nil)
        store.sessions = [summaryA, summaryB]

        store.activeSessionId = nil
        store.composerText = "New session draft"

        store.activeSessionId = "session-a"
        store.composerText = "Session A draft"

        store.activeSessionId = "session-b"
        store.composerText = "Session B draft"

        store.activeSessionId = "session-a"
        await store.archiveSession(summaryA)

        // アーカイブ後は新規セッション画面へ戻り、新規セッションのドラフトが復元される
        #expect(store.activeSessionId == nil)
        #expect(store.composerText == "New session draft")
        // アーカイブしたセッションのドラフトだけ削除され、他セッションのドラフトは残る
        #expect(store.composerDrafts[.session("session-a")] == nil)
        #expect(store.composerDrafts[.session("session-b")]?.text == "Session B draft")
    }

    @MainActor
    @Test func switchingSessionUpdatesRenderedComposerTextView() throws {
        let defaults = UserDefaults(suiteName: "HypergravityDraftSwitchView.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        store.connectionState = .ready(
            serverName: "Antigravity ACP Server",
            serverVersion: "1.5.27",
            promptCapabilities: ACPPromptCapabilities(image: true)
        )
        store.loadedSessions["session-a"] = SessionState(
            sessionId: "session-a",
            cwd: "/tmp/a",
            title: "Session A"
        )
        store.loadedSessions["session-b"] = SessionState(
            sessionId: "session-b",
            cwd: "/tmp/b",
            title: "Session B"
        )

        let hosting = NSHostingView(rootView: SessionSwitchingComposerHostView(store: store))
        hosting.frame = NSRect(origin: .zero, size: CGSize(width: 680, height: 140))
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting

        func currentTextView() throws -> NSTextView {
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            return try #require(findEditableTextView(in: hosting))
        }

        // 新規セッション画面で文字を入力
        let newSessionTextView = try currentTextView()
        newSessionTextView.string = "Hello from new session"
        newSessionTextView.didChangeText()
        #expect(store.composerDrafts[.newSession]?.text == "Hello from new session")

        // セッション A へ切り替え
        store.activeSessionId = "session-a"
        let sessionATextView = try currentTextView()
        #expect(sessionATextView.string.isEmpty)
        sessionATextView.string = "Hello from A"
        sessionATextView.didChangeText()
        #expect(store.composerDrafts[.session("session-a")]?.text == "Hello from A")

        // セッション B へ切り替え
        store.activeSessionId = "session-b"
        let sessionBTextView = try currentTextView()
        #expect(sessionBTextView.string.isEmpty)

        // セッション A へ戻る
        store.activeSessionId = "session-a"
        let restoredATextView = try currentTextView()
        #expect(restoredATextView.string == "Hello from A")

        // 新規セッション画面へ戻る
        store.startNewSessionDraft()
        let restoredNewTextView = try currentTextView()
        #expect(restoredNewTextView.string == "Hello from new session")
    }
}

@MainActor
private func makeHostedComposer(
    pasteboard: NSPasteboard = .general
) throws -> (
    store: HypergravityStore,
    focusBox: FocusBox,
    window: NSWindow,
    hosting: NSHostingView<FocusTrackingHostView>,
    textView: NSTextView
) {
    let defaults = UserDefaults(suiteName: "HypergravityComposerHost.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.27",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )

    let focusBox = FocusBox()
    let hosting = NSHostingView(rootView: FocusTrackingHostView(store: store, pasteboard: pasteboard, focusBox: focusBox))
    hosting.frame = NSRect(origin: .zero, size: CGSize(width: 680, height: 140))
    let window = NSWindow(
        contentRect: hosting.frame,
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    window.contentView = hosting
    window.layoutIfNeeded()
    hosting.layoutSubtreeIfNeeded()

    let textView = try #require(findEditableTextView(in: hosting))
    return (store, focusBox, window, hosting, textView)
}

@MainActor
@Observable
private final class FocusBox {
    var isFocused = false
}

private struct SessionSwitchingComposerHostView: View {
    @Bindable var store: HypergravityStore
    @State private var isFocused = false

    var body: some View {
        Group {
            if let session = store.activeSession {
                ComposerAreaView(
                    store: store,
                    workspacePath: session.cwd,
                    isRunning: session.isRunning,
                    errorMessage: nil,
                    replySuggestionSource: nil,
                    isFocused: $isFocused
                )
                .id(session.sessionId)
            } else {
                ComposerAreaView(
                    store: store,
                    workspacePath: store.selectedWorkspacePath,
                    isRunning: false,
                    errorMessage: nil,
                    replySuggestionSource: nil,
                    isFocused: $isFocused
                )
            }
        }
        .font(.title2)
        .frame(width: 680)
    }
}

private struct FocusTrackingHostView: View {
    @Bindable var store: HypergravityStore
    let pasteboard: NSPasteboard
    @Bindable var focusBox: FocusBox

    var body: some View {
        ComposerAreaView(
            store: store,
            workspacePath: "/tmp/paste-workspace",
            isRunning: false,
            errorMessage: nil,
            replySuggestionSource: nil,
            pasteboard: pasteboard,
            isFocused: $focusBox.isFocused
        )
        .font(.title2)
        .frame(width: 680)
    }
}

private func makeSamplePNGData() throws -> Data {
    let rep = try #require(
        NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 2,
            pixelsHigh: 2,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
    )
    return try #require(rep.representation(using: .png, properties: [:]))
}

private struct IMEReproHostView: View {
    @Bindable var store: HypergravityStore
    let siblingTextView: NSTextView
    @State private var isFocused = false

    var body: some View {
        VStack(spacing: 0) {
            SiblingTextViewBox(textView: siblingTextView)
                .frame(height: 120)
            ComposerAreaView(
                store: store,
                workspacePath: "/tmp/ime-workspace",
                isRunning: true,
                errorMessage: nil,
                replySuggestionSource: nil,
                isFocused: $isFocused
            )
        }
    }
}

private struct SiblingTextViewBox: NSViewRepresentable {
    let textView: NSTextView
    func makeNSView(context: Context) -> NSTextView { textView }
    func updateNSView(_ nsView: NSTextView, context: Context) {}
}

@MainActor
private func findEditableTextView(in view: NSView) -> NSTextView? {
    if let textView = view as? NSTextView, textView.isEditable {
        return textView
    }
    for subview in view.subviews {
        if let found = findEditableTextView(in: subview) {
            return found
        }
    }
    return nil
}
