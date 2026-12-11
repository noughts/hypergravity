import Foundation

// agy のバックグラウンドタスク（`run_command` / `schedule` / `run_workflow` 等）を
// セッションの `transcript.jsonl` と `messages/undelivered/` から読み取る。
// パースと状態追跡は純粋関数に分離し、ファイル I/O は境界関数に限定する。

nonisolated enum BackgroundTaskKind: Equatable, Sendable {
    case command
    case daemon
    case timer
    case cron
    case workflow
    case other(String)
}

nonisolated struct BackgroundTaskInfo: Identifiable, Equatable, Sendable {
    let taskId: String
    let kind: BackgroundTaskKind
    let title: String
    let detail: String?
    let startedAt: Date?
    let logFileURL: URL?

    var id: String { taskId }

    /// `<sessionId>/task-164` の末尾 `task-164` を返す。
    var shortId: String {
        taskId.split(separator: "/").last.map(String.init) ?? taskId
    }
}

nonisolated enum BackgroundTaskStopNotice: Equatable, Sendable {
    case stopAll
    case stopTask(String)
    /// ワンショットタイマー（`schedule` の `DurationSeconds`）の通常発火通知。
    case fireTimer(String)
}

nonisolated struct BackgroundTaskFileStamp: Equatable, Sendable {
    let modificationDate: Date?
    let fileSize: Int64?
}

nonisolated struct BackgroundTasksPollStamp: Equatable, Sendable {
    let transcriptStamp: BackgroundTaskFileStamp
    let undeliveredEntries: [String]
}

nonisolated struct BackgroundTaskLogSnapshot: Equatable, Sendable {
    let text: String
    let isTruncated: Bool
    let lastUpdatedAt: Date?
    let fileSize: Int64?
}

// MARK: - Private Decodable Records

private nonisolated struct BackgroundTaskToolCallRecord: Decodable {
    let name: String?
    let args: [String: String]?
}

private nonisolated struct BackgroundTaskTranscriptLineRecord: Decodable {
    let stepIndex: Int?
    let type: String?
    let status: String?
    let createdAt: String?
    let content: String?
    let toolCalls: [BackgroundTaskToolCallRecord]?

    private enum CodingKeys: String, CodingKey {
        case stepIndex = "step_index"
        case type
        case status
        case createdAt = "created_at"
        case content
        case toolCalls = "tool_calls"
    }
}

private nonisolated struct UndeliveredMessageRecord: Decodable {
    let sender: String?
    let content: String?
}

// MARK: - Pure Functions

