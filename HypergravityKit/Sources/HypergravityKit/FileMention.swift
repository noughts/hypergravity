import Foundation

nonisolated struct ActiveFileMention: Equatable, Sendable {
    let query: String
    let range: Range<String.Index>
}

nonisolated struct FileMentionCandidate: Identifiable, Equatable, Sendable {
    let relativePath: String
    let fileName: String
    let directoryPath: String
    let fileNameMatchedIndices: [Int]
    let directoryMatchedIndices: [Int]
    let score: Int

    var id: String { relativePath }
}

nonisolated struct FileMentionReplacement: Equatable, Sendable {
    let text: String
    let cursorOffset: Int
}

// MARK: - Pure Parsing & Replacement

/// 入力テキストのカーソル位置（省略時は末尾）直前にアクティブな `@` メンションがあれば抽出する。
/// `@` の直前が空白または先頭である場合のみ反応し、`user@example.com` 等は誤検知しない。
nonisolated func activeFileMention(
    in text: String,
    cursor: String.Index? = nil
) -> ActiveFileMention? {
    let endIndex = cursor.map { min(max($0, text.startIndex), text.endIndex) } ?? text.endIndex
    var index = endIndex

    while index > text.startIndex {
        let prev = text.index(before: index)
        let ch = text[prev]
        if ch.isWhitespace {
            return nil
        }
        if ch == "@" {
            if prev == text.startIndex || text[text.index(before: prev)].isWhitespace {
                let queryStart = text.index(after: prev)
                let query = String(text[queryStart..<endIndex])
                return ActiveFileMention(query: query, range: prev..<endIndex)
            }
            return nil
        }
        index = prev
    }

    return nil
}

/// アクティブな `@query` を選択されたファイルパスで置換し、新しいテキストとカーソル文字位置を返す。
nonisolated func applyingFileMention(
    _ relativePath: String,
    replacing mention: ActiveFileMention,
    in text: String
) -> FileMentionReplacement {
    let needsQuotes = relativePath.contains(where: \.isWhitespace)
    let mentionToken = needsQuotes ? "@\"\(relativePath)\"" : "@\(relativePath)"
    let hasTrailingWhitespace = mention.range.upperBound < text.endIndex
        && text[mention.range.upperBound].isWhitespace
    let insertion = hasTrailingWhitespace ? mentionToken : "\(mentionToken) "

    var updated = text
    let prefixCount = text.distance(from: text.startIndex, to: mention.range.lowerBound)
    updated.replaceSubrange(mention.range, with: insertion)
    let cursorOffset = prefixCount + insertion.count
    return FileMentionReplacement(text: updated, cursorOffset: cursorOffset)
}

// MARK: - Pure Fuzzy Matching

/// ワークスペース内の相対パス一覧をクエリでファジー検索・スコア順に並べて返す。
nonisolated func matchFileMentionCandidates(
    query: String,
    paths: [String],
    limit: Int = 30
) -> [FileMentionCandidate] {
    guard limit > 0, !paths.isEmpty else { return [] }

    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmedQuery.isEmpty {
        return paths
            .sorted { lhs, rhs in
                let lhsDepth = lhs.count { $0 == "/" }
                let rhsDepth = rhs.count { $0 == "/" }
                if lhsDepth != rhsDepth { return lhsDepth < rhsDepth }
                return lhs.localizedStandardCompare(rhs) == .orderedAscending
            }
            .prefix(limit)
            .map { path in
                let (dir, name) = splitRelativePath(path)
                return FileMentionCandidate(
                    relativePath: path,
                    fileName: name,
                    directoryPath: dir,
                    fileNameMatchedIndices: [],
                    directoryMatchedIndices: [],
                    score: 0
                )
            }
    }

    let queryChars = Array(trimmedQuery.lowercased())
    let queryHasSlash = queryChars.contains("/")
    var candidates: [FileMentionCandidate] = []
    candidates.reserveCapacity(min(paths.count, 64))

    for path in paths {
        let (directoryPath, fileName) = splitRelativePath(path)

        if !queryHasSlash, let nameMatch = bestFuzzyMatch(queryChars: queryChars, target: fileName) {
            // ファイル名だけで一致する場合は高優先度
            let score = nameMatch.score + 200 - min(path.count, 100) / 4
            candidates.append(
                FileMentionCandidate(
                    relativePath: path,
                    fileName: fileName,
                    directoryPath: directoryPath,
                    fileNameMatchedIndices: nameMatch.indices,
                    directoryMatchedIndices: [],
                    score: score
                )
            )
            continue
        }

        if let pathMatch = bestFuzzyMatch(queryChars: queryChars, target: path) {
            let dirCount = directoryPath.count
            let fileNameOffset = directoryPath.isEmpty ? 0 : dirCount + 1
            var dirIndices: [Int] = []
            var nameIndices: [Int] = []
            for idx in pathMatch.indices {
                if !directoryPath.isEmpty && idx < dirCount {
                    dirIndices.append(idx)
                } else if idx >= fileNameOffset {
                    nameIndices.append(idx - fileNameOffset)
                }
            }
            let score = pathMatch.score + (nameIndices.isEmpty ? 0 : 20)
            candidates.append(
                FileMentionCandidate(
                    relativePath: path,
                    fileName: fileName,
                    directoryPath: directoryPath,
                    fileNameMatchedIndices: nameIndices,
                    directoryMatchedIndices: dirIndices,
                    score: score
                )
            )
        }
    }

    candidates.sort { lhs, rhs in
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        if lhs.fileName.count != rhs.fileName.count { return lhs.fileName.count < rhs.fileName.count }
        if lhs.relativePath.count != rhs.relativePath.count { return lhs.relativePath.count < rhs.relativePath.count }
        return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
    }

    if candidates.count > limit {
        return Array(candidates.prefix(limit))
    }
    return candidates
}

