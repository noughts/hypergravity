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

        try await Task.sleep(for: .milliseconds(150))

        let textField = try #require(findEditableTextField(in: hostingView))
        _ = window.makeFirstResponder(textField)
        try await Task.sleep(for: .milliseconds(50))

        let composerTextView = try #require(window.firstResponder as? NSTextView)
        composerTextView.insertText("どうかな？これはテストです。", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(50))

        composerTextView.setMarkedText(
            "はやくさいげんするといいけど",
            selectedRange: NSRange(location: 14, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        try await Task.sleep(for: .milliseconds(50))

        #expect(composerTextView.hasMarkedText())
        #expect(composerTextView.selectedRange() == NSRange(location: 28, length: 0))

        // タイムライン側の NSTextView がストリーミングで更新された状況を再現
        siblingTextView.textStorage?.setAttributedString(NSAttributedString(string: "エージェント応答チャンク1234567890"))
        try await Task.sleep(for: .milliseconds(100))

        #expect(composerTextView.hasMarkedText(), "Sibling NSTextView update committed composer marked text")
        #expect(composerTextView.markedRange() == NSRange(location: 14, length: 14))
        #expect(composerTextView.selectedRange() == NSRange(location: 28, length: 0))

        // タイムライン側の NSTextView が空になって選択位置が 0 になっても、コンポーザーの変換・キャレットは壊れない
        siblingTextView.textStorage?.setAttributedString(NSAttributedString(string: ""))
        try await Task.sleep(for: .milliseconds(100))

        #expect(composerTextView.hasMarkedText(), "Empty sibling NSTextView update committed composer marked text")
        #expect(composerTextView.markedRange() == NSRange(location: 14, length: 14))
        #expect(composerTextView.selectedRange() == NSRange(location: 28, length: 0))
    }

    @Test func composerCursorIndexConvertsUTF16OffsetsSafely() {
        let text = "あ😀@foo"
        // UTF-16: "あ"(1) + "😀"(2) + "@"(1) + "f"(1) + "o"(1) + "o"(1) = 7
        #expect(composerCursorIndex(in: text, utf16Offset: nil) == nil)
        #expect(composerCursorIndex(in: text, utf16Offset: -1) == nil)
        #expect(composerCursorIndex(in: text, utf16Offset: 8) == nil)
        #expect(composerCursorIndex(in: text, utf16Offset: 0) == text.startIndex)
        #expect(composerCursorIndex(in: text, utf16Offset: 7) == text.endIndex)
        // サロゲートペアの途中（オフセット 2）は文字境界ではないため nil
        #expect(composerCursorIndex(in: text, utf16Offset: 2) == nil)
        let atIndex = composerCursorIndex(in: text, utf16Offset: 3)
        #expect(atIndex.map { text[$0] } == "@")
    }
}

private struct IMEReproHostView: View {
    @Bindable var store: HypergravityStore
    let siblingTextView: NSTextView
    @FocusState private var isFocused: Bool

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
private func findEditableTextField(in view: NSView) -> NSTextField? {
    if let textField = view as? NSTextField, textField.isEditable {
        return textField
    }
    for subview in view.subviews {
        if let found = findEditableTextField(in: subview) {
            return found
        }
    }
    return nil
}