/// `transcript.jsonl` と未配信メッセージの停止通知から、現在実行中のバックグラウンドタスクを古い順に返す。
nonisolated func parseRunningBackgroundTasks(
    fromTranscript text: String,
    undeliveredNotices: [BackgroundTaskStopNotice] = []
) -> [BackgroundTaskInfo] {
    guard text.contains("background task with task id:") else {
        return []
    }

    let decoder = JSONDecoder()
    let standardISO = Date.ISO8601FormatStyle()
    let fractionalISO = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    var running: [BackgroundTaskInfo] = []
    var currentCalls: [BackgroundTaskToolCallRecord] = []
    var plannerStepIndex: Int?
    var resultCount = 0

    text.enumerateLines { line, _ in
        let isPlanner = line.contains("\"PLANNER_RESPONSE\"")
        let isGeneric = !isPlanner && line.contains("\"GENERIC\"")
        let isSystemMessage = !isPlanner && !isGeneric
            && line.contains("\"SYSTEM_MESSAGE\"")
            && line.contains("[Message] ")
        guard isPlanner || isGeneric || isSystemMessage else {
            return
        }

        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let step = try? decoder.decode(BackgroundTaskTranscriptLineRecord.self, from: data) else {
            return
        }

        switch step.type {
        case "PLANNER_RESPONSE":
            currentCalls = step.toolCalls ?? []
            plannerStepIndex = step.stepIndex
            resultCount = 0

        case "GENERIC":
            let matchedCall = resolveMatchedToolCall(
                stepIndex: step.stepIndex,
                plannerStepIndex: plannerStepIndex,
                resultIndex: resultCount,
                calls: currentCalls
            )
            resultCount += 1

            let content = step.content ?? ""

            if matchedCall?.name == "manage_task",
               step.status == "DONE",
               decodeTranscriptArgString(matchedCall?.args?["Action"], decoder: decoder) == "kill",
               let killedId = decodeTranscriptArgString(matchedCall?.args?["TaskId"], decoder: decoder),
               !killedId.isEmpty {
                running.removeAll { matchesBackgroundTaskId($0.taskId, targetId: killedId) }
            }

            if step.status == "RUNNING",
               let taskId = extractBackgroundTaskId(from: content) {
                let startedAt = parseBackgroundTaskDate(
                    step.createdAt,
                    standard: standardISO,
                    fractional: fractionalISO
                )
                let task = buildBackgroundTaskInfo(
                    taskId: taskId,
                    call: matchedCall,
                    genericContent: content,
                    startedAt: startedAt,
                    decoder: decoder
                )
                if let existingIndex = running.firstIndex(where: { $0.taskId == taskId }) {
                    running[existingIndex] = task
                } else {
                    running.append(task)
                }
            }

        case "SYSTEM_MESSAGE":
            if let notice = parseBackgroundTaskStopNotice(fromSystemStepContent: step.content ?? "") {
                applyStopNotice(notice, to: &running)
            }

        default:
            break
        }
    }

    return applyingStopNotices(undeliveredNotices, to: running)
}

/// 停止通知リストを既存の実行中タスク一覧に適用する。
nonisolated func applyingStopNotices(
    _ notices: [BackgroundTaskStopNotice],
    to tasks: [BackgroundTaskInfo]
) -> [BackgroundTaskInfo] {
    guard !tasks.isEmpty, !notices.isEmpty else { return tasks }
    var running = tasks
    for notice in notices {
        applyStopNotice(notice, to: &running)
        if running.isEmpty { break }
    }
    return running
}

/// `SYSTEM_MESSAGE` ステップ本文から停止・発火通知を抽出する。
nonisolated func parseBackgroundTaskStopNotice(
    fromSystemStepContent stepContent: String
) -> BackgroundTaskStopNotice? {
    var body = stepContent
    let marker = "\n<SYSTEM_MESSAGE>\n"
    if let range = body.range(of: marker) {
        body = String(body[range.upperBound...])
    }
    if let endRange = body.range(of: "\n</SYSTEM_MESSAGE>") {
        body = String(body[..<endRange.lowerBound])
    }
    body = body.trimmingCharacters(in: .whitespacesAndNewlines)

    guard body.hasPrefix("[Message] ") else { return nil }
    guard let senderRange = body.range(of: "sender="),
          let contentRange = body.range(of: " content=", range: senderRange.upperBound..<body.endIndex) else {
        return nil
    }

    let senderSlice = body[senderRange.upperBound..<contentRange.lowerBound]
    let sender = senderSlice.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
    let content = String(body[contentRange.upperBound...])
    return parseBackgroundTaskStopNotice(sender: sender, content: content)
}

/// メッセージの `sender` と `content` から停止・発火通知を解釈する。
nonisolated func parseBackgroundTaskStopNotice(
    sender: String,
    content: String
) -> BackgroundTaskStopNotice? {
    if sender == "system" && isAllBackgroundTasksStoppedNotice(content) {
        return .stopAll
    }
    guard !sender.isEmpty else { return nil }
    if content.hasPrefix("Task id \"\(sender)\" ") {
        return .stopTask(sender)
    }
    return .fireTimer(sender)
}

