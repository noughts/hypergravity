import Foundation
import Testing
@testable import HypergravityKit

struct MCPConfigTests {
    private func makeTempHome() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hg-mcp-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func fileURLPointsToGeminiMCPConfigInHome() {
        #expect(
            mcpConfigFileURL(homeDirectory: "/Users/me").path
                == "/Users/me/.gemini/config/mcp_config.json"
        )
    }

    @Test func parseMCPConfigHandlesStdioHttpLegacyServerUrlDisabledAndSorting() throws {
        let json = """
        {
          "mcpServers": {
            "xcode": {
              "command": "xcrun",
              "args": ["mcpbridge"],
              "env": {"FOO": "bar"},
              "disabled": false
            },
            "context7": {
              "url": "https://mcp.context7.com/mcp",
              "headers": {"Authorization": "Bearer token"},
              "disabled": true
            },
            "legacy-remote": {
              "serverUrl": "https://legacy.example.com/mcp"
            }
          }
        }
        """

        let servers = try parseMCPConfig(data: Data(json.utf8))
        #expect(servers.map(\.name) == ["context7", "legacy-remote", "xcode"])

        let context7 = servers[0]
        #expect(context7.isLocal == false)
        #expect(context7.isEnabled == false)
        #expect(context7.summaryText == "https://mcp.context7.com/mcp")

        let legacy = servers[1]
        #expect(legacy.isLocal == false)
        #expect(legacy.isEnabled == true)
        #expect(legacy.summaryText == "https://legacy.example.com/mcp")

        let xcode = servers[2]
        #expect(xcode.isLocal == true)
        #expect(xcode.isEnabled == true)
        #expect(xcode.summaryText == "xcrun mcpbridge")
    }

    @Test func parseMCPConfigTreatsEmptyDataAndMissingServersAsEmpty() throws {
        #expect(try parseMCPConfig(data: Data()).isEmpty)
        #expect(try parseMCPConfig(data: Data("  \n\t ".utf8)).isEmpty)
        #expect(try parseMCPConfig(data: Data("{}".utf8)).isEmpty)
    }

    @Test func parseMCPConfigAcceptsCommentsAndTrailingCommas() throws {
        let json = """
        {
          // agy accepts comments and trailing commas
          "mcpServers": {
            "db": { "command": "${PLUGIN_ROOT}/bin/db", "args": ["--ro",], },
            /* remote */
            "web": { "url": "https://example.com/mcp" },
          },
        }
        """

        let servers = try parseMCPConfig(data: Data(json.utf8))
        #expect(servers.map(\.name) == ["db", "web"])
        #expect(servers[0].summaryText == "${PLUGIN_ROOT}/bin/db --ro")
    }

    @Test func loadMCPConfigSectionHandlesMissingValidAndInvalidFiles() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let url = mcpConfigFileURL(homeDirectory: home.path)

        let missing = loadMCPConfigSection(configURL: url, plugin: nil)
        #expect(missing.servers.isEmpty)
        #expect(missing.loadError == nil)

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try #"{ "mcpServers": { "xcode": { "command": "xcrun", "args": ["mcpbridge"] } } }"#
            .write(to: url, atomically: true, encoding: .utf8)

        let global = loadMCPConfigSection(configURL: url, plugin: nil)
        #expect(global.servers.map(\.name) == ["xcode"])
        #expect(global.loadError == nil)

        let plugin = loadMCPConfigSection(
            configURL: url,
            plugin: AgyPlugin(name: "kit", enabled: false, path: "/p/kit")
        )
        #expect(plugin.servers.map(\.name) == ["kit_xcode"])
        #expect(plugin.isEnabled == false)

        try "{ not json".write(to: url, atomically: true, encoding: .utf8)
        let invalid = loadMCPConfigSection(configURL: url, plugin: nil)
        #expect(invalid.servers.isEmpty)
        #expect(invalid.loadError != nil)
    }

    @Test func pluginMCPConfigURLPointsInsidePluginDirectory() {
        #expect(
            AgyPlugin(name: "kit", enabled: true, path: "/Users/me/.gemini/config/plugins/kit").mcpConfigURL.path
                == "/Users/me/.gemini/config/plugins/kit/mcp_config.json"
        )
    }

    @Test func parseAgyPluginListDecodesAndSortsByName() throws {
        let json = """
        [
          { "name": "zeta", "enabled": false, "path": "/p/zeta" },
          { "name": "alpha", "enabled": true, "path": "/p/alpha" }
        ]
        """
        #expect(try parseAgyPluginList(data: Data(json.utf8)) == [
            AgyPlugin(name: "alpha", enabled: true, path: "/p/alpha"),
            AgyPlugin(name: "zeta", enabled: false, path: "/p/zeta"),
        ])
        #expect(try parseAgyPluginList(data: Data("[]".utf8)).isEmpty)
    }

    @Test func loadAgyPluginsRunsPluginListAndReportsFailures() async throws {
        let dir = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: dir) }

        // agy の代わりに、受け取った引数を検証して JSON を返す実行ファイル
        let script = dir.appendingPathComponent("agy")
        try """
        #!/bin/sh
        [ "$*" = "plugin list --json" ] || exit 3
        echo '[{"name":"kit","enabled":true,"path":"/p/kit"}]'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        #expect(try await loadAgyPlugins(agyPath: script.path) == [
            AgyPlugin(name: "kit", enabled: true, path: "/p/kit"),
        ])

        let failing = dir.appendingPathComponent("agy-failing")
        try "#!/bin/sh\necho 'not signed in' >&2\nexit 2\n".write(to: failing, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failing.path)
        let error = await #expect(throws: ACPClientError.self) {
            try await loadAgyPlugins(agyPath: failing.path)
        }
        #expect(error?.localizedDescription.contains("not signed in") == true)
    }

    @Test func filterMCPConfigSectionsDropsSectionsWithoutMatchesButKeepsErrors() {
        let global = MCPConfigSection(
            plugin: nil,
            configURL: URL(fileURLWithPath: "/g/mcp_config.json"),
            servers: [
                MCPServerEntry(
                    id: "xcode",
                    transport: .stdio(command: "xcrun", args: ["mcpbridge"], env: [:]),
                    isDisabled: false
                ),
            ],
            loadError: nil
        )
        let plugin = MCPConfigSection(
            plugin: AgyPlugin(name: "kit", enabled: true, path: "/p/kit"),
            configURL: URL(fileURLWithPath: "/p/kit/mcp_config.json"),
            servers: [
                MCPServerEntry(
                    id: "kit_web",
                    transport: .http(url: "https://example.com/mcp", headers: [:]),
                    isDisabled: false
                ),
            ],
            loadError: nil
        )
        let emptyPlugin = MCPConfigSection(
            plugin: AgyPlugin(name: "rules-only", enabled: true, path: "/p/rules-only"),
            configURL: URL(fileURLWithPath: "/p/rules-only/mcp_config.json"),
            servers: [],
            loadError: nil
        )
        let broken = MCPConfigSection(
            plugin: AgyPlugin(name: "broken", enabled: true, path: "/p/broken"),
            configURL: URL(fileURLWithPath: "/p/broken/mcp_config.json"),
            servers: [],
            loadError: "invalid"
        )
        let sections = [global, plugin, emptyPlugin, broken]

        #expect(filterMCPConfigSections(sections, filter: .all, query: "").map(\.id) == [global.id, plugin.id, broken.id])
        #expect(filterMCPConfigSections(sections, filter: .remote, query: "").map(\.id) == [plugin.id, broken.id])
        let searched = filterMCPConfigSections(sections, filter: .all, query: "bridge")
        #expect(searched.map(\.id) == [global.id, broken.id])
        #expect(searched[0].servers.map(\.name) == ["xcode"])
    }

    @Test func filterMCPServersFiltersByTransportAndQuery() {
        let servers = [
            MCPServerEntry(
                id: "xcode",
                transport: .stdio(command: "xcrun", args: ["mcpbridge"], env: [:]),
                isDisabled: false
            ),
            MCPServerEntry(
                id: "context7",
                transport: .http(url: "https://mcp.context7.com/mcp", headers: [:]),
                isDisabled: false
            ),
        ]

        #expect(filterMCPServers(servers, filter: .all, query: "").map(\.name) == ["xcode", "context7"])
        #expect(filterMCPServers(servers, filter: .local, query: "").map(\.name) == ["xcode"])
        #expect(filterMCPServers(servers, filter: .remote, query: "").map(\.name) == ["context7"])
        #expect(filterMCPServers(servers, filter: .all, query: "BRIDGE").map(\.name) == ["xcode"])
        #expect(filterMCPServers(servers, filter: .all, query: "context7").map(\.name) == ["context7"])
        #expect(filterMCPServers(servers, filter: .local, query: "context7").isEmpty)
    }

    @Test func removeAgyMCPServerRunsMCPRemoveAndReportsFailures() async throws {
        let dir = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: dir) }

        let script = dir.appendingPathComponent("agy")
        try """
        #!/bin/sh
        [ "$#" -eq 3 ] && [ "$1" = "mcp" ] && [ "$2" = "remove" ] && [ "$3" = "xcode" ] || exit 3
        echo 'Removed MCP server "xcode"'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try await removeAgyMCPServer(name: "xcode", agyPath: script.path)

        let failing = dir.appendingPathComponent("agy-failing")
        try "#!/bin/sh\necho 'Error: MCP server \"missing\" not found' >&2\nexit 1\n"
            .write(to: failing, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failing.path)
        let error = await #expect(throws: ACPClientError.self) {
            try await removeAgyMCPServer(name: "missing", agyPath: failing.path)
        }
        #expect(error?.localizedDescription.contains("not found") == true)
    }

    @Test func parseMCPCommandArgumentsHandlesWhitespaceQuotesAndEscapes() {
        #expect(parseMCPCommandArguments("").isEmpty)
        #expect(parseMCPCommandArguments("   \t\n  ").isEmpty)
        #expect(
            parseMCPCommandArguments("-y @modelcontextprotocol/server-filesystem /work")
                == ["-y", "@modelcontextprotocol/server-filesystem", "/work"]
        )
        #expect(
            parseMCPCommandArguments(#"-f "/path/with spaces/file.db" 'single quoted' escaped\ arg"#)
                == ["-f", "/path/with spaces/file.db", "single quoted", "escaped arg"]
        )
        #expect(
            parseMCPCommandArguments(#"--empty "" ''"#)
                == ["--empty", "", ""]
        )
        #expect(
            parseMCPCommandArguments(#""say \"hi\"""#)
                == [#"say "hi""#]
        )
    }

    @Test func mcpKeyValueDictionaryTrimsKeysAndDropsEmptyKeys() {
        let pairs = [
            MCPServerKeyValue(key: "  FOO  ", value: "bar"),
            MCPServerKeyValue(key: "   ", value: "ignored"),
            MCPServerKeyValue(key: "EMPTY", value: ""),
            MCPServerKeyValue(key: "FOO", value: "updated"),
        ]
        #expect(mcpKeyValueDictionary(from: pairs) == ["FOO": "updated", "EMPTY": ""])
    }

    @Test func agyMCPAddArgumentsBuildsStdioAndHTTPCommandsWithSeparator() {
        #expect(
            agyMCPAddArguments(
                name: "fs",
                transport: .stdio(
                    command: "npx",
                    args: ["-y", "@modelcontextprotocol/server-filesystem", "/work"],
                    env: ["Z_VAR": "2", "A_VAR": "1", "": "ignored"]
                )
            ) == [
                "mcp", "add", "--type", "stdio",
                "--env", "A_VAR=1",
                "--env", "Z_VAR=2",
                "--", "fs", "npx", "-y", "@modelcontextprotocol/server-filesystem", "/work",
            ]
        )

        #expect(
            agyMCPAddArguments(
                name: "api",
                transport: .http(
                    url: "https://example.com/mcp",
                    headers: ["X-Custom": "val", "Authorization": "Bearer token", "": "ignored"]
                )
            ) == [
                "mcp", "add", "--type", "http",
                "--header", "Authorization: Bearer token",
                "--header", "X-Custom: val",
                "--", "api", "https://example.com/mcp",
            ]
        )
    }

    @Test func addAgyMCPServerRunsMCPAddAndReportsFailures() async throws {
        let dir = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: dir) }

        let logFile = dir.appendingPathComponent("args.txt")
        let script = dir.appendingPathComponent("agy")
        try """
        #!/bin/sh
        printf '%s\\n' "$@" > "\(logFile.path)"
        echo 'Added MCP server'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        try await addAgyMCPServer(
            name: "gh",
            transport: .stdio(command: "docker", args: ["run", "-i", "mcp"], env: ["TOKEN": "abc"]),
            agyPath: script.path
        )
        let recorded = try String(contentsOf: logFile, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .dropLast()
            .map(String.init)
        #expect(recorded == [
            "mcp", "add", "--type", "stdio",
            "--env", "TOKEN=abc",
            "--", "gh", "docker", "run", "-i", "mcp",
        ])

        let failing = dir.appendingPathComponent("agy-failing")
        try "#!/bin/sh\necho 'Error: invalid header format' >&2\nexit 1\n"
            .write(to: failing, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failing.path)
        let error = await #expect(throws: ACPClientError.self) {
            try await addAgyMCPServer(
                name: "api",
                transport: .http(url: "https://example.com/mcp", headers: [:]),
                agyPath: failing.path
            )
        }
        #expect(error?.localizedDescription.contains("invalid header format") == true)
    }
}