private nonisolated struct FuzzyMatchResult {
    let score: Int
    let indices: [Int]
}

private nonisolated func splitRelativePath(_ relativePath: String) -> (directory: String, fileName: String) {
    guard let slashIndex = relativePath.lastIndex(of: "/") else {
        return ("", relativePath)
    }
    let dir = String(relativePath[..<slashIndex])
    let name = String(relativePath[relativePath.index(after: slashIndex)...])
    return (dir, name)
}

/// ターゲット文字列に対するクエリの最適部分列マッチ（境界・連続一致優先）を計算する。
private nonisolated func bestFuzzyMatch(queryChars: [Character], target: String) -> FuzzyMatchResult? {
    let m = queryChars.count
    guard m > 0 else { return nil }

    // ゼロアロケーションの事前チェック: 部分列として一致しなければ即座に弾く
    var qIdx = 0
    for ch in target {
        let lower = ch.isASCII ? Character(ch.lowercased()) : (ch.lowercased().first ?? ch)
        if lower == queryChars[qIdx] {
            qIdx += 1
            if qIdx == m { break }
        }
    }
    guard qIdx == m else { return nil }

    let origChars = Array(target)
    let n = origChars.count
    guard n >= m else { return nil }

    let lowerChars = origChars.map { $0.lowercased().first ?? $0 }

    // 各文字位置の境界ボーナスを事前計算
    var positionBonus = [Int](repeating: 0, count: n)
    for j in 0..<n {
        if j == 0 {
            positionBonus[j] = 24
        } else {
            let prev = origChars[j - 1]
            let curr = origChars[j]
            if prev == "/" {
                positionBonus[j] = 22
            } else if prev == "-" || prev == "_" || prev == "." || prev == " " {
                positionBonus[j] = 16
            } else if prev.isLowercase && curr.isUppercase {
                positionBonus[j] = 16
            }
        }
    }

    let negInf = Int.min / 4
    // dp[i * n + j]: queryChars[0...i] を lowerChars[0...j] で lowerChars[j] を末尾として一致させた最大スコア
    var dp = [Int](repeating: negInf, count: m * n)
    var parent = [Int](repeating: -1, count: m * n)

    for j in 0..<n where lowerChars[j] == queryChars[0] {
        dp[j] = positionBonus[j] - j
    }

    if m > 1 {
        for i in 1..<m {
            let prevRowOffset = (i - 1) * n
            let currRowOffset = i * n
            let qc = queryChars[i]

            var bestPrevNonAdjScore = negInf
            var bestPrevNonAdjIdx = -1

            for j in i..<n {
                // j - 2 以前からの遷移候補を更新
                if j >= 2 {
                    let candidateIdx = j - 2
                    let candidateScore = dp[prevRowOffset + candidateIdx]
                    if candidateScore > negInf {
                        // 距離ペナルティを考慮しつつベストを更新
                        let adjusted = candidateScore + candidateIdx
                        if adjusted > bestPrevNonAdjScore {
                            bestPrevNonAdjScore = adjusted
                            bestPrevNonAdjIdx = candidateIdx
                        }
                    }
                }

                guard lowerChars[j] == qc else { continue }

                var bestScore = negInf
                var bestParent = -1

                // 連続一致 (j - 1 -> j)
                let adjScore = dp[prevRowOffset + (j - 1)]
                if adjScore > negInf {
                    let score = adjScore + 28 + positionBonus[j]
                    bestScore = score
                    bestParent = j - 1
                }

                // 非連続一致 (k <= j - 2 -> j)
                if bestPrevNonAdjIdx >= 0 {
                    let score = bestPrevNonAdjScore - j + positionBonus[j]
                    if score > bestScore {
                        bestScore = score
                        bestParent = bestPrevNonAdjIdx
                    }
                }

                if bestParent >= 0 {
                    dp[currRowOffset + j] = bestScore
                    parent[currRowOffset + j] = bestParent
                }
            }
        }
    }

    let lastRowOffset = (m - 1) * n
    var bestEndIdx = -1
    var bestFinalScore = negInf
    for j in (m - 1)..<n {
        let s = dp[lastRowOffset + j]
        if s > bestFinalScore {
            bestFinalScore = s
            bestEndIdx = j
        }
    }

    guard bestEndIdx >= 0 else { return nil }

    var indices = [Int](repeating: 0, count: m)
    var curr = bestEndIdx
    for i in stride(from: m - 1, through: 0, by: -1) {
        indices[i] = curr
        curr = parent[i * n + curr]
    }

    // ターゲットが短いほどわずかに優遇
    let finalScore = bestFinalScore - (n - m) / 3
    return FuzzyMatchResult(score: finalScore, indices: indices)
}

