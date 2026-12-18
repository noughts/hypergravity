import AppKit
import SwiftUI

struct SessionNavigationAction: Equatable {
    private let ownerId: ObjectIdentifier
    private let handler: @MainActor (SessionNavigationDirection) -> Void

    init(owner: AnyObject, handler: @escaping @MainActor (SessionNavigationDirection) -> Void) {
        self.ownerId = ObjectIdentifier(owner)
        self.handler = handler
    }

    @MainActor
    func callAsFunction(_ direction: SessionNavigationDirection) {
        handler(direction)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.ownerId == rhs.ownerId
    }
}

extension FocusedValues {
    @Entry var navigateSessions: SessionNavigationAction?
}

public struct HypergravityScene: Scene {
    private static let buildWorktreeName = detectBuildWorktreeName()

    @State private var store = HypergravityStore()

    public init() {
        NSWindow.allowsAutomaticWindowTabbing = false
        if Self.buildWorktreeName != nil {
            DispatchQueue.main.async {
                guard NSApplication.shared.dockTile.badgeLabel != "DEV" else { return }
                NSApplication.shared.dockTile.badgeLabel = "DEV"
                NSApplication.shared.dockTile.display()
            }
        }
    }

    public var body: some Scene {
        WindowGroup("Hypergravity") {
            ContentView(store: store, buildWorktreeName: Self.buildWorktreeName)
                // macOS では Dynamic Type のサイズ変更が効かないため、
                // 既定のフォントを一段階大きい title2 にしてカスタムビュー全体をひと回り大きくする
                .font(.title2)
                .frame(minWidth: 760, minHeight: 520)
                .onOpenURL { url in
                    store.handleIncomingURL(url)
                }
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
        .handlesExternalEvents(matching: ["*"])
        .defaultSize(width: 1200, height: 740)
        .commands {
            HypergravityCommands(store: store)
        }

        Settings {
            SettingsView(store: store)
        }
    }
}

private struct HypergravityCommands: Commands {
    @Bindable var store: HypergravityStore
    @FocusedValue(\.navigateSessions) private var navigateSessions

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session") {
                store.startNewSessionDraft()
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("Open Workspace Folder...") {
                store.chooseWorkspaceFolder()
            }
            .keyboardShortcut("o", modifiers: .command)
        }

        CommandGroup(after: .sidebar) {
            Toggle("Show Thinking Log", isOn: $store.showThoughts)
                .keyboardShortcut("t", modifiers: [.command, .shift])

            Toggle("Show File Diffs", isOn: $store.showFileDiffs)
                .keyboardShortcut("d", modifiers: [.command, .shift])

            Divider()

            Button("Previous Session") {
                navigateSessions?(.previous)
            }
            .keyboardShortcut(.upArrow, modifiers: .option)
            .disabled(navigateSessions == nil)

            Button("Next Session") {
                navigateSessions?(.next)
            }
            .keyboardShortcut(.downArrow, modifiers: .option)
            .disabled(navigateSessions == nil)
        }
    }
}
