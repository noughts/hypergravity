import Foundation

// ACP elicitation（form モード）: https://agentclientprotocol.com/protocol/v1/elicitation
// Agent が `elicitation/create` で送ってきた requestedSchema を UI 用のフィールドに変換し、
// ユーザーの入力を schema に沿った `content` に戻すだけの純粋関数群。

nonisolated struct ElicitationOption: Identifiable, Equatable, Sendable {
    let value: String
    let title: String

    var id: String { value }
}

nonisolated func isRecommendedElicitationOption(_ option: ElicitationOption) -> Bool {
    option.title.localizedCaseInsensitiveContains("(recommended)")
}

nonisolated enum ElicitationSingleSelectChoice: Hashable, Sendable {
    case option(String)
    case other
}

nonisolated enum ElicitationPageItem: Identifiable, Equatable, Sendable {
    case field(ElicitationField)
    case singleSelectWithOther(select: ElicitationField, options: [ElicitationOption], other: ElicitationField)

    var id: String {
        switch self {
        case .field(let field):
            field.id
        case .singleSelectWithOther(let select, _, _):
            select.id
        }
    }
}

nonisolated enum ElicitationFieldKind: Equatable, Sendable {
    case text
    case number(isInteger: Bool)
    case boolean
    case singleSelect([ElicitationOption])
    case multiSelect([ElicitationOption])
}

nonisolated struct ElicitationField: Identifiable, Equatable, Sendable {
    let name: String
    let title: String?
    let description: String?
    let isRequired: Bool
    let kind: ElicitationFieldKind
    let defaultValue: JSONValue?

    var id: String { name }
    var label: String { title ?? name }
}

nonisolated struct ElicitationPage: Identifiable, Equatable, Sendable {
    let fields: [ElicitationField]
    let items: [ElicitationPageItem]

    init(fields: [ElicitationField]) {
        self.fields = fields
        self.items = groupElicitationPageItems(fields)
    }

    var id: String { fields.first?.name ?? "" }
}

private nonisolated func otherFieldBaseName(_ name: String) -> String? {
    let otherSuffix = "_other"
    guard name.hasSuffix(otherSuffix) else { return nil }
    return String(name.dropLast(otherSuffix.count))
}

/// ページ内のフィールドから、optional な単一選択と対応する `_other` テキスト入力のペアを 1 項目にまとめる。
nonisolated func groupElicitationPageItems(_ fields: [ElicitationField]) -> [ElicitationPageItem] {
    var otherByBaseName: [String: ElicitationField] = [:]
    for field in fields where field.kind == .text && !field.isRequired {
        if let baseName = otherFieldBaseName(field.name) {
            otherByBaseName[baseName] = field
        }
    }

    var pairedOtherNames: Set<String> = []
    var items: [ElicitationPageItem] = []
    for field in fields {
        if pairedOtherNames.contains(field.name) {
            continue
        }
        if case .singleSelect(let options) = field.kind,
           !field.isRequired,
           let other = otherByBaseName[field.name] {
            pairedOtherNames.insert(other.name)
            items.append(.singleSelectWithOther(select: field, options: options, other: other))
        } else {
            items.append(.field(field))
        }
    }
    return items
}

/// 質問ごとにフィールドをページへまとめる。
/// agy の `ask_question` が生成する `qN` と `qN_other` のペアは 1 つの質問として同一ページに収める。
nonisolated func groupElicitationFields(_ fields: [ElicitationField]) -> [ElicitationPage] {
    let names = Set(fields.map(\.name))
    var grouped: [[ElicitationField]] = []
    var indexByBaseName: [String: Int] = [:]

    for field in fields {
        if let baseName = otherFieldBaseName(field.name),
           names.contains(baseName),
           let pageIndex = indexByBaseName[baseName] {
            grouped[pageIndex].append(field)
            continue
        }
        indexByBaseName[field.name] = grouped.count
        grouped.append([field])
    }

    return grouped.map { ElicitationPage(fields: $0) }
}

