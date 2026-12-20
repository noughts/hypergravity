import Foundation

nonisolated enum JSONRPCID: Hashable, Sendable, Codable {
    case int(Int)
    case string(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let intValue = try? container.decode(Int.self) {
            self = .int(intValue)
        } else if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
        } else {
            throw DecodingError.typeMismatch(
                JSONRPCID.self,
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Expected Int or String for JSON-RPC id"
                )
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        }
    }
}

nonisolated enum JSONValue: Equatable, Sendable, Codable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolValue = try? container.decode(Bool.self) {
            self = .bool(boolValue)
        } else if let intValue = try? container.decode(Int.self) {
            self = .number(Double(intValue))
        } else if let doubleValue = try? container.decode(Double.self) {
            self = .number(doubleValue)
        } else if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
        } else if let arrayValue = try? container.decode([JSONValue].self) {
            self = .array(arrayValue)
        } else if let objectValue = try? container.decode([String: JSONValue].self) {
            self = .object(objectValue)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .number(let value):
            if value.rounded(.towardZero) == value, value >= Double(Int.min), value <= Double(Int.max) {
                try container.encode(Int(value))
            } else {
                try container.encode(value)
            }
        case .bool(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        if case .number(let value) = self { return Int(value) }
        return nil
    }

    var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var prettyPrinted: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }
}

nonisolated struct ACPRPCError: Equatable, Sendable, Codable, LocalizedError {
    let code: Int
    let message: String

    var errorDescription: String? {
        String(localized: "ACP Error (\(code)): \(message)")
    }
}

nonisolated struct ACPSessionSummary: Identifiable, Equatable, Hashable, Sendable, Codable {
    let sessionId: String
    let cwd: String
    let title: String
    let updatedAt: String?
    let additionalDirectories: [String]

    init(
        sessionId: String,
        cwd: String,
        title: String,
        updatedAt: String?,
        additionalDirectories: [String] = []
    ) {
        self.sessionId = sessionId
        self.cwd = cwd
        self.title = title
        self.updatedAt = updatedAt
        self.additionalDirectories = additionalDirectories
    }

    var id: String { sessionId }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "Untitled Conversation") : trimmed
    }

    var folderName: String {
        URL(fileURLWithPath: cwd).lastPathComponent
    }
}

nonisolated struct ACPConfigChoice: Identifiable, Equatable, Hashable, Sendable, Codable {
    let value: String
    let name: String
    let description: String?

    var id: String { value }
}

nonisolated struct ACPConfigOption: Identifiable, Equatable, Hashable, Sendable, Codable {
    let id: String
    let name: String
    let category: String?
    let type: String?
    let currentValue: String
    let options: [ACPConfigChoice]
}

nonisolated struct ACPSlashCommand: Identifiable, Equatable, Hashable, Sendable, Codable {
    let name: String
    let description: String

    var id: String { name }
}

nonisolated struct ACPCost: Equatable, Sendable, Codable {
    let amount: Double
    let currency: String
}

nonisolated struct ACPUsage: Equatable, Sendable, Codable {
    let used: Int
    let size: Int
    let cost: ACPCost?

    init(used: Int, size: Int, cost: ACPCost? = nil) {
        self.used = used
        self.size = size
        self.cost = cost
    }
}

nonisolated struct ACPPromptUsage: Equatable, Sendable, Codable {
    let inputTokens: Int
    let outputTokens: Int
    let thoughtTokens: Int?
    let cachedReadTokens: Int?
    let cachedWriteTokens: Int?
    let totalTokens: Int

    init(
        inputTokens: Int,
        outputTokens: Int,
        thoughtTokens: Int? = nil,
        cachedReadTokens: Int? = nil,
        cachedWriteTokens: Int? = nil,
        totalTokens: Int
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.thoughtTokens = thoughtTokens
        self.cachedReadTokens = cachedReadTokens
        self.cachedWriteTokens = cachedWriteTokens
        self.totalTokens = totalTokens
    }
}

