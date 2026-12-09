import SwiftUI

struct SettingsView: View {
    @Bindable var store: HypergravityStore

    var body: some View {
        Form {
            GlobalRulesSection()

            Section {
                Picker("Default Model", selection: $store.defaultModel) {
                    Text("Agent Default").tag(String?.none)
                    if let modelOption = store.availableModelConfigOption {
                        Divider()
                        ForEach(configOptionChoices(for: modelOption, selectedValue: store.defaultModel)) { choice in
                            Text(choice.name).tag(Optional(choice.value))
                        }
                    } else if let savedModel = store.defaultModel {
                        Divider()
                        Text(savedModel).tag(Optional(savedModel))
                    }
                }
                .disabled(store.availableModelConfigOption == nil)

                Picker("Default Thinking Level", selection: $store.defaultThoughtLevel) {
                    Text("Agent Default").tag(String?.none)
                    if let thoughtOption = store.availableThoughtLevelConfigOption {
                        Divider()
                        ForEach(configOptionChoices(for: thoughtOption, selectedValue: store.defaultThoughtLevel)) { choice in
                            Text(choice.name).tag(Optional(choice.value))
                        }
                    } else if let savedThoughtLevel = store.defaultThoughtLevel {
                        Divider()
                        Text(savedThoughtLevel).tag(Optional(savedThoughtLevel))
                    }
                }
                .disabled(store.availableThoughtLevelConfigOption == nil)

                if store.availableModelConfigOption == nil && store.availableThoughtLevelConfigOption == nil {
                    Text("Open or start a session to load available options from agy")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Applied when starting a new session")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("New Session Defaults")
            }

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
        .task(id: store.isConnected) {
            if store.isConnected {
                await store.loadModelConfigOptionsIfNeeded()
            }
        }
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
