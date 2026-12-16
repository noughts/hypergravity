import Foundation
import os

nonisolated enum ACPClientError: LocalizedError, Sendable {
    case executableNotFound
    case processNotRunning
    case processTerminated(code: Int32, stderr: String)
    case invalidResponse(String)
    case rpcError(ACPRPCError)

    var errorDescription: String? {
        switch self {
        case .executableNotFound:
            return String(localized: "Antigravity CLI (agy) was not found. Make sure it is installed at ~/.local/bin/agy.")
        case .processNotRunning:
            return String(localized: "Antigravity CLI process is not running.")
        case .processTerminated(let code, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.isEmpty {
                return String(localized: "Antigravity CLI exited (exit code: \(code)).")
            }
            return String(localized: "Antigravity CLI exited (exit code: \(code)): \(detail)")
        case .invalidResponse(let detail):
            return String(localized: "Could not parse response from Antigravity CLI: \(detail)")
        case .rpcError(let error):
            return error.errorDescription
        }
    }
}

nonisolated struct ACPInitializeResult: Sendable {
    let serverName: String
    let serverVersion: String
    let promptCapabilities: ACPPromptCapabilities
    let sessionCapabilities: ACPSessionCapabilities
}

nonisolated func isIgnorableCloseSessionError(_ error: Error) -> Bool {
    if case ACPClientError.rpcError(let rpcError) = error {
        return rpcError.code == -32002
    }
    return false
}

nonisolated func isAuthenticationRequiredError(_ error: Error) -> Bool {
    if case ACPClientError.rpcError(let rpcError) = error {
        return rpcError.code == -32000
    }
    return false
}

nonisolated func isIgnorableDeleteConversationError(_ error: Error) -> Bool {
    if case ACPClientError.processTerminated(_, let stderr) = error {
        let normalized = stderr.lowercased()
        return normalized.contains("conversation") && normalized.contains("not found")
    }
    return false
}

nonisolated struct ACPSessionCreatedResult: Sendable {
    let sessionId: String
    let configOptions: [ACPConfigOption]
}

nonisolated enum ACPEvent: Sendable {
    case sessionUpdate(sessionId: String, update: ACPSessionUpdate, receivedAt: Date?)
    case permissionRequest(ACPPermissionRequest)
    case elicitationRequest(ACPElicitationRequest)
    case terminated(code: Int32, stderr: String)
}

nonisolated struct ACPEventEnvelope: Sendable {
    let sequence: UInt64
    let event: ACPEvent
}

actor ACPProcessClient {
    private let executablePath: String
    private let arguments: [String]
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var readerTask: Task<Void, Never>?

    private var nextID: Int = 1
    private var eventSequence: UInt64 = 0
    private var pendingRequests: [JSONRPCID: CheckedContinuation<JSONValue?, Error>] = [:]
    private var loadRequestSessions: [JSONRPCID: String] = [:]
    private let stderrBuffer = OSAllocatedUnfairLock(initialState: Data())

    private let eventContinuation: AsyncStream<ACPEventEnvelope>.Continuation
    nonisolated let events: AsyncStream<ACPEventEnvelope>

    init(executablePath: String, arguments: [String]) {
        self.executablePath = executablePath
        self.arguments = arguments
        let (stream, continuation) = AsyncStream.makeStream(of: ACPEventEnvelope.self)
        self.events = stream
        self.eventContinuation = continuation
    }

    func currentEventSequence() -> UInt64 {
        eventSequence
    }

    func start() async throws {
        if let process, process.isRunning {
            return
        }

        let currentEnv = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let shellEnv = await resolveShellEnvironment(shell: currentEnv["SHELL"])
        let env = mergeShellEnvironment(
            current: currentEnv,
            shell: shellEnv,
            homeDirectory: home
        )

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        proc.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let lineBuffer = OSAllocatedUnfairLock(initialState: Data())
        let (lineStream, lineContinuation) = AsyncStream.makeStream(of: Data.self)

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                let trailing = lineBuffer.withLock { buf -> Data in
                    let data = buf
                    buf.removeAll(keepingCapacity: false)
                    return data
                }
                if !trailing.isEmpty {
                    lineContinuation.yield(trailing)
                }
                lineContinuation.finish()
                return
            }

            let lines = lineBuffer.withLock { buf -> [Data] in
                buf.append(chunk)
                var extracted: [Data] = []
                while let newlineIndex = buf.firstIndex(of: 0x0A) {
                    let line = Data(buf[buf.startIndex..<newlineIndex])
                    buf.removeSubrange(buf.startIndex...newlineIndex)
                    if !line.isEmpty {
                        extracted.append(line)
                    }
                }
                return extracted
            }
            for line in lines {
                lineContinuation.yield(line)
            }
        }

        let stderrLock = self.stderrBuffer
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            stderrLock.withLock { buf in
                buf.append(chunk)
                if buf.count > 16_384 {
                    buf.removeFirst(buf.count - 16_384)
                }
            }
        }

        proc.terminationHandler = { [weak self] terminatedProcess in
            let status = terminatedProcess.terminationStatus
            Task { [weak self] in
                await self?.handleTermination(code: status)
            }
        }

        try proc.run()

        self.process = proc
        self.stdinHandle = stdinPipe.fileHandleForWriting
        self.stdoutHandle = stdoutPipe.fileHandleForReading
        self.stderrHandle = stderrPipe.fileHandleForReading

        self.readerTask = Task { [weak self] in
            for await line in lineStream {
                await self?.handleIncomingLine(line)
            }
        }
    }

    func stop() {
        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        readerTask?.cancel()
        readerTask = nil
        try? stdinHandle?.close()
        stdinHandle = nil
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        failAllPending(with: ACPClientError.processNotRunning)
        eventContinuation.finish()
    }

    // MARK: - ACP Methods

    func initialize() async throws -> ACPInitializeResult {
        let params: JSONValue = .object([
            "protocolVersion": .number(1),
            "clientCapabilities": .object([
                "elicitation": .object(["form": .object([:])])
            ]),
            "clientInfo": .object([
                "name": .string("Hypergravity"),
                "version": .string("1.0")
            ])
        ])
        let result = try await sendRequest(method: "initialize", params: params)
        let agentInfo = result?.objectValue?["agentInfo"]?.objectValue
        let agentCapabilities = result?.objectValue?["agentCapabilities"]?.objectValue
        let promptCapabilities = parsePromptCapabilities(from: agentCapabilities?["promptCapabilities"])
        let sessionCapabilities = parseSessionCapabilities(
            from: agentCapabilities?["sessionCapabilities"] ?? agentCapabilities?["session_capabilities"]
        )
        return ACPInitializeResult(
            serverName: agentInfo?["name"]?.stringValue ?? "Antigravity ACP",
            serverVersion: agentInfo?["version"]?.stringValue ?? "",
            promptCapabilities: promptCapabilities,
            sessionCapabilities: sessionCapabilities
        )
    }

    func listSessions() async throws -> [ACPSessionSummary] {
        let result = try await sendRequest(method: "session/list", params: .object([:]))
        guard let sessionsArray = result?.objectValue?["sessions"]?.arrayValue else {
            return []
        }
        return sessionsArray.compactMap { item -> ACPSessionSummary? in
            guard let obj = item.objectValue,
                  let sessionId = obj["sessionId"]?.stringValue else {
                return nil
            }
            let additionalDirectories: [String] = (obj["additionalDirectories"]?.arrayValue ?? []).compactMap { dir in
                let path = dir.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (path?.isEmpty == false) ? path : nil
            }
            return ACPSessionSummary(
                sessionId: sessionId,
                cwd: obj["cwd"]?.stringValue ?? "",
                title: obj["title"]?.stringValue ?? "",
                updatedAt: obj["updatedAt"]?.stringValue,
                additionalDirectories: additionalDirectories
            )
        }
    }

    func newSession(cwd: String) async throws -> ACPSessionCreatedResult {
        let params: JSONValue = .object([
            "cwd": .string(cwd),
            "mcpServers": .array([])
        ])
        let result = try await sendRequest(method: "session/new", params: params)
        guard let obj = result?.objectValue,
              let sessionId = obj["sessionId"]?.stringValue else {
            throw ACPClientError.invalidResponse("session/new missing sessionId")
        }
        let configOptions = parseConfigOptions(from: obj["configOptions"])
        return ACPSessionCreatedResult(sessionId: sessionId, configOptions: configOptions)
    }

    func loadSession(sessionId: String, cwd: String) async throws -> ACPSessionCreatedResult {
        let params: JSONValue = .object([
            "sessionId": .string(sessionId),
            "cwd": .string(cwd),
            "mcpServers": .array([])
        ])
        let result = try await sendRequest(
            method: "session/load",
            params: params,
            replayingSessionId: sessionId
        )
        let obj = result?.objectValue ?? [:]
        let resolvedId = obj["sessionId"]?.stringValue ?? sessionId
        let configOptions = parseConfigOptions(from: obj["configOptions"])
        return ACPSessionCreatedResult(sessionId: resolvedId, configOptions: configOptions)
    }

    func forkSession(sessionId: String, cwd: String) async throws -> ACPSessionCreatedResult {
        let params: JSONValue = .object([
            "sessionId": .string(sessionId),
            "cwd": .string(cwd),
            "mcpServers": .array([])
        ])
        let result = try await sendRequest(method: "session/fork", params: params)
        guard let obj = result?.objectValue,
              let forkedSessionId = obj["sessionId"]?.stringValue else {
            throw ACPClientError.invalidResponse("session/fork missing sessionId")
        }
        let configOptions = parseConfigOptions(from: obj["configOptions"])
        return ACPSessionCreatedResult(sessionId: forkedSessionId, configOptions: configOptions)
    }

    @discardableResult
    func sendPrompt(sessionId: String, text: String, images: [ACPImageContent] = []) async throws -> ACPPromptResponse {
        let contentBlocks = buildPromptContentBlocks(text: text, images: images)
        guard !contentBlocks.isEmpty else { return ACPPromptResponse() }
        let params: JSONValue = .object([
            "sessionId": .string(sessionId),
            "prompt": .array(contentBlocks.map(encodeContentBlock))
        ])
        let result = try await sendRequest(method: "session/prompt", params: params)
        return parsePromptResponse(from: result)
    }

    func cancelSession(sessionId: String) throws {
        try sendNotification(
            method: "session/cancel",
            params: .object(["sessionId": .string(sessionId)])
        )
    }

    func closeSession(sessionId: String) async throws {
        do {
            _ = try await sendRequest(
                method: "session/close",
                params: .object(["sessionId": .string(sessionId)])
            )
        } catch where isIgnorableCloseSessionError(error) {
            return
        }
    }

    func setConfigOption(sessionId: String, configId: String, value: String) async throws -> [ACPConfigOption] {
        let params: JSONValue = .object([
            "sessionId": .string(sessionId),
            "configId": .string(configId),
            "value": .string(value)
        ])
        let result = try await sendRequest(method: "session/set_config_option", params: params)
        return parseConfigOptions(from: result?.objectValue?["configOptions"])
    }

    func respondToPermission(requestID: JSONRPCID, optionId: String) throws {
        try writeResponse(id: requestID, result: .object([
            "outcome": .object([
                "outcome": .string("selected"),
                "optionId": .string(optionId)
            ])
        ]))
    }

    func respondToElicitation(requestID: JSONRPCID, response: ElicitationResponse) throws {
        try writeResponse(id: requestID, result: encodeElicitationResult(response))
    }

    func deleteConversation(sessionId: String) async throws {
        let output = try await runProcess(
            executablePath: executablePath,
            arguments: ["conversations", "clean", "--yes", sessionId]
        )
        if output.status != 0 {
            let error = ACPClientError.processTerminated(code: output.status, stderr: output.stderr)
            if !isIgnorableDeleteConversationError(error) {
                throw error
            }
        }
    }

    // MARK: - Internal Transport

    private func sendRequest(
        method: String,
        params: JSONValue,
        replayingSessionId: String? = nil
    ) async throws -> JSONValue? {
        guard process?.isRunning == true, stdinHandle != nil else {
            throw ACPClientError.processNotRunning
        }

        let id = JSONRPCID.int(nextID)
        nextID += 1

        let payload: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": jsonRPCIDValue(id),
            "method": .string(method),
            "params": params
        ])

        return try await withCheckedThrowingContinuation { continuation in
            pendingRequests[id] = continuation
            if let replayingSessionId {
                loadRequestSessions[id] = replayingSessionId
            }
            do {
                try writeJSONLine(payload)
            } catch {
                pendingRequests.removeValue(forKey: id)
                loadRequestSessions.removeValue(forKey: id)
                continuation.resume(throwing: error)
            }
        }
    }

    private func sendNotification(method: String, params: JSONValue) throws {
        guard process?.isRunning == true, stdinHandle != nil else {
            throw ACPClientError.processNotRunning
        }
        let payload: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "method": .string(method),
            "params": params
        ])
        try writeJSONLine(payload)
    }

    private func writeResponse(id: JSONRPCID, result: JSONValue) throws {
        try writeJSONLine(.object([
            "jsonrpc": .string("2.0"),
            "id": jsonRPCIDValue(id),
            "result": result
        ]))
    }

    private func writeJSONLine(_ value: JSONValue) throws {
        guard let stdinHandle else {
            throw ACPClientError.processNotRunning
        }
        var data = try JSONEncoder().encode(value)
        data.append(0x0A)
        try stdinHandle.write(contentsOf: data)
    }

    private func handleIncomingLine(_ data: Data) {
        guard let message = parseACPMessage(from: data) else { return }
        switch message {
        case .response(let id, let result, let error):
            loadRequestSessions.removeValue(forKey: id)
            guard let continuation = pendingRequests.removeValue(forKey: id) else { return }
            if let error {
                continuation.resume(throwing: ACPClientError.rpcError(error))
            } else {
                continuation.resume(returning: result)
            }

        case .permissionRequest(let request):
            yieldEvent(.permissionRequest(request))

        case .elicitationRequest(let request):
            yieldEvent(.elicitationRequest(request))

        case .sessionUpdate(let sessionId, let update):
            let receivedAt: Date? = loadRequestSessions.values.contains(sessionId) ? nil : Date()
            yieldEvent(.sessionUpdate(sessionId: sessionId, update: update, receivedAt: receivedAt))

        case .unknown:
            break
        }
    }

    private func handleTermination(code: Int32) {
        let stderrData = stderrBuffer.withLock { $0 }
        let stderrText = String(data: stderrData, encoding: .utf8) ?? ""
        failAllPending(with: ACPClientError.processTerminated(code: code, stderr: stderrText))
        yieldEvent(.terminated(code: code, stderr: stderrText))
    }

    private func yieldEvent(_ event: ACPEvent) {
        eventSequence += 1
        eventContinuation.yield(ACPEventEnvelope(sequence: eventSequence, event: event))
    }

    private func failAllPending(with error: Error) {
        let pending = pendingRequests
        pendingRequests.removeAll()
        loadRequestSessions.removeAll()
        for (_, continuation) in pending {
            continuation.resume(throwing: error)
        }
    }

    private func jsonRPCIDValue(_ id: JSONRPCID) -> JSONValue {
        switch id {
        case .int(let value): return .number(Double(value))
        case .string(let value): return .string(value)
        }
    }
}

