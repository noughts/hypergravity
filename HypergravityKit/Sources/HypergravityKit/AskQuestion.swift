import Foundation

// agy の `ask_question` ツールコールをメインタイムライン上で Q&A カードとして表示するための
// データ抽出・整形・`transcript.jsonl` 補完の純粋関数群。

nonisolated struct AskQuestionEntry: Identifiable, Equatable, Sendable {
    /// 1-based の質問番号（Q1, Q2, ...）。
    let index: Int
    let question: String
    let answer: String?

    var id: Int { index }
}

nonisolated struct AskQuestionTranscriptRecord: Equatable, Sendable {
    let questions: [String]
    let outputText: String
}

nonisolated func isAskQuestionToolCall(_ toolCall: ToolCallState) -> Bool {
    toolCall.name == "ask_question"
}

nonisolated func parseAskQuestionQuestions(from rawInput: JSONValue?) -> [String] {
    parseAskQuestionQuestions(fromQuestionsArray: rawInput?.objectValue?["questions"])
}

private nonisolated func parseAskQuestionQuestions(fromQuestionsArray value: JSONValue?) -> [String] {
    guard let questionsArray = value?.arrayValue else {
        return []
    }
    return questionsArray.compactMap { item in
        guard let question = item.objectValue?["question"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !question.isEmpty else {
            return nil
        }
        return question
    }
}

/// `A1: ...` / `A2: ...` 形式のテキスト（`transcript.jsonl` やライブ回答で生成したもの）から
/// 1-based 質問番号ごとの回答マップを取り出す。
nonisolated func parseAskQuestionAnswers(from outputText: String?) -> [Int: String] {
    guard let outputText else { return [:] }
    let body = extractAskQuestionAnswerBody(from: outputText)
    guard !body.isEmpty else { return [:] }

    var answers: [Int: String] = [:]
    var currentIndex: Int?
    var currentLines: [String] = []

    func flushCurrent() {
        guard let index = currentIndex else { return }
        let joined = currentLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !joined.isEmpty {
            answers[index] = joined
        }
        currentIndex = nil
        currentLines.removeAll()
    }

    for line in body.components(separatedBy: .newlines) {
        if let parsed = parseIndexedAnswerLine(line) {
            flushCurrent()
            currentIndex = parsed.index
            currentLines = [parsed.text]
        } else if currentIndex != nil {
            currentLines.append(line)
        }
    }
    flushCurrent()

    if answers.isEmpty {
        return [1: body]
    }
    return answers
}

nonisolated func askQuestionEntries(for toolCall: ToolCallState) -> [AskQuestionEntry] {
    let questions = parseAskQuestionQuestions(from: toolCall.rawInput)
    let answers = parseAskQuestionAnswers(from: toolCall.outputText)

    if !questions.isEmpty {
        return questions.enumerated().map { offset, question in
            let index = offset + 1
            return AskQuestionEntry(
                index: index,
                question: question,
                answer: answers[index]
            )
        }
    }

    return answers.keys.sorted().map { index in
        AskQuestionEntry(
            index: index,
            question: "",
            answer: answers[index]
        )
    }
}

/// ライブ実行時にユーザーが `ElicitationCardView` で送信した回答を `A1: ...` 形式に整形する。
nonisolated func formatElicitationResponseAsAskQuestionOutput(
    request: ACPElicitationRequest,
    response: ElicitationResponse
) -> String? {
    guard case .accept(let content) = response else { return nil }
    let pages = groupElicitationFields(request.fields)
    var lines: [String] = []

    for (offset, page) in pages.enumerated() {
        let parts = page.items.compactMap { item -> String? in
            formatElicitationPageItemAnswer(item, content: content)
        }
        let joined = parts.joined(separator: ", ").trimmingCharacters(in: .whitespacesAndNewlines)
        if !joined.isEmpty {
            lines.append("A\(offset + 1): \(joined)")
        }
    }

    return lines.isEmpty ? nil : lines.joined(separator: "\n")
}

/// ライブ回答した内容を、タイムライン上の最新の実行中（または未回答）`ask_question` ツールコールへ記録する。
nonisolated func recordAskQuestionAnswer(
    _ outputText: String,
    in state: SessionState
) -> SessionState {
    let trimmed = outputText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return state }

    let targetIndex = state.timeline.lastIndex { item in
        guard case .toolCall(let call, _) = item else { return false }
        return isAskQuestionToolCall(call) && call.status.isActive
    } ?? state.timeline.lastIndex { item in
        guard case .toolCall(let call, _) = item else { return false }
        return isAskQuestionToolCall(call) && call.outputText == nil
    }

    guard let targetIndex,
          case .toolCall(let existing, let timestamp) = state.timeline[targetIndex] else {
        return state
    }

    var timeline = state.timeline
    timeline[targetIndex] = .toolCall(
        toolCallWithOutputText(existing, outputText: trimmed),
        timestamp: timestamp
    )
    return state.updating(timeline: timeline)
}