nonisolated struct ACPPromptResponse: Equatable, Sendable {
    let stopReason: String?
    let usage: ACPPromptUsage?

    init(stopReason: String? = nil, usage: ACPPromptUsage? = nil) {
        self.stopReason = stopReason
        self.usage = usage
    }
}

nonisolated struct ACPFileDiff: Equatable, Hashable, Sendable, Codable {
    let path: String
    let oldText: String?
    let newText: String
}

nonisolated struct ACPPermissionOption: Identifiable, Equatable, Hashable, Sendable, Codable {
    let optionId: String
    let name: String
    let kind: String?

    var id: String { optionId }

    var isAllow: Bool {
        if let kind {
            return kind.contains("allow")
        }
        return optionId.localizedCaseInsensitiveContains("allow")
    }
}

nonisolated struct ACPPermissionRequest: Identifiable, Equatable, Sendable {
    let requestID: JSONRPCID
    let sessionId: String
    let toolCallId: String
    let toolName: String
    let title: String
    let argsText: String
    let options: [ACPPermissionOption]

    var id: String {
        switch requestID {
        case .int(let value): return "int-\(value)"
        case .string(let value): return "str-\(value)"
        }
    }
}

nonisolated enum ToolCallStatus: Hashable, Sendable {
    case pending
    case inProgress
    case completed
    case failed
    case other(String)

    init(raw: String?) {
        switch raw {
        case "pending": self = .pending
        case "in_progress": self = .inProgress
        case "completed": self = .completed
        case "failed", "error", "cancelled": self = .failed
        case .some(let value): self = .other(value)
        case .none: self = .inProgress
        }
    }

    /// Some agents (e.g. agy) report `completed` for commands that exited non-zero,
    /// while putting the real result in `rawOutput.exit_code`. Trust that field.
    init(raw: String?, exitCode: Int?) {
        let base = ToolCallStatus(raw: raw)
        if base == .completed, let exitCode, exitCode != 0 {
            self = .failed
        } else {
            self = base
        }
    }

    var isActive: Bool {
        self == .pending || self == .inProgress
    }

    var label: String {
        switch self {
        case .pending: return String(localized: "Waiting")
        case .inProgress: return String(localized: "Running")
        case .completed: return String(localized: "Done")
        case .failed: return String(localized: "Failed")
        case .other(let value): return value
        }
    }
}

nonisolated struct ToolCallState: Identifiable, Equatable, Sendable {
    let toolCallId: String
    let name: String
    let title: String
    let kind: String?
    let status: ToolCallStatus
    let locations: [String]
    let diffs: [ACPFileDiff]
    let images: [ACPImageContent]
    /// ACP の `rawInput`(agy は旧形式の `args` にも同じ値を入れる)。
    let rawInput: JSONValue?
    let outputText: String?
    /// ライブ受信時の開始時刻（リプレイ時は `nil`）。
    let startedAt: Date?
    /// ライブ受信時の完了時刻（未完了またはリプレイ時は `nil`）。
    let completedAt: Date?

    init(
        toolCallId: String,
        name: String,
        title: String,
        kind: String?,
        status: ToolCallStatus,
        locations: [String] = [],
        diffs: [ACPFileDiff] = [],
        images: [ACPImageContent] = [],
        rawInput: JSONValue? = nil,
        outputText: String?,
        startedAt: Date? = nil,
        completedAt: Date? = nil
    ) {
        self.toolCallId = toolCallId
        self.name = name
        self.title = title
        self.kind = kind
        self.status = status
        self.locations = locations
        self.diffs = diffs
        self.images = images
        self.rawInput = rawInput
        self.outputText = outputText
        self.startedAt = startedAt
        self.completedAt = completedAt
    }

    var id: String { toolCallId }

    var inputText: String? {
        let text = formatToolArgs(rawInput)
        return text.isEmpty ? nil : text
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return name.isEmpty ? String(localized: "Tool Call") : name
    }
}

nonisolated struct PlanEntry: Identifiable, Equatable, Sendable {
    let id: String
    let content: String
    let status: String
}

