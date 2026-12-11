import Foundation
import Testing
@testable import HypergravityKit

@Suite
struct SessionTerminalTests {
    @Test func isExecutableShellLanguageMatchesSupportedShells() {
        #expect(isExecutableShellLanguage("bash"))
        #expect(isExecutableShellLanguage("sh"))
        #expect(isExecutableShellLanguage("zsh"))
        #expect(isExecutableShellLanguage("shell"))
        #expect(isExecutableShellLanguage("console"))
        #expect(isExecutableShellLanguage(" BASH "))
        #expect(isExecutableShellLanguage("Zsh"))
    }

    @Test func isExecutableShellLanguageRejectsNonShellLanguages() {
        #expect(!isExecutableShellLanguage(""))
        #expect(!isExecutableShellLanguage("   "))
        #expect(!isExecutableShellLanguage("swift"))
        #expect(!isExecutableShellLanguage("json"))
        #expect(!isExecutableShellLanguage("python"))
        #expect(!isExecutableShellLanguage("bash script"))
    }

    @Test func normalizeShellCommandTrimsWhitespaceAndRejectsEmpty() {
        #expect(normalizeShellCommand("  gcloud auth login \n") == "gcloud auth login")
        #expect(normalizeShellCommand("\n  echo a\n  echo b\n") == "echo a\n  echo b")
        #expect(normalizeShellCommand("") == nil)
        #expect(normalizeShellCommand("   \n\t  ") == nil)
    }

    @Test func defaultUserShellPathFallsBackToZsh() {
        #expect(defaultUserShellPath(environment: ["SHELL": "/opt/homebrew/bin/fish"]) == "/opt/homebrew/bin/fish")
        #expect(defaultUserShellPath(environment: ["SHELL": "  "]) == "/bin/zsh")
        #expect(defaultUserShellPath(environment: [:]) == "/bin/zsh")
    }

    @Test func loginShellExecNamePrependsDashToBasename() {
        #expect(loginShellExecName(for: "/bin/zsh") == "-zsh")
        #expect(loginShellExecName(for: "/opt/homebrew/bin/bash") == "-bash")
        #expect(loginShellExecName(for: "") == "-zsh")
    }

    @Test func shellExecutionInputNormalizesNewlinesAndAppendsCarriageReturn() {
        #expect(shellExecutionInput(for: "gcloud auth login") == "gcloud auth login\r")
        #expect(shellExecutionInput(for: "echo 1\necho 2") == "echo 1\recho 2\r")
        #expect(shellExecutionInput(for: "echo 1\r\necho 2") == "echo 1\recho 2\r")
    }
}
