import Foundation
import os

nonisolated struct ProcessOutput: Sendable {
    let status: Int32
    let stdout: String
    let stderr: String
}

private nonisolated struct ProcessRunState: @unchecked Sendable {
    var stdoutData = Data()
    var stderrData = Data()
    var stdoutClosed = false
    var stderrClosed = false
    var terminationStatus: Int32?
    var continuation: CheckedContinuation<ProcessOutput, Error>?
    var process: Process?
    var isCancelled = false

    mutating func takeOutputIfReady() -> (CheckedContinuation<ProcessOutput, Error>, ProcessOutput)? {
        guard stdoutClosed, stderrClosed, let status = terminationStatus,
              let continuation else {
            return nil
        }
        self.continuation = nil
        self.process = nil
        let output = ProcessOutput(
            status: status,
            stdout: String(data: stdoutData, encoding: .utf8) ?? "",
            stderr: String(data: stderrData, encoding: .utf8) ?? ""
        )
        stdoutData.removeAll(keepingCapacity: false)
        stderrData.removeAll(keepingCapacity: false)
        return (continuation, output)
    }

    mutating func takeContinuation() -> CheckedContinuation<ProcessOutput, Error>? {
        let continuation = self.continuation
        self.continuation = nil
        self.process = nil
        return continuation
    }
}

/// 副作用: 実行ファイルを非同期に実行し、終了コードと標準出力・標準エラー出力を返す。
/// Swift Concurrency の cooperative thread pool をブロックしないよう、パイプ読み取りと終了待ちをすべてイベント駆動で行う。
nonisolated func runProcess(
    executablePath: String,
    arguments: [String],
    workingDirectory: String? = nil,
    standardInput: Data? = nil
) async throws -> ProcessOutput {
    let state = OSAllocatedUnfairLock(initialState: ProcessRunState())

    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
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
            proc.standardInput = stdinPipe ?? FileHandle.nullDevice

            let failAndCleanup: (Error) -> Void = { error in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                proc.terminationHandler = nil
                if let cont = state.withLock({ $0.takeContinuation() }) {
                    cont.resume(throwing: error)
                }
            }

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    let completed = state.withLock { s -> (CheckedContinuation<ProcessOutput, Error>, ProcessOutput)? in
                        s.stdoutClosed = true
                        return s.takeOutputIfReady()
                    }
                    if let (cont, output) = completed {
                        cont.resume(returning: output)
                    }
                } else {
                    state.withLock { $0.stdoutData.append(chunk) }
                }
            }

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    let completed = state.withLock { s -> (CheckedContinuation<ProcessOutput, Error>, ProcessOutput)? in
                        s.stderrClosed = true
                        return s.takeOutputIfReady()
                    }
                    if let (cont, output) = completed {
                        cont.resume(returning: output)
                    }
                } else {
                    state.withLock { $0.stderrData.append(chunk) }
                }
            }

            proc.terminationHandler = { terminated in
                let completed = state.withLock { s -> (CheckedContinuation<ProcessOutput, Error>, ProcessOutput)? in
                    s.terminationStatus = terminated.terminationStatus
                    return s.takeOutputIfReady()
                }
                if let (cont, output) = completed {
                    cont.resume(returning: output)
                }
            }

            let alreadyCancelled = state.withLock { s -> Bool in
                s.continuation = continuation
                s.process = proc
                return s.isCancelled
            }
            if alreadyCancelled {
                failAndCleanup(CancellationError())
                return
            }

            do {
                try proc.run()
            } catch {
                failAndCleanup(error)
                return
            }

            if state.withLock({ $0.isCancelled }), proc.isRunning {
                proc.terminate()
            }

            if let stdinPipe, let standardInput {
                let writeHandle = stdinPipe.fileHandleForWriting
                DispatchQueue.global(qos: .utility).async {
                    try? writeHandle.write(contentsOf: standardInput)
                    try? writeHandle.close()
                }
            }
        }
    } onCancel: {
        let runningProcess = state.withLock { s -> Process? in
            s.isCancelled = true
            return s.process
        }
        if let runningProcess, runningProcess.isRunning {
            runningProcess.terminate()
        }
    }
}
