import Foundation
import Testing
@testable import HypergravityKit

struct AgyPluginTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hg-agy-plugin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func agyPluginArgumentsBuildsExpectedSubcommands() {
        #expect(agyPluginArguments(for: .list) == ["plugin", "list", "--json"])
        #expect(agyPluginArguments(for: .install(target: "kit@default")) == ["plugin", "install", "kit@default"])
        #expect(agyPluginArguments(for: .uninstall(name: "kit")) == ["plugin", "uninstall", "kit"])
        #expect(agyPluginArguments(for: .enable(name: "kit")) == ["plugin", "enable", "kit"])
        #expect(agyPluginArguments(for: .disable(name: "kit")) == ["plugin", "disable", "kit"])
        #expect(agyPluginArguments(for: .importPlugins(source: .all)) == ["plugin", "import"])
        #expect(agyPluginArguments(for: .importPlugins(source: .gemini)) == ["plugin", "import", "gemini"])
        #expect(agyPluginArguments(for: .importPlugins(source: .claude)) == ["plugin", "import", "claude"])
    }

    @Test func normalizedPluginInstallTargetTrimsWhitespaceAndRejectsEmpty() {
        #expect(normalizedPluginInstallTarget("  kit@marketplace \n") == "kit@marketplace")
        #expect(normalizedPluginInstallTarget("/tmp/my-plugin") == "/tmp/my-plugin")
        #expect(normalizedPluginInstallTarget("") == nil)
        #expect(normalizedPluginInstallTarget("  \t\n ") == nil)
    }

    @Test func parseAgyPluginListDecodesOptionalMetadataAndEmptyInput() throws {
        let json = """
        [
          {
            "name": "zeta",
            "enabled": false,
            "version": "1.2.3",
            "source": "antigravity",
            "path": "/p/zeta"
          },
          {
            "name": "alpha",
            "enabled": true,
            "path": "/p/alpha"
          }
        ]
        """
        let plugins = try parseAgyPluginList(data: Data(json.utf8))
        #expect(plugins == [
            AgyPlugin(name: "alpha", enabled: true, path: "/p/alpha"),
            AgyPlugin(
                name: "zeta",
                enabled: false,
                path: "/p/zeta",
                version: "1.2.3",
                source: "antigravity"
            ),
        ])
        #expect(try parseAgyPluginList(data: Data()).isEmpty)
        #expect(try parseAgyPluginList(data: Data("  \n ".utf8)).isEmpty)
    }

    @Test func filterAgyPluginsFiltersByStateAndQuery() {
        let plugins = [
            AgyPlugin(
                name: "swift-kit",
                enabled: true,
                path: "/Users/me/.gemini/config/plugins/swift-kit",
                version: "2.0.0",
                source: "antigravity"
            ),
            AgyPlugin(
                name: "legacy-helper",
                enabled: false,
                path: "/Users/me/.gemini/config/plugins/legacy-helper",
                version: "0.9.1",
                source: "claude"
            ),
        ]

        #expect(filterAgyPlugins(plugins, filter: .all, query: "").map(\.name) == ["swift-kit", "legacy-helper"])
        #expect(filterAgyPlugins(plugins, filter: .enabled, query: "").map(\.name) == ["swift-kit"])
        #expect(filterAgyPlugins(plugins, filter: .disabled, query: "").map(\.name) == ["legacy-helper"])
        #expect(filterAgyPlugins(plugins, filter: .all, query: "SWIFT").map(\.name) == ["swift-kit"])
        #expect(filterAgyPlugins(plugins, filter: .all, query: "claude").map(\.name) == ["legacy-helper"])
        #expect(filterAgyPlugins(plugins, filter: .all, query: "2.0").map(\.name) == ["swift-kit"])
        #expect(filterAgyPlugins(plugins, filter: .enabled, query: "claude").isEmpty)
    }

    @Test func formatAgyPluginCommandOutputPrefersRelevantStream() {
        #expect(
            formatAgyPluginCommandOutput(ProcessOutput(status: 0, stdout: "  Installed\n", stderr: ""))
                == "Installed"
        )
        #expect(
            formatAgyPluginCommandOutput(ProcessOutput(status: 0, stdout: "  \n", stderr: "warn"))
                == "warn"
        )
        #expect(
            formatAgyPluginCommandOutput(ProcessOutput(status: 0, stdout: "", stderr: ""))
                == nil
        )
        #expect(
            formatAgyPluginCommandOutput(ProcessOutput(status: 1, stdout: "out", stderr: "  Error: failed\n"))
                == "Error: failed"
        )
        #expect(
            formatAgyPluginCommandOutput(ProcessOutput(status: 1, stdout: "out only", stderr: " "))
                == "out only"
        )
    }

    @Test func runAgyPluginCommandPassesArgumentsAndSurfacesErrors() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let script = dir.appendingPathComponent("agy")
        try """
        #!/bin/sh
        echo "ARGS:$*"
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        #expect(try await runAgyPluginCommand(.enable(name: "kit"), agyPath: script.path) == "ARGS:plugin enable kit")
        #expect(try await runAgyPluginCommand(.disable(name: "kit"), agyPath: script.path) == "ARGS:plugin disable kit")
        #expect(
            try await runAgyPluginCommand(.install(target: "/tmp/my-kit"), agyPath: script.path)
                == "ARGS:plugin install /tmp/my-kit"
        )
        #expect(
            try await runAgyPluginCommand(.uninstall(name: "kit"), agyPath: script.path)
                == "ARGS:plugin uninstall kit"
        )
        #expect(
            try await runAgyPluginCommand(.importPlugins(source: .gemini), agyPath: script.path)
                == "ARGS:plugin import gemini"
        )

        let failing = dir.appendingPathComponent("agy-fail")
        try """
        #!/bin/sh
        echo 'Error: plugin "missing" not found' >&2
        exit 1
        """.write(to: failing, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failing.path)

        let error = await #expect(throws: ACPClientError.self) {
            try await runAgyPluginCommand(.enable(name: "missing"), agyPath: failing.path)
        }
        #expect(error?.localizedDescription.contains("missing") == true)
    }

    @Test func parseAgyPluginHooksSupportsNativeAndPortableFormats() throws {
        let nativeJSON = """
        {
          // JSON5 comment
          "safety-gate": {
            "enabled": false,
            "PreToolUse": [
              {
                "matcher": "run_command",
                "hooks": [
                  { "type": "command", "command": "./scripts/safety-check.sh", },
                ],
              },
            ],
          },
          "session-init": {
            "SessionStart": [
              {
                "hooks": [
                  { "command": "./scripts/init.sh" },
                ],
              },
            ],
          },
        }
        """
        let nativeEntries = try parseAgyPluginHooks(data: Data(nativeJSON.utf8))
        #expect(nativeEntries == [
            AgyPluginHookEntry(
                id: "native:safety-gate:PreToolUse:0:0",
                event: "PreToolUse",
                name: "safety-gate",
                matcher: "run_command",
                command: "./scripts/safety-check.sh",
                enabled: false
            ),
            AgyPluginHookEntry(
                id: "native:session-init:SessionStart:0:0",
                event: "SessionStart",
                name: "session-init",
                matcher: nil,
                command: "./scripts/init.sh",
                enabled: true
            ),
        ])

        let portableJSON = """
        {
          "$schema": "https://agent-plugins.org/schemas/1.1.0/hooks.schema.json",
          "hooks": {
            "UserPromptSubmit": [
              {
                "command": "node",
                "args": ["${PLUGIN_ROOT}/scripts/check-prompt.mjs"]
              }
            ],
            "PreToolUse": [
              {
                "command": "./scripts/guard-tool.sh"
              }
            ]
          }
        }
        """
        let portableEntries = try parseAgyPluginHooks(data: Data(portableJSON.utf8))
        #expect(portableEntries == [
            AgyPluginHookEntry(
                id: "portable:PreToolUse:0",
                event: "PreToolUse",
                command: "./scripts/guard-tool.sh"
            ),
            AgyPluginHookEntry(
                id: "portable:UserPromptSubmit:0",
                event: "UserPromptSubmit",
                command: "node ${PLUGIN_ROOT}/scripts/check-prompt.mjs"
            ),
        ])

        #expect(try parseAgyPluginHooks(data: Data()).isEmpty)
        #expect(try parseAgyPluginHooks(data: Data("  \n ".utf8)).isEmpty)
    }

    @Test func loadAgyPluginHooksReadsHooksFileAndDefaultsToEmptyWhenMissing() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let plugin = AgyPlugin(name: "demo", enabled: false, path: dir.path)
        #expect(loadAgyPluginHooks(for: plugin).isEmpty)

        let json = """
        {
          "hooks": {
            "Stop": [{ "command": "./scripts/stop.sh" }]
          }
        }
        """
        try Data(json.utf8).write(to: plugin.hooksConfigURL)

        #expect(loadAgyPluginHooks(for: plugin) == [
            AgyPluginHookEntry(
                id: "portable:Stop:0",
                event: "Stop",
                command: "./scripts/stop.sh"
            ),
        ])
    }
}
