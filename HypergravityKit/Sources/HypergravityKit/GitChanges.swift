import Foundation

nonisolated struct FileChangeSummary: Identifiable, Equatable, Sendable {
    let path: String
    let addedLines: Int
    let removedLines: Int
    let isNewFile: Bool

    var id: String { path }

    var fileName: String {
        URL(fileURLWithPath: path).lastPathComponent
    }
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

/// テキストデータの行数を数える。先頭 8KB に NUL バイトを含む場合はバイナリとみなして 0 を返す。
nonisolated func countLinesInFileData(_ data: Data) -> Int {
    guard !data.isEmpty else { return 0 }
    let binaryProbeLength = min(data.count, 8_192)
    if data.prefix(binaryProbeLength).contains(0) {
        return 0
    }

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
            isNewFile: entry.isNewFile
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
