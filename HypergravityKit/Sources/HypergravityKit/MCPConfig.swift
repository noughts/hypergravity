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

    var extraKeyCount: Int {
        switch transport {
        case .stdio(_, _, let env):
            env.count
        case .http(_, let headers):
            headers.count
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

/// `mcp_config.json` の生データを `MCPServerEntry` の一覧（名前順）に変換する純粋関数。
nonisolated func parseMCPConfig(data: Data) throws -> [MCPServerEntry] {
    if let text = String(data: data, encoding: .utf8),
       text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return []
    }

    let decoded = try JSONDecoder().decode(RawMCPConfigFile.self, from: data)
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

/// 副作用: `mcp_config.json` を読み込む。ファイルが無ければ空配列を返す。
nonisolated func loadMCPServers(at url: URL = mcpConfigFileURL()) throws -> [MCPServerEntry] {
    do {
        let data = try Data(contentsOf: url)
        return try parseMCPConfig(data: data)
    } catch CocoaError.fileReadNoSuchFile {
        return []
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
