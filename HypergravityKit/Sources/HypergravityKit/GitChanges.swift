import Foundation

nonisolated struct FileChangeSummary: Identifiable, Equatable, Sendable {
    let path: String
    let addedLines: Int
    let removedLines: Int
    let isNewFile: Bool
    let isUntracked: Bool

    init(
        path: String,
        addedLines: Int,
        removedLines: Int,
        isNewFile: Bool,
        isUntracked: Bool = false
    ) {
        self.path = path
        self.addedLines = addedLines
        self.removedLines = removedLines
        self.isNewFile = isNewFile
        self.isUntracked = isUntracked
    }

    var id: String { path }

    var fileName: String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}

nonisolated enum FileDiffLineKind: Equatable, Sendable {
    case hunkHeader
    case context
    case addition
    case deletion
    case metadata
}

nonisolated struct FileDiffLine: Identifiable, Equatable, Sendable {
    let id: Int
    let kind: FileDiffLineKind
    let oldLineNumber: Int?
    let newLineNumber: Int?
    let text: String
}

nonisolated enum FileDiffPreviewContent: Equatable, Sendable {
    case lines([FileDiffLine], isTruncated: Bool)
    case binary
    case empty
}

nonisolated struct SessionChangesSummary: Equatable, Sendable {
    let files: [FileChangeSummary]

    var totalAddedLines: Int {
        files.reduce(0) { $0 + $1.addedLines }
    }

    var totalRemovedLines: Int {
        files.reduce(0) { $0 + $1.removedLines }
    }

    var isEmpty: Bool {
        files.isEmpty
    }
}

nonisolated struct GitStatusEntry: Equatable, Sendable {
    let path: String
    let isNewFile: Bool
    let isUntracked: Bool
}

nonisolated struct GitDiffLineCount: Equatable, Sendable {
    let added: Int
    let removed: Int
}

/// `git status --porcelain=v1 -z -uall` の出力をパースする。
nonisolated func parseGitStatusPorcelainZ(_ output: String) -> [GitStatusEntry] {
    guard !output.isEmpty else { return [] }
    let tokens = output.split(separator: "\0", omittingEmptySubsequences: false)
    var entries: [GitStatusEntry] = []
    var seenPaths: Set<String> = []

    var index = 0
    while index < tokens.count {
        let token = tokens[index]
        if token.isEmpty {
            index += 1
            continue
        }
        guard token.count >= 4 else {
            index += 1
            continue
        }

        let x = token[token.startIndex]
        let yIndex = token.index(after: token.startIndex)
        let y = token[yIndex]
        let spaceIndex = token.index(after: yIndex)
        guard token[spaceIndex] == " " else {
            index += 1
            continue
        }

        let pathStart = token.index(after: spaceIndex)
        let path = String(token[pathStart...])

        let hasRenameOrCopy = (x == "R" || y == "R" || x == "C" || y == "C")
        index += hasRenameOrCopy ? 2 : 1

        guard !path.isEmpty, seenPaths.insert(path).inserted else { continue }
        let isUntracked = (x == "?" && y == "?")
        let isNewFile = isUntracked || x == "A"
        entries.append(GitStatusEntry(path: path, isNewFile: isNewFile, isUntracked: isUntracked))
    }

    return entries
}

/// `git diff --numstat -z` の出力をパースする。
nonisolated func parseGitDiffNumstatZ(_ output: String) -> [String: GitDiffLineCount] {
    guard !output.isEmpty else { return [:] }
    let tokens = output.split(separator: "\0", omittingEmptySubsequences: false)
    var result: [String: GitDiffLineCount] = [:]

    var index = 0
    while index < tokens.count {
        let token = tokens[index]
        if token.isEmpty {
            index += 1
            continue
        }

        let parts = token.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            index += 1
            continue
        }

        let added = Int(parts[0]) ?? 0
        let removed = Int(parts[1]) ?? 0
        let path: String

        if parts[2].isEmpty {
            // リネーム・コピー形式: "<added>\t<removed>\t\0<oldPath>\0<newPath>\0"
            guard index + 2 < tokens.count else { break }
            path = String(tokens[index + 2])
            index += 3
        } else {
            path = String(parts[2])
            index += 1
        }

        guard !path.isEmpty else { continue }
        if let existing = result[path] {
            result[path] = GitDiffLineCount(
                added: existing.added + added,
                removed: existing.removed + removed
            )
        } else {
            result[path] = GitDiffLineCount(added: added, removed: removed)
        }
    }

    return result
}

