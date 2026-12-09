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
                // 既定の本文を body より一段大きい title3 にして全体をひと回り大きくする
                .font(.title3)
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
                Toggle("Show Session Rail", isOn: $store.showSessionRail)
                    .keyboardShortcut("i", modifiers: [.command, .option])

                Toggle("Group Tool Calls", isOn: $store.groupToolCalls)
                    .keyboardShortcut("t", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView(store: store)
        }
    }
}
