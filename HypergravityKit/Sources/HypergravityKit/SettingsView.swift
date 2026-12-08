import SwiftUI

struct SettingsView: View {
    @Bindable var store: HypergravityStore

    var body: some View {
        Form {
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
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}