/// セッション内に回答未取得の完了済み `ask_question` ツールコールがあるか判定する。
nonisolated func sessionNeedsAskQuestionTranscriptAnswers(_ state: SessionState) -> Bool {
    state.timeline.contains { item in
        guard case .toolCall(let call, _) = item else { return false }
        return isAskQuestionToolCall(call) && !call.status.isActive && call.outputText == nil
    }
}

/// `transcript.jsonl` から抽出した `ask_question` 回答を、未取得のツールコールへ補完する。
nonisolated func applyingAskQuestionTranscriptRecords(
    _ records: [AskQuestionTranscriptRecord],
    to state: SessionState
) -> SessionState {
    guard !records.isEmpty else { return state }

    var consumedIndices = Set<Int>()
    var timeline = state.timeline
    var didChange = false

    for timelineIndex in timeline.indices {
        guard case .toolCall(let call, let timestamp) = timeline[timelineIndex],
              isAskQuestionToolCall(call),
              call.outputText == nil else {
            continue
        }
        let promptQuestions = parseAskQuestionQuestions(from: call.rawInput)
        guard !promptQuestions.isEmpty,
              let matchedRecordIndex = records.indices.first(where: { index in
                  !consumedIndices.contains(index) && records[index].questions == promptQuestions
              }) else {
            continue
        }

        consumedIndices.insert(matchedRecordIndex)
        let matched = records[matchedRecordIndex]
        timeline[timelineIndex] = .toolCall(
            toolCallWithOutputText(call, outputText: matched.outputText),
            timestamp: timestamp
        )
        didChange = true
    }

    return didChange ? state.updating(timeline: timeline) : state
}

// MARK: - transcript.jsonl parsing

private nonisolated struct AskQuestionTranscriptEntry: Decodable {
    let type: String?
    let status: String?
    let content: String?
    let toolCalls: [AskQuestionTranscriptToolCall]?

    private enum CodingKeys: String, CodingKey {
        case type
        case status
        case content
        case toolCalls = "tool_calls"
    }
}

private nonisolated struct AskQuestionTranscriptToolCall: Decodable {
    let name: String?
    let args: [String: JSONValue]?
}

/// `transcript.jsonl` の全文テキストから、完了済みの `ask_question` 質問・回答ペアを出現順に抽出する。
nonisolated func parseAskQuestionTranscriptRecords(
    from transcriptText: String
) -> [AskQuestionTranscriptRecord] {
    let decoder = JSONDecoder()
    var records: [AskQuestionTranscriptRecord] = []

    // 直前の PLANNER_RESPONSE に含まれていた ask_question の (toolIndex -> 質問文配列)。
    var pendingByToolIndex: [Int: [String]] = [:]
    var genericCountSincePlanner = 0

    transcriptText.enumerateLines { line, _ in
        let isRelevant = if pendingByToolIndex.isEmpty {
            line.contains("ask_question") && line.contains("PLANNER_RESPONSE")
        } else {
            line.contains("PLANNER_RESPONSE") || line.contains("USER_INPUT") || line.contains("GENERIC")
        }
        guard isRelevant,
              let data = line.data(using: .utf8),
              let entry = try? decoder.decode(AskQuestionTranscriptEntry.self, from: data) else {
            return
        }

        switch entry.type {
        case "PLANNER_RESPONSE":
            pendingByToolIndex.removeAll()
            genericCountSincePlanner = 0
            for (index, call) in (entry.toolCalls ?? []).enumerated() where call.name == "ask_question" {
                let questions = extractTranscriptAskQuestions(from: call.args, decoder: decoder)
                if !questions.isEmpty {
                    pendingByToolIndex[index] = questions
                }
            }

        case "USER_INPUT":
            pendingByToolIndex.removeAll()
            genericCountSincePlanner = 0

        case "GENERIC":
            let currentGenericIndex = genericCountSincePlanner
            genericCountSincePlanner += 1
            guard let questions = pendingByToolIndex.removeValue(forKey: currentGenericIndex),
                  entry.status == "DONE",
                  let content = entry.content else {
                return
            }
            let body = extractAskQuestionAnswerBody(from: content)
            guard !body.isEmpty else { return }
            records.append(AskQuestionTranscriptRecord(questions: questions, outputText: body))

        default:
            break
        }
    }

    return records
}

