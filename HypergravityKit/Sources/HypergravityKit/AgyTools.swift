import Foundation

// チェックリスト表示(ACP の `plan` と agy 独自ツール `update_steps`)と、agy 独自ツール `manage_task` の読み取り。
// agy のツールは ACP では定義されていないため、ACP の `name` と `rawInput` をそのまま解釈するだけにとどめ、状態は持たない。

/// チェックリストの各項目の状態。ACP `plan` は pending / in_progress / completed、
/// agy `update_steps` は pending / in_progress / done / skipped / failed を使う。
nonisolated enum ChecklistStatus: Equatable, Sendable {
    case pending
    case inProgress
    case done
    case skipped
    case failed

    init(raw: String?) {
        switch raw {
        case "in_progress": self = .inProgress
        case "done", "completed": self = .done
        case "skipped": self = .skipped
        case "failed": self = .failed
        default: self = .pending
        }
    }

    var isFinished: Bool {
        switch self {
        case .done, .skipped, .failed: return true
        case .pending, .inProgress: return false
        }
    }
}

nonisolated struct ChecklistStep: Equatable, Sendable {
    let title: String
    let status: ChecklistStatus
}

nonisolated func checklistSteps(from entries: [PlanEntry]) -> [ChecklistStep] {
    entries.map { ChecklistStep(title: $0.content, status: ChecklistStatus(raw: $0.status)) }
}

/// `update_steps` の呼び出しなら、そのチェックリスト(毎回リスト全体が送られる)を返す。
nonisolated func agySteps(of toolCall: ToolCallState) -> [ChecklistStep]? {
    guard toolCall.name == "update_steps",
          let steps = toolCall.rawInput?.objectValue?["steps"]?.arrayValue else {
        return nil
    }
    return steps.compactMap { value in
        guard let obj = value.objectValue,
              let title = obj["title"]?.stringValue else {
            return nil
        }
        return ChecklistStep(title: title, status: ChecklistStatus(raw: obj["status"]?.stringValue))
    }
}

/// タイムライン上でチェックリストとして扱う項目(ACP `plan` または agy `update_steps`)か。
/// チェックリストは画面下部に最新のみ固定表示するため、タイムラインからは除外する。
nonisolated func isChecklistTimelineItem(_ item: TimelineItem) -> Bool {
    switch item {
    case .plan:
        return true
    case .toolCall(let state, _):
        return state.name == "update_steps"
    default:
        return false
    }
}

/// 今取り組んでいるステップ。作業中がなければ次の未着手、すべて終わっていれば nil。
nonisolated func currentChecklistStep(in steps: [ChecklistStep]) -> ChecklistStep? {
    steps.first { $0.status == .inProgress } ?? steps.first { $0.status == .pending }
}

/// 入力欄の上に固定するチェックリスト。今のリクエスト(最後のユーザーメッセージ以降)に届いた最新の
/// ACP `plan` か `update_steps` を、ターン中か、終わっていないステップが残っている間だけ返す。
nonisolated func pinnedChecklist(in timeline: [TimelineItem], isRunning: Bool) -> [ChecklistStep]? {
    for item in timeline.reversed() {
        let steps: [ChecklistStep]
        switch item {
        case .userMessage:
            return nil
        case .plan(_, let entries, _):
            steps = checklistSteps(from: entries)
        case .toolCall(let toolCall, _):
            guard let agySteps = agySteps(of: toolCall) else { continue }
            steps = agySteps
        default:
            continue
        }
        return isRunning || steps.contains(where: { !$0.status.isFinished }) ? steps : nil
    }
    return nil
}

/// `manage_task` の操作。agy のスキーマは Action: list / status / kill / send_input。
nonisolated enum AgyTaskAction: Equatable, Sendable {
    case list
    case status(taskId: String)
    case kill(taskId: String)
    case sendInput(taskId: String, input: String)
}

/// `manage_task` の呼び出しなら、その操作を返す。TaskId は「<sessionId>/task-N」なので末尾だけを使う。
nonisolated func agyTaskAction(of toolCall: ToolCallState) -> AgyTaskAction? {
    guard toolCall.name == "manage_task",
          let input = toolCall.rawInput?.objectValue else {
        return nil
    }
    let taskId = input["TaskId"]?.stringValue?.split(separator: "/").last.map(String.init) ?? ""
    switch input["Action"]?.stringValue {
    case "list": return .list
    case "status": return .status(taskId: taskId)
    case "kill": return .kill(taskId: taskId)
    case "send_input": return .sendInput(taskId: taskId, input: input["Input"]?.stringValue ?? "")
    default: return nil
    }
}
