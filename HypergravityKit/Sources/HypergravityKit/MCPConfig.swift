import Foundation

nonisolated enum MCPTransport: Equatable, Sendable {
    case stdio(command: String, args: [String], env: [String: String])
    case http(url: String, headers: [String: String])
}

nonisolated enum MCPServerFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case local
    case remote

    var id: String { rawValue }
}

nonisolated struct MCPServerEntry: Identifiable, Equatable, Sendable {
    let id: String
    let transport: MCPTransport
    let isDisabled: Bool

    var name: String { id }
    var isEnabled: Bool { !isDisabled }

    var isLocal: Bool {
        switch transport {
        case .stdio: true
        case .http: false
        }
    }

    var summaryText: String {
        switch transport {
        case .stdio(let command, let args, _):
            ([command] + args)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        case .http(let url, _):
            url
        }
    }
}

/// agy のグローバル MCP 設定ファイル（`~/.gemini/config/mcp_config.json`）のパス。
nonisolated func mcpConfigFileURL(
    homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
) -> URL {
    URL(fileURLWithPath: homeDirectory)
        .appendingPathComponent(".gemini", isDirectory: true)
        .appendingPathComponent("config", isDirectory: true)
        .appendingPathComponent("mcp_config.json")
}

/// 1 つの `mcp_config.json` から読み込んだ MCP サーバーの一覧。
/// agy はグローバルの `mcp_config.json` と、プラグインごとの `mcp_config.json` を読む。`plugin` が nil ならグローバル設定。
nonisolated struct MCPConfigSection: Identifiable, Equatable, Sendable {
    let plugin: AgyPlugin?
    let configURL: URL
    var servers: [MCPServerEntry]
    let loadError: String?

    var id: URL { configURL }
    var isEnabled: Bool { plugin?.enabled ?? true }
}

/// `agy plugin list --json` が返すプラグイン 1 件。
nonisolated struct AgyPlugin: Decodable, Equatable, Sendable {
    let name: String
    let enabled: Bool
    let path: String

    var mcpConfigURL: URL {
        URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("mcp_config.json")
    }
}

/// `mcp_config.json` の生データを `MCPServerEntry` の一覧（名前順）に変換する純粋関数。
/// agy と同じく、コメントや末尾のカンマを含む JSON5 を受け付ける。
nonisolated func parseMCPConfig(data: Data) throws -> [MCPServerEntry] {
    if let text = String(data: data, encoding: .utf8),
       text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return []
    }

    let decoder = JSONDecoder()
    decoder.allowsJSON5 = true
    let decoded = try decoder.decode(RawMCPConfigFile.self, from: data)
    guard let rawServers = decoded.mcpServers else {
        return []
    }

    var entries: [MCPServerEntry] = []
    entries.reserveCapacity(rawServers.count)

    for (name, raw) in rawServers {
        let transport: MCPTransport
        if let command = raw.command, !command.isEmpty {
            transport = .stdio(
                command: command,
                args: raw.args ?? [],
                env: raw.env ?? [:]
            )
        } else if let url = raw.url ?? raw.serverUrl, !url.isEmpty {
            transport = .http(
                url: url,
                headers: raw.headers ?? [:]
            )
        } else {
            continue
        }

        entries.append(
            MCPServerEntry(
                id: name,
                transport: transport,
                isDisabled: raw.disabled ?? false
            )
        )
    }

    return entries.sorted { lhs, rhs in
        lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
}

/// 副作用: `mcp_config.json` を読み込み、読み込みエラーはセクションに含めて返す。
nonisolated func loadMCPConfigSection(configURL: URL, plugin: AgyPlugin?) -> MCPConfigSection {
    var servers: [MCPServerEntry] = []
    var loadError: String?
    do {
        servers = try parseMCPConfig(data: Data(contentsOf: configURL))
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
        loadError = error.localizedDescription
    }
    if let plugin {
        // agy に合わせ、プラグインの MCP サーバー名を `<plugin>_<server>` で表示する
        servers = servers.map { MCPServerEntry(id: "\(plugin.name)_\($0.id)", transport: $0.transport, isDisabled: $0.isDisabled) }
    }
    return MCPConfigSection(plugin: plugin, configURL: configURL, servers: servers, loadError: loadError)
}

/// `agy plugin list --json` の出力をプラグインの一覧（名前順）に変換する純粋関数。
nonisolated func parseAgyPluginList(data: Data) throws -> [AgyPlugin] {
    try JSONDecoder().decode([AgyPlugin].self, from: data)
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

/// 副作用: `agy plugin list --json` を実行し、agy が認識しているプラグインの一覧を返す。
/// プラグインの探索と有効・無効の判定は agy に任せる。
nonisolated func loadAgyPlugins(agyPath: String) async throws -> [AgyPlugin] {
    let output = try await runProcess(executablePath: agyPath, arguments: ["plugin", "list", "--json"])
    guard output.status == 0 else {
        throw ACPClientError.processTerminated(code: output.status, stderr: output.stderr)
    }
    return try parseAgyPluginList(data: Data(output.stdout.utf8))
}

/// 種別フィルタと検索クエリで各セクションのサーバーを絞り込み、表示するものが無いセクションを除く純粋関数。
nonisolated func filterMCPConfigSections(
    _ sections: [MCPConfigSection],
    filter: MCPServerFilter,
    query: String
) -> [MCPConfigSection] {
    sections.compactMap { section in
        let servers = filterMCPServers(section.servers, filter: filter, query: query)
        guard !servers.isEmpty || section.loadError != nil else { return nil }
        var filtered = section
        filtered.servers = servers
        return filtered
    }
}

/// 種別フィルタと検索クエリで MCP サーバー一覧を絞り込む純粋関数。
nonisolated func filterMCPServers(
    _ servers: [MCPServerEntry],
    filter: MCPServerFilter,
    query: String
) -> [MCPServerEntry] {
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

    return servers.filter { server in
        let matchesFilter: Bool = switch filter {
        case .all: true
        case .local: server.isLocal
        case .remote: !server.isLocal
        }
        guard matchesFilter else { return false }

        guard !trimmedQuery.isEmpty else { return true }
        return server.name.localizedCaseInsensitiveContains(trimmedQuery)
            || server.summaryText.localizedCaseInsensitiveContains(trimmedQuery)
    }
}

nonisolated private struct RawMCPConfigFile: Decodable, Sendable {
    let mcpServers: [String: RawMCPServer]?
}

nonisolated private struct RawMCPServer: Decodable, Sendable {
    let command: String?
    let args: [String]?
    let env: [String: String]?
    let url: String?
    let serverUrl: String?
    let headers: [String: String]?
    let disabled: Bool?
}