// MARK: - Shell Environment Resolution

private nonisolated let transientShellEnvironmentKeys: Set<String> = [
    "SHLVL",
    "_",
    "PWD",
    "OLDPWD"
]

nonisolated func mergeSearchPaths(
    loginShellPath: String?,
    currentPath: String?,
    homeDirectory: String
) -> String {
    let fallbackPaths = [
        "\(homeDirectory)/.local/bin",
        "/opt/homebrew/bin",
        "/opt/local/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin"
    ]
    let sources = [loginShellPath, currentPath].compactMap { $0 }
    let shellEntries = sources.flatMap { $0.split(separator: ":").map(String.init) }

    var seen = Set<String>()
    var merged: [String] = []
    for dir in shellEntries + fallbackPaths {
        guard !dir.isEmpty, seen.insert(dir).inserted else { continue }
        merged.append(dir)
    }
    return merged.joined(separator: ":")
}

nonisolated func parseMarkedNullSeparatedEnvironment(
    _ data: Data,
    marker: String = "__HYPERGRAVITY_ENV__"
) -> [String: String]? {
    let markerData = Data(marker.utf8)
    guard let startRange = data.range(of: markerData),
          let endRange = data.range(of: markerData, in: startRange.upperBound..<data.endIndex) else {
        return nil
    }

    let payload = data[startRange.upperBound..<endRange.lowerBound]
    var result: [String: String] = [:]
    for entry in payload.split(separator: 0x00, omittingEmptySubsequences: true) {
        guard let separatorIndex = entry.firstIndex(of: 0x3D) else { continue }
        let keyData = entry[entry.startIndex..<separatorIndex]
        let valueData = entry[entry.index(after: separatorIndex)..<entry.endIndex]
        let key = String(decoding: keyData, as: UTF8.self)
        guard !key.isEmpty else { continue }
        result[key] = String(decoding: valueData, as: UTF8.self)
    }
    return result.isEmpty ? nil : result
}

