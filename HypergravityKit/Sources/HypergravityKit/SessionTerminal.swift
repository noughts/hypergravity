import AppKit
import Foundation
import Observation
import SwiftTerm
import SwiftUI

// MARK: - Pure Helpers

private nonisolated let executableShellLanguages: Set<String> = [
    "bash",
    "sh",
    "zsh",
    "shell",
    "console",
]

/// コードブロックの言語指定がシェル実行対象かどうかを判定する。
nonisolated func isExecutableShellLanguage(_ language: String) -> Bool {
    let normalized = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return executableShellLanguages.contains(normalized)
}

/// コードブロック本文を実行用のコマンド文字列に正規化する。空なら nil を返す。
nonisolated func normalizeShellCommand(_ code: String) -> String? {
    let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

/// ユーザーのログインシェル実行パスを環境変数から決定する。
nonisolated func defaultUserShellPath(environment: [String: String]) -> String {
    if let shell = environment["SHELL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
       !shell.isEmpty {
        return shell
    }
    return "/bin/zsh"
}

/// ログインシェル起動用の argv[0] 名（先頭に `-` を付与）を返す。
nonisolated func loginShellExecName(for executablePath: String) -> String {
    let trimmed = executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "-zsh" }
    let basename = URL(fileURLWithPath: trimmed).lastPathComponent
    guard !basename.isEmpty, basename != "/" else { return "-zsh" }
    return "-\(basename)"
}

/// 疑似端末へ送信して即実行するための入力文字列を組み立てる。
nonisolated func shellExecutionInput(for command: String) -> String {
    command
        .replacingOccurrences(of: "\r\n", with: "\r")
        .replacingOccurrences(of: "\n", with: "\r")
        + "\r"
}

// MARK: - Environment Action

extension EnvironmentValues {
    @Entry var sessionTerminalManager: SessionTerminalManager? = nil
}

// MARK: - Session Terminal State

@Observable
@MainActor
final class SessionTerminalInstance: NSObject, LocalProcessTerminalViewDelegate {
    enum ProcessState: Equatable {
        case idle
        case running
        case exited(Int32?)
    }

    let cwd: String
    let terminalView: LocalProcessTerminalView

    private(set) var processState: ProcessState = .idle
    private(set) var currentDirectory: String
    private var needsFocusOnAttach = false

    private var isRunning: Bool {
        processState == .running
    }

    init(cwd: String) {
        self.cwd = cwd
        self.currentDirectory = cwd
        self.terminalView = LocalProcessTerminalView(frame: .zero)
        super.init()

        terminalView.processDelegate = self
        terminalView.optionAsMetaKey = true
        applyAppearance()
    }

    func applyAppearance() {
        let preferredSize = NSFont.preferredFont(forTextStyle: .callout).pointSize
        terminalView.font = NSFont.monospacedSystemFont(ofSize: preferredSize, weight: .regular)
        terminalView.nativeForegroundColor = .textColor
        terminalView.nativeBackgroundColor = .textBackgroundColor
    }

    /// シェルが未起動または終了済みであればログインシェルを起動する。
    func ensureStarted() {
        guard !isRunning else { return }
        startShell()
    }

    /// コマンドを即座に端末へ送信して実行する。
    func run(command: String) {
        guard let normalized = normalizeShellCommand(command) else { return }
        ensureStarted()
        terminalView.send(txt: shellExecutionInput(for: normalized))
        focusTerminal()
    }

    /// 現在のシェルを終了し、新しいログインシェルを起動する。
    func restart() {
        if isRunning {
            terminalView.terminate()
        }
        terminalView.feed(text: "\u{1b}c")
        terminalView.clearScrollback()
        startShell()
        focusTerminal()
    }

    /// 画面とスクロールバックをクリアする。
    func clear() {
        terminalView.clearScrollback()
        if isRunning {
            // Ctrl+L でプロンプトを再描画する
            terminalView.send(txt: "\u{0c}")
        }
        focusTerminal()
    }

    func focusTerminal() {
        needsFocusOnAttach = true
        focusIfNeeded()
    }

    func focusIfNeeded() {
        guard needsFocusOnAttach, let window = terminalView.window else { return }
        needsFocusOnAttach = false
        window.makeFirstResponder(terminalView)
    }

    func terminate() {
        if isRunning {
            terminalView.terminate()
        }
    }

    /// 副作用: 疑似端末上でユーザーのログインシェルプロセスを起動する。
    private func startShell() {
        let shellPath = defaultUserShellPath(environment: ProcessInfo.processInfo.environment)
        let execName = loginShellExecName(for: shellPath)
        let environment = Terminal.getEnvironmentVariables(termName: "xterm-256color", trueColor: true)
        let workingDirectory = FileManager.default.fileExists(atPath: cwd) ? cwd : nil

        processState = .running
        currentDirectory = cwd

        terminalView.startProcess(
            executable: shellPath,
            args: ["-l"],
            environment: environment,
            execName: execName,
            currentDirectory: workingDirectory
        )
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let directory, !directory.isEmpty else { return }
        if let url = URL(string: directory), url.isFileURL {
            currentDirectory = url.path
        } else {
            currentDirectory = directory
        }
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        processState = .exited(exitCode)
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        processState = .exited(nil)
    }
}

@MainActor
final class SessionTerminalManager {
    private var instances: [String: SessionTerminalInstance] = [:]
    var onRunRequest: (@MainActor (String) -> Void)?

    func instance(for sessionId: String, cwd: String) -> SessionTerminalInstance {
        if let existing = instances[sessionId] {
            return existing
        }
        let created = SessionTerminalInstance(cwd: cwd)
        instances[sessionId] = created
        return created
    }

    func requestRun(command: String) {
        onRunRequest?(command)
    }

    func run(command: String, sessionId: String, cwd: String) {
        let terminal = instance(for: sessionId, cwd: cwd)
        terminal.run(command: command)
    }

    func terminateAll() {
        for instance in instances.values {
            instance.terminate()
        }
        instances.removeAll()
    }
}

// MARK: - SwiftUI Views

struct SessionTerminalView: View {
    let instance: SessionTerminalInstance

    private var directoryDisplayName: String {
        let name = URL(fileURLWithPath: instance.currentDirectory).lastPathComponent
        return name.isEmpty ? instance.currentDirectory : name
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            SessionTerminalHostView(instance: instance)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
        }
        .onAppear {
            instance.ensureStarted()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Label(directoryDisplayName, systemImage: "folder")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(instance.currentDirectory)

            if case .exited(let code) = instance.processState {
                Text(exitedStatusLabel(code))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }

            Spacer(minLength: 4)

            Button {
                instance.clear()
            } label: {
                Image(systemName: "eraser")
            }
            .buttonStyle(.borderless)
            .help(LocalizedStringKey("Clear Terminal"))
            .accessibilityLabel(Text("Clear Terminal"))

            Button {
                instance.restart()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help(LocalizedStringKey("Restart Terminal"))
            .accessibilityLabel(Text("Restart Terminal"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func exitedStatusLabel(_ code: Int32?) -> LocalizedStringKey {
        if let code {
            return "Exited (\(code))"
        }
        return "Exited"
    }
}

private final class TerminalHostContainerNSView: NSView {
    weak var attachedInstance: SessionTerminalInstance?

    func attach(_ instance: SessionTerminalInstance) {
        let terminalView = instance.terminalView
        if attachedInstance?.terminalView !== terminalView {
            attachedInstance?.terminalView.removeFromSuperview()
            terminalView.removeFromSuperview()

            terminalView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(terminalView)
            NSLayoutConstraint.activate([
                terminalView.leadingAnchor.constraint(equalTo: leadingAnchor),
                terminalView.trailingAnchor.constraint(equalTo: trailingAnchor),
                terminalView.topAnchor.constraint(equalTo: topAnchor),
                terminalView.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        attachedInstance = instance
        instance.focusIfNeeded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            attachedInstance?.focusIfNeeded()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        attachedInstance?.applyAppearance()
    }
}

private struct SessionTerminalHostView: NSViewRepresentable {
    let instance: SessionTerminalInstance

    func makeNSView(context: Context) -> TerminalHostContainerNSView {
        let container = TerminalHostContainerNSView(frame: .zero)
        container.attach(instance)
        return container
    }

    func updateNSView(_ nsView: TerminalHostContainerNSView, context: Context) {
        nsView.attach(instance)
    }
}
