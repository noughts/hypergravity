import Foundation

nonisolated struct ProcessOutput: Sendable {
    let status: Int32
    let stdout: String
    let stderr: String
}

/// 副作用: 実行ファイルをメインスレッド外で実行し、終了コードと標準出力・標準エラー出力を返す。
nonisolated func runProcess(
    executablePath: String,
    arguments: [String],
    workingDirectory: String? = nil
) async throws -> ProcessOutput {
    try await Task.detached(priority: .userInitiated) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        if let workingDirectory {
            proc.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        try proc.run()
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        return ProcessOutput(
            status: proc.terminationStatus,
            stdout: String(data: stdoutData, encoding: .utf8) ?? "",
            stderr: String(data: stderrData, encoding: .utf8) ?? ""
        )
    }.value
}
