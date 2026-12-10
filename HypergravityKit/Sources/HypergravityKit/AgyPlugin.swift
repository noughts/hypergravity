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

nonisolated enum AgyPluginImportSource: String, CaseIterable, Identifiable, Sendable {
    case all
    case gemini
    case claude

    var id: String { rawValue }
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
    if let text = String(data: data, encoding: .utf8),
       text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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

/// 副作用: `agy plugin` サブコマンドを実行し、成功時は標準出力（空なら標準エラー出力）を返す。
@discardableResult
nonisolated func runAgyPluginCommand(
    _ command: AgyPluginCommand,
    agyPath: String
) async throws -> String {
    let output = try await runProcess(
        executablePath: agyPath,
        arguments: agyPluginArguments(for: command)
    )
    guard output.status == 0 else {
        let message = formatAgyPluginCommandOutput(output) ?? output.stderr
        throw ACPClientError.processTerminated(code: output.status, stderr: message)
    }
    return formatAgyPluginCommandOutput(output) ?? ""
}

/// 副作用: `agy plugin list --json` を実行し、agy が認識しているプラグインの一覧を返す。
/// プラグインの探索と有効・無効の判定は agy に任せる。
nonisolated func loadAgyPlugins(agyPath: String) async throws -> [AgyPlugin] {
    let output = try await runProcess(
        executablePath: agyPath,
        arguments: agyPluginArguments(for: .list)
    )
    guard output.status == 0 else {
        throw ACPClientError.processTerminated(code: output.status, stderr: output.stderr)
    }
    return try parseAgyPluginList(data: Data(output.stdout.utf8))
}
