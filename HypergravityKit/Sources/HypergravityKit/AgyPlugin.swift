import Foundation

/// `agy plugin list --json` が返すプラグイン 1 件。
nonisolated struct AgyPlugin: Identifiable, Decodable, Equatable, Sendable {
    let name: String
    let enabled: Bool
    let path: String
    let version: String?
    let source: String?

    var id: String { name }

    var mcpConfigURL: URL {
        URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("mcp_config.json")
    }

    var hooksConfigURL: URL {
        URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("hooks.json")
    }

    init(
        name: String,
        enabled: Bool,
        path: String,
        version: String? = nil,
        source: String? = nil
    ) {
        self.name = name
        self.enabled = enabled
        self.path = path
        self.version = version
        self.source = source
    }
}

nonisolated enum AgyPluginFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case enabled
    case disabled

    var id: String { rawValue }
}

nonisolated enum AgyPluginImportSource: String, Sendable {
    case all
    case gemini
    case claude
}

nonisolated enum AgyPluginCommand: Equatable, Sendable {
    case list
    case install(target: String)
    case uninstall(name: String)
    case enable(name: String)
    case disable(name: String)
    case importPlugins(source: AgyPluginImportSource)
}

/// `agy` CLI に渡す `plugin` サブコマンド引数を組み立てる純粋関数。
nonisolated func agyPluginArguments(for command: AgyPluginCommand) -> [String] {
    switch command {
    case .list:
        ["plugin", "list", "--json"]
    case .install(let target):
        ["plugin", "install", target]
    case .uninstall(let name):
        ["plugin", "uninstall", name]
    case .enable(let name):
        ["plugin", "enable", name]
    case .disable(let name):
        ["plugin", "disable", name]
    case .importPlugins(let source):
        switch source {
        case .all:
            ["plugin", "import"]
        case .gemini:
            ["plugin", "import", "gemini"]
        case .claude:
            ["plugin", "import", "claude"]
        }
    }
}

/// インストール対象の入力文字列を正規化し、空なら nil を返す純粋関数。
nonisolated func normalizedPluginInstallTarget(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

/// `agy plugin list --json` の出力をプラグインの一覧（名前順）に変換する純粋関数。
nonisolated func parseAgyPluginList(data: Data) throws -> [AgyPlugin] {
    if data.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) {
        return []
    }
    return try JSONDecoder().decode([AgyPlugin].self, from: data)
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

/// 状態フィルタと検索クエリでプラグイン一覧を絞り込む純粋関数。
nonisolated func filterAgyPlugins(
    _ plugins: [AgyPlugin],
    filter: AgyPluginFilter,
    query: String
) -> [AgyPlugin] {
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

    return plugins.filter { plugin in
        let matchesFilter: Bool = switch filter {
        case .all: true
        case .enabled: plugin.enabled
        case .disabled: !plugin.enabled
        }
        guard matchesFilter else { return false }

        guard !trimmedQuery.isEmpty else { return true }
        if plugin.name.localizedCaseInsensitiveContains(trimmedQuery)
            || plugin.path.localizedCaseInsensitiveContains(trimmedQuery) {
            return true
        }
        if let source = plugin.source, source.localizedCaseInsensitiveContains(trimmedQuery) {
            return true
        }
        if let version = plugin.version, version.localizedCaseInsensitiveContains(trimmedQuery) {
            return true
        }
        return false
    }
}

/// `agy plugin` サブコマンドの出力から表示用メッセージを取り出す純粋関数。
nonisolated func formatAgyPluginCommandOutput(_ output: ProcessOutput) -> String? {
    let stdout = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    let stderr = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    if output.status != 0 {
        if !stderr.isEmpty { return stderr }
        if !stdout.isEmpty { return stdout }
        return nil
    }
    if !stdout.isEmpty { return stdout }
    if !stderr.isEmpty { return stderr }
    return nil
}

/// 副作用: `agy plugin` サブコマンドを実行し、非ゼロ終了時はエラーを投げる。
nonisolated private func runAgyPluginProcess(
    _ command: AgyPluginCommand,
    agyPath: String
) async throws -> ProcessOutput {
    let output = try await runProcess(
        executablePath: agyPath,
        arguments: agyPluginArguments(for: command)
    )
    guard output.status == 0 else {
        let message = formatAgyPluginCommandOutput(output) ?? output.stderr
        throw ACPClientError.processTerminated(code: output.status, stderr: message)
    }
    return output
}

/// 副作用: `agy plugin` サブコマンドを実行し、成功時は標準出力（空なら標準エラー出力）を返す。
@discardableResult
nonisolated func runAgyPluginCommand(
    _ command: AgyPluginCommand,
    agyPath: String
) async throws -> String {
    let output = try await runAgyPluginProcess(command, agyPath: agyPath)
    return formatAgyPluginCommandOutput(output) ?? ""
}

/// 副作用: `agy plugin list --json` を実行し、agy が認識しているプラグインの一覧を返す。
/// プラグインの探索と有効・無効の判定は agy に任せる。
nonisolated func loadAgyPlugins(agyPath: String) async throws -> [AgyPlugin] {
    let output = try await runAgyPluginProcess(.list, agyPath: agyPath)
    return try parseAgyPluginList(data: Data(output.stdout.utf8))
}

/// プラグインの `hooks.json`（ネイティブ形式または Agent Plugins 1.1.0 portable 形式）に定義されたフック 1 件。
nonisolated struct AgyPluginHookEntry: Identifiable, Equatable, Sendable {
    let id: String
    let event: String
    let name: String?
    let matcher: String?
    let command: String
    let enabled: Bool

    init(
        id: String,
        event: String,
        name: String? = nil,
        matcher: String? = nil,
        command: String,
        enabled: Bool = true
    ) {
        self.id = id
        self.event = event
        self.name = name
        self.matcher = matcher
        self.command = command
        self.enabled = enabled
    }
}

/// `hooks.json` の生データを `AgyPluginHookEntry` 一覧に変換する純粋関数。
/// - ネイティブ形式: `{ "<hook-name>": { "enabled"?: Bool, "<event>": [{ "matcher"?: String, "hooks": [{ "command": String }] }] } }`
/// - Agent Plugins 1.1.0 portable 形式: `{ "hooks": { "<event>": [{ "command": String, "args"?: [String] }] } }`
nonisolated func parseAgyPluginHooks(data: Data) throws -> [AgyPluginHookEntry] {
    if data.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) {
        return []
    }

    let decoder = JSONDecoder()
    decoder.allowsJSON5 = true
    guard let root = try decoder.decode(JSONValue.self, from: data).objectValue else {
        return []
    }

    var entries: [AgyPluginHookEntry] = []

    // Portable format (Agent Plugins 1.1.0): top-level "hooks" maps event -> [handler]
    if let portableHooks = root["hooks"]?.objectValue {
        for event in portableHooks.keys.sorted() {
            guard let handlers = portableHooks[event]?.arrayValue else { continue }
            entries.append(
                contentsOf: parseHookHandlers(
                    handlers,
                    idPrefix: "portable:\(event)",
                    event: event,
                    name: nil,
                    matcher: nil,
                    enabled: true
                )
            )
        }
    }

    // Native format: top-level "<hook-name>" maps event -> [{ matcher?, hooks: [handler] }]
    for hookName in root.keys.sorted() where hookName != "$schema" && hookName != "hooks" {
        guard let hookDef = root[hookName]?.objectValue else { continue }
        entries.append(contentsOf: parseNativeHookDefinition(name: hookName, definition: hookDef))
    }

    return entries
}