/// 先頭 8KB に NUL バイトを含む場合をバイナリと判定する。
nonisolated func isBinaryFileData(_ data: Data) -> Bool {
    guard !data.isEmpty else { return false }
    let binaryProbeLength = min(data.count, 8_192)
    return data.prefix(binaryProbeLength).contains(0)
}

/// テキストデータの行数を数える。先頭 8KB に NUL バイトを含む場合はバイナリとみなして 0 を返す。
nonisolated func countLinesInFileData(_ data: Data) -> Int {
    guard !data.isEmpty, !isBinaryFileData(data) else { return 0 }

    var newlines = 0
    for byte in data where byte == 0x0A {
        newlines += 1
    }
    return data.last == 0x0A ? newlines : newlines + 1
}

nonisolated func buildGitChangesSummary(
    repoRoot: String,
    statusEntries: [GitStatusEntry],
    numstats: [String: GitDiffLineCount],
    untrackedLineCounts: [String: Int]
) -> SessionChangesSummary {
    let rootURL = URL(fileURLWithPath: repoRoot)
    let files = statusEntries.map { entry -> FileChangeSummary in
        let fullPath = rootURL.appendingPathComponent(entry.path).path
        let added: Int
        let removed: Int
        if entry.isUntracked {
            added = untrackedLineCounts[entry.path] ?? 0
            removed = 0
        } else if let stat = numstats[entry.path] {
            added = stat.added
            removed = stat.removed
        } else {
            added = 0
            removed = 0
        }
        return FileChangeSummary(
            path: fullPath,
            addedLines: added,
            removedLines: removed,
            isNewFile: entry.isNewFile,
            isUntracked: entry.isUntracked
        )
    }
    return SessionChangesSummary(files: files)
}

private nonisolated let maxUntrackedLineCountBytes = 10 * 1024 * 1024

/// 副作用: ローカルの git status / git diff から作業ツリーの変更ファイル一覧と増減行数を取得する。
nonisolated func fetchGitChanges(at cwd: String) async -> SessionChangesSummary {
    guard FileManager.default.fileExists(atPath: cwd) else {
        return SessionChangesSummary(files: [])
    }

    async let topLevelTask = try? runProcess(
        executablePath: "/usr/bin/git",
        arguments: ["rev-parse", "--show-toplevel"],
        workingDirectory: cwd
    )
    async let statusTask = try? runProcess(
        executablePath: "/usr/bin/git",
        arguments: ["status", "--porcelain=v1", "-z", "-uall"],
        workingDirectory: cwd
    )
    async let diffTask = try? runProcess(
        executablePath: "/usr/bin/git",
        arguments: ["diff", "--numstat", "-z", "HEAD"],
        workingDirectory: cwd
    )

    let (topLevelResult, statusResult, diffResult) = await (topLevelTask, statusTask, diffTask)

    guard let topLevelResult, topLevelResult.status == 0,
          let statusResult, statusResult.status == 0 else {
        return SessionChangesSummary(files: [])
    }

    let repoRoot = topLevelResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !repoRoot.isEmpty else {
        return SessionChangesSummary(files: [])
    }

    let statusEntries = parseGitStatusPorcelainZ(statusResult.stdout)
    guard !statusEntries.isEmpty else {
        return SessionChangesSummary(files: [])
    }

    let numstats: [String: GitDiffLineCount]
    if let diffResult, diffResult.status == 0 {
        numstats = parseGitDiffNumstatZ(diffResult.stdout)
    } else {
        // 初回コミット前（unborn HEAD）のフォールバック
        async let cachedTask = try? runProcess(
            executablePath: "/usr/bin/git",
            arguments: ["diff", "--numstat", "-z", "--cached"],
            workingDirectory: cwd
        )
        async let unstagedTask = try? runProcess(
            executablePath: "/usr/bin/git",
            arguments: ["diff", "--numstat", "-z"],
            workingDirectory: cwd
        )
        let (cachedResult, unstagedResult) = await (cachedTask, unstagedTask)
        var merged = (cachedResult?.status == 0 ? parseGitDiffNumstatZ(cachedResult?.stdout ?? "") : [:])
        if let unstagedResult, unstagedResult.status == 0 {
            for (path, count) in parseGitDiffNumstatZ(unstagedResult.stdout) {
                if let existing = merged[path] {
                    merged[path] = GitDiffLineCount(
                        added: existing.added + count.added,
                        removed: existing.removed + count.removed
                    )
                } else {
                    merged[path] = count
                }
            }
        }
        numstats = merged
    }

    let untrackedPaths = statusEntries.filter(\.isUntracked).map(\.path)
    let untrackedLineCounts: [String: Int]
    if untrackedPaths.isEmpty {
        untrackedLineCounts = [:]
    } else {
        untrackedLineCounts = await Task.detached(priority: .userInitiated) {
            let rootURL = URL(fileURLWithPath: repoRoot)
            var counts: [String: Int] = [:]
            for relativePath in untrackedPaths {
                let fileURL = rootURL.appendingPathComponent(relativePath)
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                      let fileType = attributes[.type] as? FileAttributeType,
                      fileType == .typeRegular,
                      let size = attributes[.size] as? Int,
                      size <= maxUntrackedLineCountBytes,
                      let data = try? Data(contentsOf: fileURL) else {
                    continue
                }
                counts[relativePath] = countLinesInFileData(data)
            }
            return counts
        }.value
    }

    return buildGitChangesSummary(
        repoRoot: repoRoot,
        statusEntries: statusEntries,
        numstats: numstats,
        untrackedLineCounts: untrackedLineCounts
    )
}