// MARK: - Git / Filesystem Listing

/// `git ls-files --cached --others --exclude-standard -z` の出力を相対パス配列にパースする。
nonisolated func parseGitLsFilesZ(_ output: String) -> [String] {
    guard !output.isEmpty else { return [] }
    var seen: Set<String> = []
    var result: [String] = []
    for token in output.split(separator: "\0", omittingEmptySubsequences: true) {
        let path = String(token)
        if seen.insert(path).inserted {
            result.append(path)
        }
    }
    return result
}

private nonisolated let excludedWalkDirectoryNames: Set<String> = [
    ".git", ".build", ".swiftpm", "node_modules", "DerivedData", "Pods", "build", ".next", "dist"
]

/// 副作用: ワークスペース配下のファイル一覧（相対パス）を取得する。
/// Git リポジトリなら `.gitignore` を尊重する `git ls-files` を使い、そうでなければディレクトリを走査する。
nonisolated func listWorkspaceFiles(in directoryPath: String, maxFiles: Int = 20_000) async -> [String] {
    guard !directoryPath.isEmpty else { return [] }

    if let gitOutput = try? await runProcess(
        executablePath: "/usr/bin/git",
        arguments: ["-C", directoryPath, "ls-files", "--cached", "--others", "--exclude-standard", "-z"]
    ), gitOutput.status == 0 {
        let files = parseGitLsFilesZ(gitOutput.stdout)
        if files.count > maxFiles {
            return Array(files.prefix(maxFiles))
        }
        return files
    }

    return await Task.detached(priority: .userInitiated) {
        walkWorkspaceFiles(in: directoryPath, maxFiles: maxFiles)
    }.value
}

private nonisolated func walkWorkspaceFiles(in directoryPath: String, maxFiles: Int) -> [String] {
    let rootURL = URL(fileURLWithPath: directoryPath).standardizedFileURL
    let rootPath = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
    guard let enumerator = FileManager.default.enumerator(
        at: rootURL,
        includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
    ) else {
        return []
    }

    var files: [String] = []
    for case let fileURL as URL in enumerator {
        if files.count >= maxFiles { break }
        let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        if values?.isDirectory == true {
            if excludedWalkDirectoryNames.contains(fileURL.lastPathComponent) {
                enumerator.skipDescendants()
            }
            continue
        }
        guard values?.isRegularFile == true else { continue }
        let fullPath = fileURL.standardizedFileURL.path
        guard fullPath.hasPrefix(rootPath) else { continue }
        let relative = String(fullPath.dropFirst(rootPath.count))
        if !relative.isEmpty {
            files.append(relative)
        }
    }
    return files
}
