import SwiftUI

struct SettingsView: View {
    @Bindable var store: HypergravityStore

    var body: some View {
        Form {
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
