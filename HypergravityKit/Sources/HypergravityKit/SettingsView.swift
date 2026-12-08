import SwiftUI

struct SettingsView: View {
    @Bindable var store: HypergravityStore

    var body: some View {
        Form {
            GlobalRulesSection()

            Section {
                Toggle(isOn: $store.skipPermissionPrompts) {
                    Text("Skip Permission Prompts")
                }
                .disabled(store.hasRunningTurn)

                Text("Restart agy with --dangerously-skip-permissions to auto-approve all tool calls")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if store.hasRunningTurn {
                    Text("Cannot be changed while a turn is running")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Permissions")
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// `~/.gemini/GEMINI.md` を直接編集する。Source of Truth はファイルで、ここでは編集中の下書きだけを持つ。
private struct GlobalRulesSection: View {
    private static let fileURL = globalRulesFileURL()
    @State private var savedText = ""
    @State private var draft = ""
    @State private var errorMessage: String?

    private var hasChanges: Bool { draft != savedText }

    var body: some View {
        Section {
            Text("Instructions agy follows in every session, saved to \(abbreviateHomePath(Self.fileURL.path))")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextEditor(text: $draft)
                .font(.system(.body, design: .monospaced))
                .frame(height: 180)

            HStack {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Spacer()
                Group {
                    Button("Discard") { draft = savedText }
                    Button("Save Changes", action: save)
                        .keyboardShortcut("s", modifiers: .command)
                }
                .disabled(!hasChanges)
            }
        } header: {
            Text("Global Rules")
        }
        .onAppear(perform: load)
    }

    /// 設定ウインドウを開き直すたびに読み直す。ただし未保存の下書きは消さない。
    private func load() {
        guard !hasChanges else { return }
        do {
            savedText = try loadGlobalRules(at: Self.fileURL)
            draft = savedText
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save() {
        do {
            try saveGlobalRules(draft, to: Self.fileURL)
            savedText = draft
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