// MARK: - File Diff Parsing & Fetching

nonisolated let defaultMaxFileDiffPreviewLines = 1_000
private nonisolated let maxPreviewFileBytes = 2 * 1024 * 1024

/// unified diff のハンクヘッダー (`@@ -12,4 +15,7 @@ ...`) から旧・新の開始行番号を抽出する。
private nonisolated func parseUnifiedDiffHunkStartLines(_ header: Substring) -> (oldStart: Int, newStart: Int)? {
    guard header.hasPrefix("@@ ") else { return nil }
    let afterPrefix = header.dropFirst(3)
    guard let endRange = afterPrefix.range(of: " @@") else { return nil }
    let rangeSpec = afterPrefix[..<endRange.lowerBound]
    let parts = rangeSpec.split(separator: " ")
    guard parts.count >= 2,
          parts[0].hasPrefix("-"),
          parts[1].hasPrefix("+") else {
        return nil
    }
    let oldStartToken = parts[0].dropFirst().split(separator: ",", maxSplits: 1).first
    let newStartToken = parts[1].dropFirst().split(separator: ",", maxSplits: 1).first
    guard let oldStartToken, let newStartToken,
          let oldStart = Int(oldStartToken),
          let newStart = Int(newStartToken) else {
        return nil
    }
    return (oldStart, newStart)
}

/// `git diff --no-color --no-ext-diff` の出力をプレビュー用の行リストへ変換する。
nonisolated func parseUnifiedDiff(
    _ output: String,
    maxLines: Int = defaultMaxFileDiffPreviewLines
) -> FileDiffPreviewContent {
    guard !output.isEmpty else { return .empty }

    var rawLines = output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    if rawLines.last?.isEmpty == true {
        rawLines.removeLast()
    }

    var lines: [FileDiffLine] = []
    var inHunk = false
    var oldLine = 0
    var newLine = 0
    var isTruncated = false

    func appendLine(
        _ kind: FileDiffLineKind,
        oldLineNumber: Int? = nil,
        newLineNumber: Int? = nil,
        text: String
    ) -> Bool {
        if lines.count >= maxLines {
            isTruncated = true
            return false
        }
        lines.append(
            FileDiffLine(
                id: lines.count,
                kind: kind,
                oldLineNumber: oldLineNumber,
                newLineNumber: newLineNumber,
                text: text
            )
        )
        return true
    }

    for rawLine in rawLines {
        if !inHunk {
            if (rawLine.hasPrefix("Binary files ") && rawLine.hasSuffix(" differ"))
                || rawLine == "GIT binary patch" {
                return .binary
            }
        }

        if rawLine.hasPrefix("@@ "), let starts = parseUnifiedDiffHunkStartLines(rawLine) {
            guard appendLine(.hunkHeader, text: String(rawLine)) else { break }
            inHunk = true
            oldLine = starts.oldStart
            newLine = starts.newStart
            continue
        }

        guard inHunk else { continue }

        // 複数ファイルやメタセクションの境界に到達した場合はハンクを抜ける
        if rawLine.hasPrefix("diff --git ") {
            inHunk = false
            continue
        }

        if rawLine.hasPrefix("+") {
            guard appendLine(.addition, newLineNumber: newLine, text: String(rawLine.dropFirst())) else { break }
            newLine += 1
        } else if rawLine.hasPrefix("-") {
            guard appendLine(.deletion, oldLineNumber: oldLine, text: String(rawLine.dropFirst())) else { break }
            oldLine += 1
        } else if rawLine.hasPrefix(" ") {
            guard appendLine(.context, oldLineNumber: oldLine, newLineNumber: newLine, text: String(rawLine.dropFirst())) else { break }
            oldLine += 1
            newLine += 1
        } else if rawLine.hasPrefix("\\") {
            guard appendLine(.metadata, text: String(rawLine)) else { break }
        }
    }

    guard !lines.isEmpty else { return .empty }
    return .lines(lines, isTruncated: isTruncated)
}

