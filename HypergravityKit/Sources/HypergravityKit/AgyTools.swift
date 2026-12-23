import Foundation

// チェックリスト表示(ACP の `plan` と agy 独自ツール `update_steps`)と、
// agy 独自ツール `manage_task` / `invoke_subagent` / `manage_subagents` の読み取り。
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

/// `invoke_subagent` の呼び出し情報。agy のスキーマは TypeName / Role / Prompt / Model / Workspace。
nonisolated struct AgySubagentInvocation: Identifiable, Equatable, Sendable {
    let id: String
    let role: String
    let typeName: String
    let prompt: String
    let model: String?
    let workspace: String?
    let status: ToolCallStatus
    let outputText: String?

    init(
        id: String,
        role: String,
        typeName: String,
        prompt: String,
        model: String?,
        workspace: String?,
        status: ToolCallStatus,
        outputText: String? = nil
    ) {
        self.id = id
        self.role = role
        self.typeName = typeName
        self.prompt = prompt
        self.model = model
        self.workspace = workspace
        self.status = status
        self.outputText = outputText
    }

    var displayName: String {
        let trimmedRole = role.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRole.isEmpty { return trimmedRole }
        return typeName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `typeName` と、明示指定された `model` / `workspace`（`"inherit"` 以外）を簡潔に並べた補足ラベル。
    var detailLabel: String {
        var parts: [String] = []
        let trimmedType = typeName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedType.isEmpty {
            parts.append(trimmedType)
        }
        if let model = nonInheritValue(model) {
            parts.append(model)
        }
        if let workspace = nonInheritValue(workspace) {
            parts.append(workspace)
        }
        return parts.joined(separator: " · ")
    }

    private func nonInheritValue(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "inherit" else {
            return nil
        }
        return trimmed
    }
}

/// `invoke_subagent` の呼び出しなら、その内容を読み取る。
nonisolated func agySubagentInvocation(of toolCall: ToolCallState) -> AgySubagentInvocation? {
    guard toolCall.name == "invoke_subagent",
          let input = toolCall.rawInput?.objectValue else {
        return nil
    }
    let role = input["Role"]?.stringValue ?? ""
    let typeName = input["TypeName"]?.stringValue ?? ""
    guard !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || !typeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return nil
    }
    return AgySubagentInvocation(
        id: toolCall.toolCallId,
        role: role,
        typeName: typeName,
        prompt: input["Prompt"]?.stringValue ?? "",
        model: input["Model"]?.stringValue,
        workspace: input["Workspace"]?.stringValue,
        status: toolCall.status,
        outputText: toolCall.outputText
    )
}

/// `manage_subagents` の操作。agy のスキーマは Action: list / kill / kill_all。
nonisolated enum AgySubagentManagementAction: Equatable, Sendable {
    case list
    case kill(count: Int)
    case killAll
}

/// `manage_subagents` の呼び出しなら、その操作を返す。
nonisolated func agySubagentManagementAction(of toolCall: ToolCallState) -> AgySubagentManagementAction? {
    guard toolCall.name == "manage_subagents",
          let input = toolCall.rawInput?.objectValue else {
        return nil
    }
    switch input["Action"]?.stringValue {
    case "list":
        return .list
    case "kill":
        let count = input["ConversationIds"]?.arrayValue?.count ?? 0
        return .kill(count: count)
    case "kill_all":
        return .killAll
    default:
        return nil
    }
}

/// 現在のターン（最後のユーザーメッセージ以降）で起動されたサブエージェント一覧を返す。
/// agy acp は個別のサブエージェント終了を通知しないため、ターン実行中 (`isRunning == true`) のみ表示対象とし、
/// 失敗した起動や `manage_subagents(Action: "kill_all")` より前の起動は除外する。
nonisolated func activeTurnSubagents(
    in timeline: [TimelineItem],
    isRunning: Bool
) -> [AgySubagentInvocation] {
    guard isRunning else { return [] }

    let startIndex: Int
    if let lastUserIndex = timeline.lastIndex(where: {
        if case .userMessage = $0 { return true }
        return false
    }) {
        startIndex = timeline.index(after: lastUserIndex)
    } else {
        startIndex = timeline.startIndex
    }

    var subagents: [AgySubagentInvocation] = []
    for item in timeline[startIndex...] {
        guard case .toolCall(let toolCall, _) = item else { continue }
        if let invocation = agySubagentInvocation(of: toolCall) {
            if invocation.status != .failed {
                subagents.append(invocation)
            }
        } else if agySubagentManagementAction(of: toolCall) == .killAll,
                  toolCall.status == .completed {
            subagents.removeAll()
        }
    }
    return subagents
}