nonisolated func mergeShellEnvironment(
    current: [String: String],
    shell: [String: String]?,
    homeDirectory: String
) -> [String: String] {
    var merged = current
    if let shell {
        for (key, value) in shell {
            guard key != "PATH",
                  !transientShellEnvironmentKeys.contains(key),
                  merged[key] == nil else {
                continue
            }
            merged[key] = value
        }
    }
    merged["PATH"] = mergeSearchPaths(
        loginShellPath: shell?["PATH"],
        currentPath: current["PATH"],
        homeDirectory: homeDirectory
    )
    return merged
}

nonisolated func resolveShellEnvironment(
    shell: String? = ProcessInfo.processInfo.environment["SHELL"],
    timeout: TimeInterval = 2.0
) async -> [String: String]? {
    let shellPath = (shell?.isEmpty == false ? shell! : "/bin/zsh")
    guard FileManager.default.isExecutableFile(atPath: shellPath) else { return nil }

    let marker = "__HYPERGRAVITY_ENV__"
    let command = "printf '%s' '\(marker)'; /usr/bin/env -0; printf '%s' '\(marker)'"

    // Foundation.Process は子プロセスを新しいプロセスグループで起動するため、
    // interactive shell (-i) でジョブコントロールが有効だと SIGTTOU で停止してタイムアウトする。
    // `+m` でジョブコントロールを無効にしてから -ilc を試し、非対応シェルは -lc にフォールバックする。
    for arguments in [["+m", "-ilc", command], ["-lc", command]] {
        if let env = await runShellEnvironmentQuery(
            shellPath: shellPath,
            arguments: arguments,
            marker: marker,
            timeout: timeout
        ) {
            return env
        }
    }
    return nil
}