nonisolated struct ACPElicitationRequest: Identifiable, Equatable, Sendable {
    let requestID: JSONRPCID
    let sessionId: String
    let message: String
    let fields: [ElicitationField]

    var id: JSONRPCID { requestID }
}

nonisolated enum ElicitationResponse: Equatable, Sendable {
    case accept([String: JSONValue])
    case decline
    case cancel
}

// MARK: - Parsing

/// form モードの `elicitation/create` だけを扱う。url モードは capability を宣言していないので届かない
nonisolated func parseElicitationRequest(
    id: JSONRPCID,
    params: [String: JSONValue]
) -> ACPElicitationRequest? {
    guard params["mode"]?.stringValue == "form",
          let schema = params["requestedSchema"]?.objectValue else {
        return nil
    }
    let required = Set((schema["required"]?.arrayValue ?? []).compactMap(\.stringValue))
    let properties = schema["properties"]?.objectValue ?? [:]
    // JSON オブジェクトはキー順を保持しないため、表示順は名前の自然順（q2 < q10）で安定させる
    let fields = properties.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { name in
        properties[name]?.objectValue.flatMap {
            parseElicitationField(name: name, schema: $0, isRequired: required.contains(name))
        }
    }
    return ACPElicitationRequest(
        requestID: id,
        sessionId: params["sessionId"]?.stringValue ?? "",
        message: params["message"]?.stringValue ?? "",
        fields: fields
    )
}

private nonisolated func parseElicitationField(
    name: String,
    schema: [String: JSONValue],
    isRequired: Bool
) -> ElicitationField? {
    let kind: ElicitationFieldKind
    switch schema["type"]?.stringValue {
    case "string":
        let options = parseEnumOptions(enumValues: schema["enum"], titled: schema["oneOf"])
        kind = options.isEmpty ? .text : .singleSelect(options)
    case "number":
        kind = .number(isInteger: false)
    case "integer":
        kind = .number(isInteger: true)
    case "boolean":
        kind = .boolean
    case "array":
        let items = schema["items"]?.objectValue ?? [:]
        let options = parseEnumOptions(enumValues: items["enum"], titled: items["anyOf"])
        guard !options.isEmpty else { return nil }
        kind = .multiSelect(options)
    default:
        return nil
    }
    return ElicitationField(
        name: name,
        title: schema["title"]?.stringValue,
        description: schema["description"]?.stringValue,
        isRequired: isRequired,
        kind: kind,
        defaultValue: schema["default"]
    )
}

/// 無題の `enum: [String]` と、表示名付きの `oneOf`/`anyOf: [{const, title}]` の両方を受け付ける
private nonisolated func parseEnumOptions(enumValues: JSONValue?, titled: JSONValue?) -> [ElicitationOption] {
    if let titled = titled?.arrayValue {
        return titled.compactMap { item in
            guard let obj = item.objectValue, let value = obj["const"]?.stringValue else { return nil }
            return ElicitationOption(value: value, title: obj["title"]?.stringValue ?? value)
        }
    }
    return (enumValues?.arrayValue ?? []).compactMap(\.stringValue).map {
        ElicitationOption(value: $0, title: $0)
    }
}

// MARK: - Form values

private nonisolated func singleSelectOtherPairs(
    in fields: [ElicitationField]
) -> [(select: ElicitationField, other: ElicitationField)] {
    groupElicitationPageItems(fields).compactMap { item in
        guard case .singleSelectWithOther(let select, _, let other) = item else { return nil }
        return (select, other)
    }
}

