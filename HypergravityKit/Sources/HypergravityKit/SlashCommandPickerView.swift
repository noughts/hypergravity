import SwiftUI

/// 入力欄の `/` スラッシュコマンド候補を表示するフローティングピッカー。
struct SlashCommandPickerView: View {
    let commands: [ACPSlashCommand]
    let selectedIndex: Int
    let onSelect: (ACPSlashCommand) -> Void
    let onHover: (Int) -> Void

    var body: some View {
        ComposerFloatingPickerChrome {
            ComposerFloatingPickerList(
                items: commands,
                selectedIndex: selectedIndex,
                onSelect: onSelect,
                onHover: onHover
            ) { command in
                HStack(spacing: 10) {
                    Text("/\(command.name)")
                        .font(.body.monospaced().weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .layoutPriority(1)

                    if !command.description.isEmpty {
                        Text(command.description)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 0)
                }
            }
        }
    }
}

#Preview("Slash Command Picker - Dark") {
    let sampleCommands = [
        ACPSlashCommand(name: "browser", description: "Invoke a browser agent for web tasks"),
        ACPSlashCommand(name: "agent-browser", description: "Browser automation CLI for AI agents"),
        ACPSlashCommand(name: "plan", description: "Create a step-by-step implementation plan"),
        ACPSlashCommand(name: "compact", description: "Compact conversation history to free up context"),
        ACPSlashCommand(name: "simplify", description: "Review changed code for reuse, simplification, and efficiency"),
    ]
    return VStack(alignment: .leading, spacing: 10) {
        SlashCommandPickerView(
            commands: sampleCommands,
            selectedIndex: 0,
            onSelect: { _ in },
            onHover: { _ in }
        )
        HStack {
            Text("/br")
                .font(.body)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
    }
    .padding(16)
    .frame(width: 640)
    .preferredColorScheme(.dark)
}