nonisolated struct ACPPromptCapabilities: Equatable, Sendable {
    let image: Bool
    let audio: Bool
    let embeddedContext: Bool

    init(image: Bool = false, audio: Bool = false, embeddedContext: Bool = false) {
        self.image = image
        self.audio = audio
        self.embeddedContext = embeddedContext
    }
}

nonisolated struct ACPSessionCapabilities: Equatable, Sendable {
    let close: Bool
    let fork: Bool

    init(close: Bool = false, fork: Bool = false) {
        self.close = close
        self.fork = fork
    }
}

nonisolated struct ACPImageContent: Identifiable, Equatable, Sendable {
    let id: String
    let data: Data
    let mimeType: String
    let uri: String?
    let filename: String?

    init(
        id: String = UUID().uuidString,
        data: Data,
        mimeType: String,
        uri: String? = nil,
        filename: String? = nil
    ) {
        self.id = id
        self.data = data
        self.mimeType = mimeType
        self.uri = uri
        self.filename = filename
    }
}

nonisolated enum ACPContentBlock: Equatable, Sendable {
    case text(String)
    case image(ACPImageContent)
}

nonisolated enum ACPSessionUpdate: Equatable, Sendable {
    case userMessageChunk(ACPContentBlock)
    case agentMessageChunk(String)
    case agentThoughtChunk(String)
    case toolCall(ToolCallState)
    case toolCallUpdate(ToolCallState)
    case configOptionUpdate([ACPConfigOption])
    case availableCommandsUpdate([ACPSlashCommand])
    case usageUpdate(ACPUsage, turnUsage: ACPPromptUsage? = nil)
    case sessionInfoUpdate(title: String?, updatedAt: String? = nil)
    case currentModeUpdate(String)
    case plan([PlanEntry])
    case ignored(String)
}

nonisolated enum ACPIncomingMessage: Equatable, Sendable {
    case response(id: JSONRPCID, result: JSONValue?, error: ACPRPCError?)
    case permissionRequest(ACPPermissionRequest)
    case elicitationRequest(ACPElicitationRequest)
    case sessionUpdate(sessionId: String, update: ACPSessionUpdate)
    case unknown
}

// MARK: - Pure JSON-RPC Parsing

private nonisolated struct RawJSONRPCEnvelope: Decodable {
    let id: JSONRPCID?
    let method: String?
    let params: JSONValue?
    let result: JSONValue?
    let error: ACPRPCError?
}

nonisolated func parseACPMessage(from data: Data) -> ACPIncomingMessage? {
    guard let envelope = try? JSONDecoder().decode(RawJSONRPCEnvelope.self, from: data) else {
        return nil
    }

    // Response to a client request (has id, no method)
    if let id = envelope.id, envelope.method == nil {
        return .response(id: id, result: envelope.result, error: envelope.error)
    }

    // Server-initiated request (has both id and method)
    if let id = envelope.id, let method = envelope.method {
        if method == "session/request_permission",
           let params = envelope.params?.objectValue {
            return parsePermissionRequest(id: id, params: params).map { .permissionRequest($0) } ?? .unknown
        }
        if method == "elicitation/create",
           let params = envelope.params?.objectValue {
            return parseElicitationRequest(id: id, params: params).map { .elicitationRequest($0) } ?? .unknown
        }
        return .unknown
    }

    // Notification (has method, no id)
    if let method = envelope.method {
        if method == "session/update",
           let params = envelope.params?.objectValue,
           let sessionId = params["sessionId"]?.stringValue,
           let updateObj = params["update"]?.objectValue {
            let update = parseSessionUpdate(updateObj)
            return .sessionUpdate(sessionId: sessionId, update: update)
        }
        return .unknown
    }

    return .unknown
}

nonisolated func parsePromptCapabilities(from value: JSONValue?) -> ACPPromptCapabilities {
    let obj = value?.objectValue
    return ACPPromptCapabilities(
        image: obj?["image"]?.boolValue ?? false,
        audio: obj?["audio"]?.boolValue ?? false,
        embeddedContext: obj?["embeddedContext"]?.boolValue ?? false
    )
}

