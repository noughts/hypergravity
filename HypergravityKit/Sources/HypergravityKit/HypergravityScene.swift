import AppKit
import SwiftUI

public struct HypergravityScene: Scene {
    @State private var store = HypergravityStore()

    public init() {
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    public var body: some Scene {
        WindowGroup("Hypergravity") {
            ContentView(store: store)
                // macOS では Dynamic Type のサイズ変更が効かないため、
                // 既定のフォントを一段階大きい title2 にしてカスタムビュー全体をひと回り大きくする
                .font(.title2)
                .frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 1200, height: 740)
        .commands {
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
                Toggle("Group Conversations by Project", isOn: $store.groupSessionsByProject)
                Toggle("Collapse Tool Calls", isOn: $store.groupToolCalls)
                    .keyboardShortcut("t", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView(store: store)
        }
    }
}
