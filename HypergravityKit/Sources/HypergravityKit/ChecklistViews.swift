import SwiftUI

/// チェックリスト(ACP `plan` / agy `update_steps`)。今のステップと進み具合を 1 行で示し、クリックで全体を開閉する。
struct ChecklistView: View {
    let steps: [ChecklistStep]
    var timestamp: Date?
    @State private var isExpanded: Bool

    init(steps: [ChecklistStep], timestamp: Date? = nil, initiallyExpanded: Bool = false) {
        self.steps = steps
        self.timestamp = timestamp
        _isExpanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checklist")
                        .foregroundStyle(.secondary)
                    headline
                    ChecklistProgressBar(steps: steps)
                        .frame(maxWidth: 120)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                    TimelineTimestampText(timestamp: timestamp)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                ChecklistStepList(steps: steps)
                    .padding(.leading, 24)
            }
        }
    }

    /// 今のステップ名(なければ完了表示)と「完了数/全体」。
    private var headline: some View {
        HStack(spacing: 6) {
            if let current = currentChecklistStep(in: steps) {
                Text(current.title)
                    .foregroundStyle(.primary)
            } else {
                Text("All steps finished")
                    .foregroundStyle(.secondary)
            }
            Text(verbatim: "\(steps.count { $0.status.isFinished })/\(steps.count)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .font(.body)
        .lineLimit(1)
        .truncationMode(.tail)
    }
}

/// ステップごとに 1 区画ずつ、状態の色で塗った進捗バー。
private struct ChecklistProgressBar: View {
    let steps: [ChecklistStep]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(steps.indices, id: \.self) { index in
                Capsule()
                    .fill(steps[index].status.barStyle)
                    .frame(height: 5)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct ChecklistStepList: View {
    let steps: [ChecklistStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(steps.indices, id: \.self) { index in
                let step = steps[index]
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: step.status.symbolName)
                        .foregroundStyle(step.status.tint)
                    Text(step.title)
                        .font(.body)
                        .fontWeight(step.status == .inProgress ? .semibold : .regular)
                        .strikethrough(step.status == .skipped)
                        .foregroundStyle(step.status.isFinished ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(step.status.label)
            }
        }
    }
}

/// `manage_task` の操作を、アイコン付きの説明文で示す。
struct AgyTaskActionLabel: View {
    let action: AgyTaskAction

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } icon: {
                Image(systemName: symbolName)
                    .foregroundStyle(tint)
            }
            .font(.body)
            if case .sendInput(_, let input) = action, !input.isEmpty {
                Text(input)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private var title: String {
        switch action {
        case .list: String(localized: "List background tasks")
        case .status(let taskId): String(localized: "Check background task \(taskId)")
        case .kill(let taskId): String(localized: "Stop background task \(taskId)")
        case .sendInput(let taskId, _): String(localized: "Send input to background task \(taskId)")
        }
    }

    private var symbolName: String {
        switch action {
        case .list: "list.bullet"
        case .status: "waveform.path.ecg"
        case .kill: "stop.circle"
        case .sendInput: "keyboard"
        }
    }

    private var tint: Color {
        switch action {
        case .kill: .red
        case .list, .status, .sendInput: .secondary
        }
    }
}

private extension ChecklistStatus {
    var symbolName: String {
        switch self {
        case .pending: "circle"
        case .inProgress: "arrow.right.circle.fill"
        case .done: "checkmark.circle.fill"
        case .skipped: "minus.circle"
        case .failed: "xmark.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .pending, .skipped: .secondary
        case .inProgress: .blue
        case .done: .green
        case .failed: .red
        }
    }

    var barStyle: Color {
        switch self {
        case .pending: Color.primary.opacity(0.12)
        case .skipped: Color.secondary.opacity(0.5)
        case .inProgress, .done, .failed: tint
        }
    }

    var label: String {
        switch self {
        case .pending: String(localized: "Pending")
        case .inProgress: String(localized: "In Progress")
        case .done: String(localized: "Done")
        case .skipped: String(localized: "Skipped")
        case .failed: String(localized: "Failed")
        }
    }
}
