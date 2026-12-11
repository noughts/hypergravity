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
    workingDirectory: String? = nil,
    standardInput: Data? = nil
) async throws -> ProcessOutput {
    try await Task.detached(priority: .userInitiated) {
        try runProcessSync(
            executablePath: executablePath,
            arguments: arguments,
            workingDirectory: workingDirectory,
            standardInput: standardInput
        )
    }.value
}

private nonisolated func runProcessSync(
    executablePath: String,
    arguments: [String],
    workingDirectory: String?,
    standardInput: Data?
) throws -> ProcessOutput {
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

    let stdinPipe = standardInput != nil ? Pipe() : nil
    if let stdinPipe {
        proc.standardInput = stdinPipe
    }

    try proc.run()

    let group = DispatchGroup()
    let queue = DispatchQueue.global(qos: .userInitiated)

    if let stdinPipe, let standardInput {
        group.enter()
        queue.async {
            defer { group.leave() }
            try? stdinPipe.fileHandleForWriting.write(contentsOf: standardInput)
            try? stdinPipe.fileHandleForWriting.close()
        }
    }

    var stderrData = Data()
    group.enter()
    queue.async {
        defer { group.leave() }
        stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
    }

    let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
    group.wait()
    proc.waitUntilExit()

    return ProcessOutput(
        status: proc.terminationStatus,
        stdout: String(data: stdoutData, encoding: .utf8) ?? "",
        stderr: String(data: stderrData, encoding: .utf8) ?? ""
    )
}