/// 副作用: 指定セッションの `transcript.jsonl` を読み込み、`ask_question` の回答履歴を抽出する。
nonisolated func loadAskQuestionTranscriptRecords(
    sessionId: String,
    brainDirectoryURL: URL = defaultAgyBrainDirectoryURL()
) -> [AskQuestionTranscriptRecord] {
    let fileURL = agyTranscriptFileURL(sessionId: sessionId, brainDirectoryURL: brainDirectoryURL)
    guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
        return []
    }
    return parseAskQuestionTranscriptRecords(from: text)
}

// MARK: - Private helpers

private nonisolated func toolCallWithOutputText(
    _ call: ToolCallState,
    outputText: String
) -> ToolCallState {
    ToolCallState(
        toolCallId: call.toolCallId,
        name: call.name,
        title: call.title,
        kind: call.kind,
        status: call.status,
        locations: call.locations,
        diffs: call.diffs,
        images: call.images,
        rawInput: call.rawInput,
        outputText: outputText,
        startedAt: call.startedAt,
        completedAt: call.completedAt
    )
}

private nonisolated func extractTranscriptAskQuestions(
    from args: [String: JSONValue]?,
    decoder: JSONDecoder
) -> [String] {
    guard let questionsValue = args?["questions"] else { return [] }
    let questionsJSON: JSONValue
    switch questionsValue {
    case .array:
        questionsJSON = questionsValue
    case .string(let encoded):
        guard let data = encoded.data(using: .utf8),
              let decoded = try? decoder.decode(JSONValue.self, from: data) else {
            return []
        }
        questionsJSON = decoded
    default:
        return []
    }
    return parseAskQuestionQuestions(fromQuestionsArray: questionsJSON)
}

private nonisolated func extractAskQuestionAnswerBody(from rawText: String) -> String {
    let lines = rawText.components(separatedBy: .newlines)
    var index = 0
    while index < lines.count {
        let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("Created At:")
            || trimmed.hasPrefix("Completed At:")
            || trimmed.hasPrefix("Duration:")
            || trimmed.isEmpty {
            index += 1
        } else {
            break
        }
    }
    return lines[index...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
}

private nonisolated func parseIndexedAnswerLine(_ line: String) -> (index: Int, text: String)? {
    guard line.first == "A",
          let colonIndex = line.firstIndex(of: ":") else {
        return nil
    }
    let digitsStart = line.index(after: line.startIndex)
    guard digitsStart < colonIndex else { return nil }
    let digits = line[digitsStart..<colonIndex]
    guard digits.allSatisfy(\.isASCII),
          digits.allSatisfy(\.isNumber),
          let index = Int(digits),
          index >= 1 else {
        return nil
    }
    let afterColon = line[line.index(after: colonIndex)...]
    let text = afterColon.trimmingCharacters(in: .whitespaces)
    return (index: index, text: text)
}

private nonisolated func formatElicitationPageItemAnswer(
    _ item: ElicitationPageItem,
    content: [String: JSONValue]
) -> String? {
    switch item {
    case .singleSelectWithOther(let select, _, let other):
        return formatElicitationFieldAnswer(select, value: content[select.name])
            ?? formatElicitationFieldAnswer(other, value: content[other.name])

    case .field(let field):
        return formatElicitationFieldAnswer(field, value: content[field.name])
    }
}

private nonisolated func formatElicitationFieldAnswer(
    _ field: ElicitationField,
    value: JSONValue?
) -> String? {
    guard let value else { return nil }
    switch field.kind {
    case .singleSelect(let options):
        guard let raw = value.stringValue, !raw.isEmpty else { return nil }
        return options.first(where: { $0.value == raw })?.title ?? raw

    case .multiSelect(let options):
        guard let array = value.arrayValue else { return nil }
        let titles = array.compactMap(\.stringValue).map { raw in
            options.first(where: { $0.value == raw })?.title ?? raw
        }
        return titles.isEmpty ? nil : titles.joined(separator: ", ")

    case .text:
        let text = value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text

    case .number:
        if case .number(let number) = value {
            return number.rounded(.towardZero) == number ? String(Int(number)) : String(number)
        }
        let text = value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text

    case .boolean:
        if let flag = value.boolValue {
            return flag ? "true" : "false"
        }
        return nil
    }
}
