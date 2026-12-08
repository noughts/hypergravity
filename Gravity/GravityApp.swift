import SwiftUI

@main
struct GravityApp: App {
    @State private var store = GravityStore()

    var body: some Scene {
        WindowGroup("Short Shift") {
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
        }
    }
}