/// UI が保持する入力値の初期値。キーがない項目は未入力。数値は入力中のテキストとして .string で持つ
nonisolated func initialElicitationInputs(for fields: [ElicitationField]) -> [String: JSONValue] {
    let selectsWithNonEmptyOtherDefault = Set(
        singleSelectOtherPairs(in: fields)
            .filter { !($0.other.defaultValue?.stringValue ?? "").isEmpty }
            .map(\.select.name)
    )

    var inputs: [String: JSONValue] = [:]
    for field in fields {
        switch (field.kind, field.defaultValue) {
        case (.number, .number(let number)?):
            inputs[field.name] = .string(number.rounded(.towardZero) == number ? String(Int(number)) : String(number))
        case (.boolean, nil):
            inputs[field.name] = .bool(false)
        case (.singleSelect(let options), nil):
            if !selectsWithNonEmptyOtherDefault.contains(field.name),
               let recommended = options.first(where: isRecommendedElicitationOption) {
                inputs[field.name] = .string(recommended.value)
            }
        case (.multiSelect(let options), nil):
            let recommended = options.filter(isRecommendedElicitationOption).map { JSONValue.string($0.value) }
            if !recommended.isEmpty {
                inputs[field.name] = .array(recommended)
            }
        case (.number, _):
            break
        case (_, let value?):
            inputs[field.name] = value
        default:
            break
        }
    }
    return inputs
}

/// `singleSelectWithOther` ペアのうち、初期状態で「その他」を選択状態にする `select` フィールド名の集合
nonisolated func initialElicitationOtherSelections(
    for fields: [ElicitationField],
    inputs: [String: JSONValue]
) -> Set<String> {
    Set(
        singleSelectOtherPairs(in: fields)
            .filter { inputs[$0.select.name] == nil && !(inputs[$0.other.name]?.stringValue ?? "").isEmpty }
            .map(\.select.name)
    )
}

nonisolated func singleSelectChoice(
    for selectFieldName: String,
    inputs: [String: JSONValue],
    otherSelectedFields: Set<String>
) -> ElicitationSingleSelectChoice? {
    if otherSelectedFields.contains(selectFieldName) {
        return .other
    }
    return inputs[selectFieldName]?.stringValue.map(ElicitationSingleSelectChoice.option)
}

/// 入力値を schema に沿った `content` に変換する。必須項目の未入力や数値として読めない値があれば nil
nonisolated func elicitationContent(
    fields: [ElicitationField],
    inputs: [String: JSONValue]
) -> [String: JSONValue]? {
    let suppressedOtherNames = Set(
        singleSelectOtherPairs(in: fields)
            .filter { inputs[$0.select.name] != nil }
            .map(\.other.name)
    )

    var content: [String: JSONValue] = [:]
    for field in fields {
        var value = suppressedOtherNames.contains(field.name) ? nil : inputs[field.name]
        switch (field.kind, value) {
        case (.text, .string("")?):
            value = nil
        case (.number(let isInteger), .string(let text)?):
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                value = nil
            } else {
                guard let number = isInteger ? Int(trimmed).map(Double.init) : Double(trimmed) else { return nil }
                value = .number(number)
            }
        case (.multiSelect(let options), .array(let selected)?):
            // 選択順ではなく選択肢の順で送る
            value = selected.isEmpty ? nil : .array(options.map { .string($0.value) }.filter(selected.contains))
        default:
            break
        }
        if let value {
            content[field.name] = value
        } else if field.isRequired {
            return nil
        }
    }
    return content
}

nonisolated func encodeElicitationResult(_ response: ElicitationResponse) -> JSONValue {
    switch response {
    case .accept(let content):
        return .object(["action": .string("accept"), "content": .object(content)])
    case .decline:
        return .object(["action": .string("decline")])
    case .cancel:
        return .object(["action": .string("cancel")])
    }
}

// MARK: - Session queue

nonisolated func appendElicitationRequest(
    _ request: ACPElicitationRequest,
    to state: SessionState
) -> SessionState {
    if state.pendingElicitations.contains(where: { $0.id == request.id }) {
        return state
    }
    return state.updating(pendingElicitations: state.pendingElicitations + [request])
}

nonisolated func removeElicitationRequest(
    id: JSONRPCID,
    from state: SessionState
) -> SessionState {
    state.updating(pendingElicitations: state.pendingElicitations.filter { $0.id != id })
}