/// 未追跡の新規ファイルデータから、全行追加の差分プレビューを構築する。
nonisolated func buildAddedFileDiffPreview(
    from data: Data,
    maxLines: Int = defaultMaxFileDiffPreviewLines
) -> FileDiffPreviewContent {
    guard !data.isEmpty else { return .empty }
    if isBinaryFileData(data) {
        return .binary
    }
    guard let text = String(data: data, encoding: .utf8) else {
        return .binary
    }

    var rawLines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    if rawLines.last?.isEmpty == true {
        rawLines.removeLast()
    }
    guard !rawLines.isEmpty else { return .empty }

    let isTruncated = rawLines.count > maxLines
    let visibleLines = rawLines.prefix(maxLines)
    let lines = visibleLines.enumerated().map { index, line in
        FileDiffLine(
            id: index,
            kind: .addition,
            oldLineNumber: nil,
            newLineNumber: index + 1,
            text: String(line)
        )
    }
    return .lines(lines, isTruncated: isTruncated)
}

/// 副作用: 指定ファイルをディスクから読み込み、新規ファイル向けの差分プレビューを生成する。
private nonisolated func readAddedFileDiffPreview(
    at path: String,
    maxLines: Int
) async -> FileDiffPreviewContent {
    await Task.detached(priority: .userInitiated) {
        let url = URL(fileURLWithPath: path)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let fileType = attributes[.type] as? FileAttributeType,
              fileType == .typeRegular else {
            return .empty
        }
        let size = (attributes[.size] as? Int) ?? 0
        guard size > 0 else { return .empty }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .empty
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxPreviewFileBytes) else {
            return .empty
        }
        let content = buildAddedFileDiffPreview(from: data, maxLines: maxLines)
        if case .lines(let lines, _) = content, size > maxPreviewFileBytes {
            return .lines(lines, isTruncated: true)
        }
        return content
    }.value
}

private nonisolated let gitEmptyTreeHash = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

/// 副作用: 指定ファイルの git diff（未追跡ファイルの場合はファイル内容）を取得し、プレビュー用データを返す。
nonisolated func fetchGitFileDiff(
    for file: FileChangeSummary,
    at cwd: String,
    maxLines: Int = defaultMaxFileDiffPreviewLines
) async -> FileDiffPreviewContent {
    guard FileManager.default.fileExists(atPath: cwd) else {
        return .empty
    }

    if file.isUntracked {
        return await readAddedFileDiffPreview(at: file.path, maxLines: maxLines)
    }

    let headDiff = try? await runProcess(
        executablePath: "/usr/bin/git",
        arguments: ["diff", "--no-color", "--no-ext-diff", "HEAD", "--", file.path],
        workingDirectory: cwd
    )

    let diffOutput: String?
    if let headDiff, headDiff.status == 0 {
        diffOutput = headDiff.stdout
    } else {
        // 初回コミット前（unborn HEAD）は空ツリーと比較して staged + unstaged を一括取得する
        let emptyTreeDiff = try? await runProcess(
            executablePath: "/usr/bin/git",
            arguments: ["diff", "--no-color", "--no-ext-diff", gitEmptyTreeHash, "--", file.path],
            workingDirectory: cwd
        )
        diffOutput = emptyTreeDiff?.status == 0 ? emptyTreeDiff?.stdout : nil
    }

    guard let diffOutput, !diffOutput.isEmpty else {
        return .empty
    }
    return parseUnifiedDiff(diffOutput, maxLines: maxLines)
}