/// ログデータの末尾最大 `maxBytes` を UTF-8 テキストとして切り出す。
nonisolated func decodeBackgroundTaskLogTail(
    from data: Data,
    totalFileSize: Int64? = nil,
    maxBytes: Int = 64 * 1024
) -> (text: String, isTruncated: Bool) {
    let truncatedByFileSize = totalFileSize.map { $0 > Int64(data.count) } ?? false
    let slice: Data
    let isTruncated: Bool
    if data.count > maxBytes {
        slice = data.suffix(maxBytes)
        isTruncated = true
    } else {
        slice = data
        isTruncated = truncatedByFileSize
    }

    var text = String(decoding: slice, as: UTF8.self)
    if isTruncated, let firstNewline = text.firstIndex(of: "\n") {
        let nextIndex = text.index(after: firstNewline)
        if nextIndex < text.endIndex {
            text = String(text[nextIndex...])
        }
    }

    text = text.replacingOccurrences(of: "\r\n", with: "\n")
    return (text: text, isTruncated: isTruncated)
}

// MARK: - Private Helpers

private nonisolated func resolveMatchedToolCall(
    stepIndex: Int?,
    plannerStepIndex: Int?,
    resultIndex: Int,
    calls: [BackgroundTaskToolCallRecord]
) -> BackgroundTaskToolCallRecord? {
    if let stepIndex, let plannerStepIndex {
        let offset = stepIndex - plannerStepIndex - 1
        if offset >= 0, offset < calls.count {
            return calls[offset]
        }
    }
    guard resultIndex >= 0, resultIndex < calls.count else { return nil }
    return calls[resultIndex]
}

private nonisolated func isAllBackgroundTasksStoppedNotice(_ content: String) -> Bool {
    content.hasPrefix("[Notice] All your background tasks have been stopped")
        || content.hasPrefix("[Notice] All your subagents and background tasks have been stopped")
}

private nonisolated func matchesBackgroundTaskId(_ taskId: String, targetId: String) -> Bool {
    taskId == targetId || taskId.hasSuffix("/\(targetId)")
}

private nonisolated func applyStopNotice(
    _ notice: BackgroundTaskStopNotice,
    to running: inout [BackgroundTaskInfo]
) {
    switch notice {
    case .stopAll:
        running.removeAll()
    case .stopTask(let targetId):
        running.removeAll { matchesBackgroundTaskId($0.taskId, targetId: targetId) }
    case .fireTimer(let sender):
        running.removeAll { $0.kind == .timer && matchesBackgroundTaskId($0.taskId, targetId: sender) }
    }
}

private nonisolated func extractBackgroundTaskId(from content: String) -> String? {
    let marker = "background task with task id: "
    guard let range = content.range(of: marker) else { return nil }
    let rest = content[range.upperBound...]
    let token = rest.prefix { !$0.isWhitespace && !$0.isNewline }
    return token.isEmpty ? nil : String(token)
}

private nonisolated func extractBackgroundTaskLogURL(from content: String) -> URL? {
    let marker = "Task logs are available at: "
    guard let range = content.range(of: marker) else { return nil }
    let rest = content[range.upperBound...]
    let raw = rest.prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
    guard !raw.isEmpty,
          let url = URL(string: raw),
          url.isFileURL else {
        return nil
    }
    return url
}