nonisolated func parseSessionCapabilities(from value: JSONValue?) -> ACPSessionCapabilities {
    let obj = value?.objectValue
    let supportsClose = obj?["close"].map { $0 != .null } ?? false
    let supportsFork = obj?["fork"].map { $0 != .null } ?? false
    return ACPSessionCapabilities(close: supportsClose, fork: supportsFork)
}

nonisolated func parsePromptUsage(from value: JSONValue?) -> ACPPromptUsage? {
    guard let usageObj = value?.objectValue,
          let inputTokens = usageObj["inputTokens"]?.intValue,
          let outputTokens = usageObj["outputTokens"]?.intValue,
          let totalTokens = usageObj["totalTokens"]?.intValue else {
        return nil
    }
    return ACPPromptUsage(
        inputTokens: inputTokens,
        outputTokens: outputTokens,
        thoughtTokens: usageObj["thoughtTokens"]?.intValue,
        cachedReadTokens: usageObj["cachedReadTokens"]?.intValue,
        cachedWriteTokens: usageObj["cachedWriteTokens"]?.intValue,
        totalTokens: totalTokens
    )
}

nonisolated func parsePromptResponse(from value: JSONValue?) -> ACPPromptResponse {
    guard let obj = value?.objectValue else {
        return ACPPromptResponse()
    }
    let stopReason = obj["stopReason"]?.stringValue
    let usage = parsePromptUsage(from: obj["usage"])
    return ACPPromptResponse(stopReason: stopReason, usage: usage)
}

nonisolated func buildPromptContentBlocks(
    text: String,
    images: [ACPImageContent]
) -> [ACPContentBlock] {
    var blocks: [ACPContentBlock] = images.map { .image($0) }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty {
        blocks.append(.text(trimmed))
    }
    return blocks
}

nonisolated func encodeContentBlock(_ block: ACPContentBlock) -> JSONValue {
    switch block {
    case .text(let text):
        return .object([
            "type": .string("text"),
            "text": .string(text)
        ])
    case .image(let image):
        var fields: [String: JSONValue] = [
            "type": .string("image"),
            "data": .string(image.data.base64EncodedString()),
            "mimeType": .string(image.mimeType)
        ]
        if let uri = image.uri, !uri.isEmpty {
            fields["uri"] = .string(uri)
        }
        return .object(fields)
    }
}

nonisolated func parseContentBlock(from value: JSONValue?) -> ACPContentBlock? {
    guard let obj = value?.objectValue else {
        if let text = value?.stringValue, !text.isEmpty {
            return .text(text)
        }
        return nil
    }

    if let nested = obj["content"], nested.objectValue != nil {
        return parseContentBlock(from: nested)
    }

    if obj["type"]?.stringValue == "image",
       let dataString = obj["data"]?.stringValue,
       let data = Data(base64Encoded: dataString),
       let mimeType = obj["mimeType"]?.stringValue, !mimeType.isEmpty {
        let uri = obj["uri"]?.stringValue
        let filename = uri.flatMap { URL(string: $0)?.lastPathComponent }
        return .image(ACPImageContent(data: data, mimeType: mimeType, uri: uri, filename: filename))
    }

    if let text = obj["text"]?.stringValue {
        return .text(text)
    }

    return nil
}

nonisolated func parseConfigOptions(from value: JSONValue?) -> [ACPConfigOption] {
    guard let array = value?.arrayValue else { return [] }
    return array.compactMap { item -> ACPConfigOption? in
        guard let obj = item.objectValue,
              let id = obj["id"]?.stringValue,
              let name = obj["name"]?.stringValue,
              let currentValue = obj["currentValue"]?.stringValue else {
            return nil
        }
        let choices: [ACPConfigChoice] = (obj["options"]?.arrayValue ?? []).compactMap { choiceVal in
            guard let cObj = choiceVal.objectValue,
                  let val = cObj["value"]?.stringValue,
                  let cName = cObj["name"]?.stringValue else {
                return nil
            }
            return ACPConfigChoice(
                value: val,
                name: cName,
                description: cObj["description"]?.stringValue
            )
        }
        return ACPConfigOption(
            id: id,
            name: name,
            category: obj["category"]?.stringValue,
            type: obj["type"]?.stringValue,
            currentValue: currentValue,
            options: choices
        )
    }
}