/// agy 1.6.1 以降の `read_file` が受け取るマルチモーダル読取オプションの要約文字列。
/// 対象オプションが指定されていない場合は `nil` を返す。
nonisolated func agyReadFileOptionsSummary(of toolCall: ToolCallState) -> String? {
    guard toolCall.name == "read_file",
          let input = toolCall.rawInput?.objectValue else {
        return nil
    }

    var parts: [String] = []

    if let doc = input["DocumentOptions"]?.objectValue {
        if let pageRange = formatPageRange(start: doc["StartPage"]?.intValue, end: doc["EndPage"]?.intValue) {
            parts.append(pageRange)
        }
        appendStringArray(doc["ContentLayers"], to: &parts)
        appendString(doc["MediaResolution"], to: &parts)
    }

    if let sheet = input["SpreadsheetOptions"]?.objectValue {
        if let index = sheet["SheetIndex"]?.intValue {
            parts.append("sheet \(index)")
        }
        appendString(sheet["VisibleCells"], to: &parts)
        appendStringArray(sheet["ContentLayers"], to: &parts)
        appendString(sheet["MediaResolution"], to: &parts)
    }

    if let video = input["VideoOptions"]?.objectValue {
        if let timeRange = formatMillisecondRange(start: video["StartTime"]?.intValue, end: video["EndTime"]?.intValue) {
            parts.append(timeRange)
        }
        if let fps = video["FPS"]?.doubleValue {
            parts.append(formatFPS(fps))
        }
        appendStringArray(video["ContentLayers"], to: &parts)
        appendString(video["MediaResolution"], to: &parts)
    }

    if let audio = input["AudioOptions"]?.objectValue {
        if let timeRange = formatMillisecondRange(start: audio["StartTime"]?.intValue, end: audio["EndTime"]?.intValue) {
            parts.append(timeRange)
        }
    }

    if let image = input["ImageOptions"]?.objectValue {
        appendString(image["MediaResolution"], to: &parts)
    }

    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

private nonisolated func formatPageRange(start: Int?, end: Int?) -> String? {
    switch (start, end) {
    case let (s?, e?) where s == e:
        return "p.\(s)"
    case let (s?, e?):
        return "p.\(s)–\(e)"
    case let (s?, nil):
        return "p.\(s)–"
    case let (nil, e?):
        return "p.–\(e)"
    case (nil, nil):
        return nil
    }
}

private nonisolated func formatMillisecondRange(start: Int?, end: Int?) -> String? {
    switch (start, end) {
    case let (s?, e?):
        return "\(formatMilliseconds(s))–\(formatMilliseconds(e))"
    case let (s?, nil):
        return "\(formatMilliseconds(s))–"
    case let (nil, e?):
        return "–\(formatMilliseconds(e))"
    case (nil, nil):
        return nil
    }
}

private nonisolated func formatMilliseconds(_ ms: Int) -> String {
    let totalSeconds = max(0, ms / 1000)
    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let seconds = totalSeconds % 60
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
    return String(format: "%d:%02d", minutes, seconds)
}

private nonisolated func formatFPS(_ fps: Double) -> String {
    if fps.rounded(.towardZero) == fps {
        return "\(Int(fps)) fps"
    }
    var formatted = String(format: "%.2f", fps)
    while formatted.last == "0" {
        formatted.removeLast()
    }
    if formatted.last == "." {
        formatted.removeLast()
    }
    return "\(formatted) fps"
}

private nonisolated func nonEmptyString(_ value: JSONValue?) -> String? {
    guard let string = value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
          !string.isEmpty else {
        return nil
    }
    return string
}

private nonisolated func appendString(_ value: JSONValue?, to parts: inout [String]) {
    if let string = nonEmptyString(value) {
        parts.append(string)
    }
}

private nonisolated func appendStringArray(_ value: JSONValue?, to parts: inout [String]) {
    guard let array = value?.arrayValue else { return }
    let items = array.compactMap(nonEmptyString)
    if !items.isEmpty {
        parts.append(items.joined(separator: "+"))
    }
}