private nonisolated func extractTaskDescription(from content: String) -> String? {
    let marker = "Task Description: "
    guard let range = content.range(of: marker) else { return nil }
    let afterMarker = content[range.upperBound...]
    let endMarkers = [
        "\nTask logs are available at:",
        "\nLog output:"
    ]
    var endIndex = afterMarker.endIndex
    for endMarker in endMarkers {
        if let found = afterMarker.range(of: endMarker), found.lowerBound < endIndex {
            endIndex = found.lowerBound
        }
    }
    let description = String(afterMarker[..<endIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
    return description.isEmpty ? nil : description
}

private nonisolated func buildBackgroundTaskInfo(
    taskId: String,
    call: BackgroundTaskToolCallRecord?,
    genericContent: String,
    startedAt: Date?,
    decoder: JSONDecoder
) -> BackgroundTaskInfo {
    func arg(_ key: String) -> String? {
        decodeTranscriptArgString(call?.args?[key], decoder: decoder).flatMap(nonEmptyTrimmed)
    }

    let toolName = call?.name.flatMap(nonEmptyTrimmed)
    let taskDescription = extractTaskDescription(from: genericContent)
    let compactDescription = taskDescription.map { compactFirstLine($0, maxLength: 80) }
    let logFileURL = extractBackgroundTaskLogURL(from: genericContent)
    let shortId = taskId.split(separator: "/").last.map(String.init) ?? taskId

    let kind: BackgroundTaskKind
    let title: String
    let detail: String?

    switch toolName {
    case "run_command":
        kind = arg("IsDaemon") == "true" ? .daemon : .command
        let commandLine = arg("CommandLine")
        title = arg("toolSummary")
            ?? commandLine.map { compactFirstLine($0, maxLength: 80) }
            ?? compactDescription
            ?? shortId
        detail = commandLine ?? taskDescription

    case "schedule":
        let prompt = arg("Prompt")
        kind = arg("CronExpression") != nil ? .cron : .timer
        title = prompt.map { compactFirstLine($0, maxLength: 80) }
            ?? compactDescription
            ?? shortId
        detail = taskDescription ?? prompt

    case "run_workflow":
        kind = .workflow
        let description = arg("Description")
        title = description.map { compactFirstLine($0, maxLength: 80) }
            ?? compactDescription
            ?? shortId
        detail = description ?? taskDescription

    default:
        let normalizedTool = toolName ?? "task"
        kind = .other(normalizedTool)
        title = arg("toolSummary") ?? compactDescription ?? normalizedTool
        detail = taskDescription
    }

    return BackgroundTaskInfo(
        taskId: taskId,
        kind: kind,
        title: title,
        detail: detail,
        startedAt: startedAt,
        logFileURL: logFileURL
    )
}

private nonisolated func parseBackgroundTaskDate(
    _ raw: String?,
    standard: Date.ISO8601FormatStyle,
    fractional: Date.ISO8601FormatStyle
) -> Date? {
    guard let raw, !raw.isEmpty else { return nil }
    return (try? standard.parse(raw)) ?? (try? fractional.parse(raw))
}

private nonisolated func nonEmptyTrimmed(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

private nonisolated func compactFirstLine(_ value: String, maxLength: Int) -> String {
    let firstLine = value
        .components(separatedBy: .newlines)
        .first?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? value
    if firstLine.count <= maxLength {
        return firstLine
    }
    return String(firstLine.prefix(maxLength - 1)) + "…"
}

// MARK: - File System I/O Boundary

private nonisolated let maxUndeliveredMessageBytes: Int64 = 512 * 1024

/// 指定セッションの現在実行中のバックグラウンドタスク一覧をファイルシステムから読み取る。
nonisolated func loadRunningBackgroundTasks(
    sessionId: String,
    brainDirectoryURL: URL = defaultAgyBrainDirectoryURL()
) -> [BackgroundTaskInfo] {
    loadRunningBackgroundTasksIfChanged(
        sessionId: sessionId,
        previousStamp: nil,
        brainDirectoryURL: brainDirectoryURL
    )?.tasks ?? []
}

/// `transcript.jsonl` と `messages/undelivered/` のスタンプを確認し、変化があれば読み直して返す。
/// 変化がない場合は `nil`（更新不要）を返す。
nonisolated func loadRunningBackgroundTasksIfChanged(
    sessionId: String,
    previousStamp: BackgroundTasksPollStamp?,
    brainDirectoryURL: URL = defaultAgyBrainDirectoryURL()
) -> (tasks: [BackgroundTaskInfo], stamp: BackgroundTasksPollStamp)? {
    let trimmedId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedId.isEmpty else { return nil }

    let transcriptURL = agyTranscriptFileURL(
        sessionId: trimmedId,
        brainDirectoryURL: brainDirectoryURL
    )
    let transcriptStamp = fileStamp(at: transcriptURL)
    let messagesDir = brainDirectoryURL
        .appendingPathComponent(trimmedId, isDirectory: true)
        .appendingPathComponent(".system_generated", isDirectory: true)
        .appendingPathComponent("messages", isDirectory: true)
    let undeliveredDir = messagesDir.appendingPathComponent("undelivered", isDirectory: true)
    let undeliveredEntries = ((try? FileManager.default.contentsOfDirectory(atPath: undeliveredDir.path)) ?? [])
        .sorted()

    let stamp = BackgroundTasksPollStamp(
        transcriptStamp: transcriptStamp,
        undeliveredEntries: undeliveredEntries
    )
    if let previousStamp, previousStamp == stamp {
        return nil
    }

    guard let transcriptText = try? String(contentsOf: transcriptURL, encoding: .utf8) else {
        return (tasks: [], stamp: stamp)
    }

    let parsed = parseRunningBackgroundTasks(fromTranscript: transcriptText)
    guard !parsed.isEmpty, !undeliveredEntries.isEmpty else {
        return (tasks: parsed, stamp: stamp)
    }

    let notices = loadUndeliveredStopNotices(
        entries: undeliveredEntries,
        messagesDir: messagesDir
    )
    return (tasks: applyingStopNotices(notices, to: parsed), stamp: stamp)
}

private nonisolated func fileStamp(at url: URL) -> BackgroundTaskFileStamp {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return BackgroundTaskFileStamp(
        modificationDate: attributes?[.modificationDate] as? Date,
        fileSize: (attributes?[.size] as? NSNumber)?.int64Value
    )
}

private nonisolated func loadUndeliveredStopNotices(
    entries: [String],
    messagesDir: URL
) -> [BackgroundTaskStopNotice] {
    let decoder = JSONDecoder()
    var notices: [BackgroundTaskStopNotice] = []
    for entry in entries {
        guard !entry.isEmpty,
              !entry.hasPrefix("."),
              !entry.contains("/"),
              !entry.contains("\\") else {
            continue
        }
        let messageURL = messagesDir.appendingPathComponent("\(entry).json", isDirectory: false)
        let attributes = try? FileManager.default.attributesOfItem(atPath: messageURL.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
        guard fileSize >= 0, fileSize <= maxUndeliveredMessageBytes,
              let data = try? Data(contentsOf: messageURL),
              let record = try? decoder.decode(UndeliveredMessageRecord.self, from: data),
              let notice = parseBackgroundTaskStopNotice(
                  sender: record.sender ?? "",
                  content: record.content ?? ""
              ) else {
            continue
        }
        notices.append(notice)
    }
    return notices
}

/// ログファイルの更新スタンプを確認し、変化があれば末尾最大 `maxBytes` を読み直して返す。
/// 変化がない場合は `nil`（更新不要）を返す。
nonisolated func loadBackgroundTaskLogSnapshotIfChanged(
    at logURL: URL,
    previousStamp: BackgroundTaskFileStamp?,
    maxBytes: Int = 64 * 1024
) -> (snapshot: BackgroundTaskLogSnapshot, stamp: BackgroundTaskFileStamp)? {
    let stamp = fileStamp(at: logURL)
    if let previousStamp, previousStamp == stamp {
        return nil
    }

    guard let handle = try? FileHandle(forReadingFrom: logURL) else {
        let snapshot = BackgroundTaskLogSnapshot(
            text: "",
            isTruncated: false,
            lastUpdatedAt: stamp.modificationDate,
            fileSize: stamp.fileSize
        )
        return (snapshot: snapshot, stamp: stamp)
    }
    defer { try? handle.close() }

    let totalSize = stamp.fileSize ?? 0
    if totalSize > Int64(maxBytes) {
        try? handle.seek(toOffset: UInt64(totalSize - Int64(maxBytes)))
    }
    let data = (try? handle.readToEnd()) ?? Data()
    let decoded = decodeBackgroundTaskLogTail(
        from: data,
        totalFileSize: stamp.fileSize,
        maxBytes: maxBytes
    )
    let snapshot = BackgroundTaskLogSnapshot(
        text: decoded.text,
        isTruncated: decoded.isTruncated,
        lastUpdatedAt: stamp.modificationDate,
        fileSize: stamp.fileSize
    )
    return (snapshot: snapshot, stamp: stamp)
}