private nonisolated func parsePermissionRequest(
    id: JSONRPCID,
    params: [String: JSONValue]
) -> ACPPermissionRequest? {
    let sessionId = params["sessionId"]?.stringValue ?? ""
    let toolCallObj = params["toolCall"]?.objectValue ?? [:]
    let toolCallId = toolCallObj["toolCallId"]?.stringValue ?? ""
    let toolName = toolCallObj["name"]?.stringValue ?? "tool"
    let title = toolCallObj["title"]?.stringValue ?? toolName

    let argsValue = toolCallObj["rawInput"] ?? toolCallObj["args"]
    let argsText = formatToolArgs(argsValue)

    let options: [ACPPermissionOption] = (params["options"]?.arrayValue ?? []).compactMap { val in
        guard let obj = val.objectValue,
              let optionId = obj["optionId"]?.stringValue,
              let name = obj["name"]?.stringValue else {
            return nil
        }
        return ACPPermissionOption(
            optionId: optionId,
            name: name,
            kind: obj["kind"]?.stringValue
        )
    }

    return ACPPermissionRequest(
        requestID: id,
        sessionId: sessionId,
        toolCallId: toolCallId,
        toolName: toolName,
        title: title,
        argsText: argsText,
        options: options
    )
}

private nonisolated func parseSessionUpdate(_ obj: [String: JSONValue]) -> ACPSessionUpdate {
    let kind = obj["sessionUpdate"]?.stringValue ?? ""
    switch kind {
    case "user_message_chunk":
        guard let block = parseContentBlock(from: obj["content"]) else {
            return .ignored("user_message_chunk")
        }
        return .userMessageChunk(block)

    case "agent_message_chunk":
        let text = extractTextContent(from: obj["content"])
        return .agentMessageChunk(text)

    case "agent_thought_chunk":
        let text = extractTextContent(from: obj["content"])
        return .agentThoughtChunk(text)

    case "tool_call":
        return .toolCall(parseToolCall(obj))

    case "tool_call_update":
        return .toolCallUpdate(parseToolCall(obj))

    case "config_option_update":
        return .configOptionUpdate(parseConfigOptions(from: obj["configOptions"]))

    case "available_commands_update":
        let commands: [ACPSlashCommand] = (obj["availableCommands"]?.arrayValue ?? []).compactMap { val in
            guard let cObj = val.objectValue,
                  let name = cObj["name"]?.stringValue else {
                return nil
            }
            return ACPSlashCommand(
                name: name,
                description: cObj["description"]?.stringValue ?? ""
            )
        }
        return .availableCommandsUpdate(commands)

    case "usage_update":
        let used = obj["used"]?.intValue ?? 0
        let size = obj["size"]?.intValue ?? 0
        let cost: ACPCost? = obj["cost"]?.objectValue.flatMap { costObj in
            guard let amount = costObj["amount"]?.doubleValue,
                  let currency = costObj["currency"]?.stringValue,
                  !currency.isEmpty else {
                return nil
            }
            return ACPCost(amount: amount, currency: currency)
        }
        let turnUsage = parsePromptUsage(
            from: obj["_meta"]?.objectValue?["antigravity"]?.objectValue?["turnUsage"]
        )
        return .usageUpdate(ACPUsage(used: used, size: size, cost: cost), turnUsage: turnUsage)

    case "session_info_update":
        return .sessionInfoUpdate(
            title: obj["title"]?.stringValue,
            updatedAt: obj["updatedAt"]?.stringValue
        )

    case "current_mode_update":
        return .currentModeUpdate(obj["currentModeId"]?.stringValue ?? "")

    case "plan":
        let entries: [PlanEntry] = (obj["entries"]?.arrayValue ?? []).enumerated().compactMap { index, val in
            guard let eObj = val.objectValue,
                  let content = eObj["content"]?.stringValue else {
                return nil
            }
            return PlanEntry(
                id: "\(index)-\(content.prefix(24))",
                content: content,
                status: eObj["status"]?.stringValue ?? "pending"
            )
        }
        return .plan(entries)

    default:
        return .ignored(kind)
    }
}

