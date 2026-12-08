import SwiftUI

@main
struct HypergravityApp: App {
    @State private var store = HypergravityStore()

    var body: some Scene {
        WindowGroup("Hypergravity") {
            ContentView(store: store)
                .frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 1080, height: 740)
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
                Toggle("Group Tool Calls", isOn: $store.groupToolCalls)
                    .keyboardShortcut("t", modifiers: [.command, .shift])
            }
        }
    }
}
