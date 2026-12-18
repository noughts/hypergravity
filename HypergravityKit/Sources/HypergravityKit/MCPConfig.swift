import Foundation

nonisolated enum MCPTransport: Equatable, Sendable {
    case stdio(command: String, args: [String], env: [String: String])
    case http(url: String, headers: [String: String])

    var isLocal: Bool {
        switch self {
        case .stdio: true
        case .http: false
        }
    }
}

nonisolated enum MCPServerFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case local
    case remote

    var id: String { rawValue }

    func matches(_ transport: MCPTransport) -> Bool {
        switch self {
        case .all: true
        case .local: transport.isLocal
        case .remote: !transport.isLocal
        }
    }
}

nonisolated struct MCPServerEntry: Identifiable, Equatable, Sendable {
    let id: String
    let transport: MCPTransport
    let isDisabled: Bool

    var name: String { id }
    var isEnabled: Bool { !isDisabled }
    var isLocal: Bool { transport.isLocal }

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
        guard filter.matches(server.transport) else { return false }

        guard !trimmedQuery.isEmpty else { return true }
        return server.name.localizedCaseInsensitiveContains(trimmedQuery)
            || server.summaryText.localizedCaseInsensitiveContains(trimmedQuery)
    }
}

nonisolated struct MCPServerKeyValue: Identifiable, Equatable, Sendable {
    let id: UUID
    var key: String
    var value: String

    init(id: UUID = UUID(), key: String = "", value: String = "") {
        self.id = id
        self.key = key
        self.value = value
    }
}

/// 空白区切りの引数文字列を、クォート（`"`・`'`）とバックスラッシュエスケープに対応して分割する純粋関数。
nonisolated func parseMCPCommandArguments(_ input: String) -> [String] {
    var result: [String] = []
    var current = ""
    var hasToken = false
    var inSingleQuote = false
    var inDoubleQuote = false
    var isEscaping = false

    for character in input {
        if isEscaping {
            current.append(character)
            hasToken = true
            isEscaping = false
            continue
        }

        if inSingleQuote {
            if character == "'" {
                inSingleQuote = false
            } else {
                current.append(character)
            }
            continue
        }

        if inDoubleQuote {
            if character == "\\" {
                isEscaping = true
            } else if character == "\"" {
                inDoubleQuote = false
            } else {
                current.append(character)
            }
            continue
        }

        if character == "\\" {
            isEscaping = true
            hasToken = true
        } else if character == "'" {
            inSingleQuote = true
            hasToken = true
        } else if character == "\"" {
            inDoubleQuote = true
            hasToken = true
        } else if character.isWhitespace {
            if hasToken {
                result.append(current)
                current = ""
                hasToken = false
            }
        } else {
            current.append(character)
            hasToken = true
        }
    }

    if isEscaping {
        current.append("\\")
    }
    if hasToken {
        result.append(current)
    }
    return result
}

/// Key/Value 入力行の配列から、空キーを除いた辞書を組み立てる純粋関数。
nonisolated func mcpKeyValueDictionary(from pairs: [MCPServerKeyValue]) -> [String: String] {
    var result: [String: String] = [:]
    for pair in pairs {
        let key = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { continue }
        result[key] = pair.value
    }
    return result
}

/// `agy mcp add` に渡すコマンドライン引数を組み立てる純粋関数。
/// フラグの後ろに `--` を置くことで、`-` で始まるサーバー名やコマンド・引数も安全に渡せる。
nonisolated func agyMCPAddArguments(name: String, transport: MCPTransport) -> [String] {
    switch transport {
    case .stdio(let command, let args, let env):
        var arguments = ["mcp", "add", "--type", "stdio"]
        for key in env.keys.sorted() where !key.isEmpty {
            arguments.append(contentsOf: ["--env", "\(key)=\(env[key] ?? "")"])
        }
        arguments.append(contentsOf: ["--", name, command])
        arguments.append(contentsOf: args)
        return arguments

    case .http(let url, let headers):
        var arguments = ["mcp", "add", "--type", "http"]
        for key in headers.keys.sorted() where !key.isEmpty {
            arguments.append(contentsOf: ["--header", "\(key): \(headers[key] ?? "")"])
        }
        arguments.append(contentsOf: ["--", name, url])
        return arguments
    }
}

/// 副作用: `agy mcp add` を実行し、グローバル設定に MCP サーバーを追加・更新する。
nonisolated func addAgyMCPServer(name: String, transport: MCPTransport, agyPath: String) async throws {
    try await runAgyMCPCommand(
        arguments: agyMCPAddArguments(name: name, transport: transport),
        agyPath: agyPath
    )
}

/// 副作用: `agy mcp remove <name>` を実行し、グローバル設定から MCP サーバーを削除する。
nonisolated func removeAgyMCPServer(name: String, agyPath: String) async throws {
    try await runAgyMCPCommand(
        arguments: ["mcp", "remove", name],
        agyPath: agyPath
    )
}

nonisolated private func runAgyMCPCommand(arguments: [String], agyPath: String) async throws {
    let output = try await runProcess(
        executablePath: agyPath,
        arguments: arguments
    )
    guard output.status == 0 else {
        let stderr = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let stdout = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = !stderr.isEmpty ? stderr : stdout
        throw ACPClientError.processTerminated(code: output.status, stderr: message)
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