private nonisolated func parseToolCall(_ obj: [String: JSONValue]) -> ToolCallState {
    let toolCallId = obj["toolCallId"]?.stringValue ?? UUID().uuidString
    let name = obj["name"]?.stringValue ?? ""
    let title = obj["title"]?.stringValue ?? name
    let kind = obj["kind"]?.stringValue
    let status = ToolCallStatus(
        raw: obj["status"]?.stringValue,
        exitCode: obj["rawOutput"]?.objectValue?["exit_code"]?.intValue
    )
    let locations: [String] = (obj["locations"]?.arrayValue ?? []).compactMap { item in
        let path = item.objectValue?["path"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (path?.isEmpty == false) ? path : nil
    }
    let diffs = extractToolDiffs(from: obj)
    let images = extractToolImages(from: obj)

    let outputText = extractToolOutput(from: obj)

    return ToolCallState(
        toolCallId: toolCallId,
        name: name,
        title: title,
        kind: kind,
        status: status,
        locations: locations,
        diffs: diffs,
        images: images,
        rawInput: obj["rawInput"] ?? obj["args"],
        outputText: outputText
    )
}

private nonisolated func extractToolDiffs(from obj: [String: JSONValue]) -> [ACPFileDiff] {
    guard let contentArray = obj["content"]?.arrayValue else { return [] }
    return contentArray.compactMap { item -> ACPFileDiff? in
        guard let itemObj = item.objectValue,
              itemObj["type"]?.stringValue == "diff",
              let rawPath = itemObj["path"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPath.isEmpty,
              let newText = itemObj["newText"]?.stringValue else {
            return nil
        }
        return ACPFileDiff(
            path: rawPath,
            oldText: itemObj["oldText"]?.stringValue,
            newText: newText
        )
    }
}

private nonisolated func extractToolImages(from obj: [String: JSONValue]) -> [ACPImageContent] {
    guard let contentArray = obj["content"]?.arrayValue else { return [] }
    return contentArray.compactMap { item -> ACPImageContent? in
        guard case .image(let image) = parseContentBlock(from: item) else {
            return nil
        }
        return image
    }
}

private nonisolated func extractTextContent(from value: JSONValue?) -> String {
    guard let obj = value?.objectValue else {
        return value?.stringValue ?? ""
    }
    if let text = obj["text"]?.stringValue {
        return text
    }
    if let nested = obj["content"]?.objectValue, let text = nested["text"]?.stringValue {
        return text
    }
    return ""
}

private nonisolated func extractToolOutput(from obj: [String: JSONValue]) -> String? {
    if let contentArray = obj["content"]?.arrayValue {
        let chunks = contentArray.compactMap { item -> String? in
            let text = extractTextContent(from: item)
            return text.isEmpty ? nil : text
        }
        if !chunks.isEmpty {
            return chunks.joined(separator: "\n")
        }
    }
    if let rawOutput = obj["rawOutput"] {
        switch rawOutput {
        case .null:
            return nil
        case .object(let dict) where dict.isEmpty:
            return nil
        case .array(let array) where array.isEmpty:
            return nil
        default:
            break
        }
        if let outputStr = rawOutput.objectValue?["output"]?.stringValue, !outputStr.isEmpty {
            return outputStr
        }
        let formatted = rawOutput.prettyPrinted
        return formatted.isEmpty ? nil : formatted
    }
    return nil
}

/// ツール入力（`rawInput`）から `CommandLine` 文字列を取り出す。
nonisolated func commandLine(from rawInput: JSONValue?) -> String? {
    guard let commandLine = rawInput?.objectValue?["CommandLine"]?.stringValue,
          !commandLine.isEmpty else {
        return nil
    }
    return commandLine
}

private nonisolated func formatToolArgs(_ value: JSONValue?) -> String {
    guard let value else { return "" }
    if let commandLine = commandLine(from: value) {
        return commandLine
    }
    return value.prettyPrinted
}