private nonisolated func runShellEnvironmentQuery(
    shellPath: String,
    arguments: [String],
    marker: String,
    timeout: TimeInterval
) async -> [String: String]? {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            let result = runShellEnvironmentQuerySync(
                shellPath: shellPath,
                arguments: arguments,
                marker: marker,
                timeout: timeout
            )
            continuation.resume(returning: result)
        }
    }
}

private nonisolated func runShellEnvironmentQuerySync(
    shellPath: String,
    arguments: [String],
    marker: String,
    timeout: TimeInterval
) -> [String: String]? {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: shellPath)
    proc.arguments = arguments

    let stdoutPipe = Pipe()
    proc.standardOutput = stdoutPipe
    proc.standardError = FileHandle.nullDevice
    proc.standardInput = FileHandle.nullDevice

    let exitSemaphore = DispatchSemaphore(value: 0)
    proc.terminationHandler = { _ in
        exitSemaphore.signal()
    }

    let outputBox = OSAllocatedUnfairLock(initialState: Data())
    let readGroup = DispatchGroup()
    readGroup.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        outputBox.withLock { $0 = data }
        readGroup.leave()
    }

    do {
        try proc.run()
    } catch {
        try? stdoutPipe.fileHandleForWriting.close()
        readGroup.wait()
        return nil
    }
    try? stdoutPipe.fileHandleForWriting.close()

    if exitSemaphore.wait(timeout: .now() + timeout) == .timedOut {
        if proc.isRunning {
            proc.terminate()
        }
        return nil
    }

    _ = readGroup.wait(timeout: .now() + 0.5)
    guard proc.terminationStatus == 0 else { return nil }
    let data = outputBox.withLock { $0 }
    return parseMarkedNullSeparatedEnvironment(data, marker: marker)
}