private nonisolated func parseNativeHookDefinition(
    name: String,
    definition: [String: JSONValue]
) -> [AgyPluginHookEntry] {
    let isEnabled = definition["enabled"]?.boolValue ?? true
    var entries: [AgyPluginHookEntry] = []

    for event in definition.keys.sorted() where event != "enabled" {
        guard let groups = definition[event]?.arrayValue else { continue }
        for (groupIndex, groupValue) in groups.enumerated() {
            guard let group = groupValue.objectValue,
                  let nestedHooks = group["hooks"]?.arrayValue else {
                continue
            }
            entries.append(
                contentsOf: parseHookHandlers(
                    nestedHooks,
                    idPrefix: "native:\(name):\(event):\(groupIndex)",
                    event: event,
                    name: name,
                    matcher: group["matcher"]?.stringValue,
                    enabled: isEnabled
                )
            )
        }
    }

    return entries
}

private nonisolated func parseHookHandlers(
    _ handlers: [JSONValue],
    idPrefix: String,
    event: String,
    name: String?,
    matcher: String?,
    enabled: Bool
) -> [AgyPluginHookEntry] {
    handlers.enumerated().compactMap { index, handlerValue in
        guard let handler = handlerValue.objectValue,
              let command = formatHookCommand(handler) else {
            return nil
        }
        return AgyPluginHookEntry(
            id: "\(idPrefix):\(index)",
            event: event,
            name: name,
            matcher: matcher,
            command: command,
            enabled: enabled
        )
    }
}

private nonisolated func formatHookCommand(_ handler: [String: JSONValue]) -> String? {
    guard let command = handler["command"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
          !command.isEmpty else {
        return nil
    }
    let args = (handler["args"]?.arrayValue ?? []).compactMap { $0.stringValue }
    if args.isEmpty {
        return command
    }
    return ([command] + args).joined(separator: " ")
}

/// 副作用: プラグインの `hooks.json` を読み込み、存在しない・読めない場合は空配列を返す。
nonisolated func loadAgyPluginHooks(for plugin: AgyPlugin) -> [AgyPluginHookEntry] {
    guard let data = try? Data(contentsOf: plugin.hooksConfigURL) else {
        return []
    }
    return (try? parseAgyPluginHooks(data: data)) ?? []
}
