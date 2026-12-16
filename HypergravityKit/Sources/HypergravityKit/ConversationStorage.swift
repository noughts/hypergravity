import Foundation

private nonisolated func isUntitledConversationTitle(_ title: String) -> Bool {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty || trimmed == "(untitled)"
}

/// `agy conversations list` の 1 行に対応する保存済み会話。
nonisolated struct SavedConversationItem: Identifiable, Equatable, Sendable {
    let id: String
    let sizeText: String
    let modifiedText: String
    let title: String
}

/// `agy conversations list` のスナップショット。Source of Truth は常に `agy` 側。
nonisolated struct ConversationStorageSnapshot: Equatable, Sendable {
    let conversations: [SavedConversationItem]
}

/// 使わなくなったセッション整理の対象となるアーカイブ済みセッション。
nonisolated struct UnusedSessionCleanupItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let sizeText: String?
    let modifiedText: String?
    let existsOnDisk: Bool

    var isUntitled: Bool {
        isUntitledConversationTitle(title)
    }
}

/// アーカイブ済みセッションと未使用ワークツリーの一括整理プラン。
nonisolated struct UnusedCleanupPlan: Equatable, Sendable {
    let archivedSessions: [UnusedSessionCleanupItem]
    let worktrees: [ManagedWorktreeCandidate]

    var dirtyWorktreeCount: Int {
        worktrees.count(where: { $0.status.requiresForceRemoval })
    }

    var totalWorktreeBytes: Int64 {
        worktrees.reduce(into: 0) { $0 += $1.sizeBytes }
    }

    var dirtyWorktreeBytes: Int64 {
        worktrees.reduce(into: 0) { total, item in
            if item.status.requiresForceRemoval {
                total += item.sizeBytes
            }
        }
    }

    var cleanWorktreeBytes: Int64 {
        totalWorktreeBytes - dirtyWorktreeBytes
    }

    var isEmpty: Bool {
        archivedSessions.isEmpty && worktrees.isEmpty
    }

    func selectedWorktreeCount(includeDirty: Bool) -> Int {
        includeDirty ? worktrees.count : worktrees.count - dirtyWorktreeCount
    }

    func selectedWorktreeBytes(includeDirty: Bool) -> Int64 {
        includeDirty ? totalWorktreeBytes : cleanWorktreeBytes
    }

    func hasDeletableTargets(includeDirty: Bool) -> Bool {
        !archivedSessions.isEmpty || selectedWorktreeCount(includeDirty: includeDirty) > 0
    }
}

// MARK: - Pure Argument Builders & Helpers

nonisolated func agyConversationsListArguments(limit: Int = 0) -> [String] {
    ["conversations", "list", "--limit", String(max(limit, 0)), "--sort", "size"]
}

nonisolated func agyConversationsCleanArguments(ids: [String]) -> [String] {
    ["conversations", "clean", "--yes"] + ids
}

/// アーカイブ済みセッション一覧とストレージスナップショットから、削除対象の項目リストを組み立てる。
nonisolated func buildUnusedSessionCleanupItems(
    archivedSessions: [ACPSessionSummary],
    snapshot: ConversationStorageSnapshot?
) -> [UnusedSessionCleanupItem] {
    var savedById: [String: SavedConversationItem] = [:]
    if let snapshot {
        for item in snapshot.conversations {
            savedById[item.id.lowercased()] = item
        }
    }

    var seen: Set<String> = []
    var items: [UnusedSessionCleanupItem] = []
    for session in archivedSessions {
        let key = session.sessionId.lowercased()
        guard seen.insert(key).inserted else { continue }
        let saved = savedById[key]
        let summaryTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = summaryTitle.isEmpty ? (saved?.title ?? "") : summaryTitle
        items.append(
            UnusedSessionCleanupItem(
                id: session.sessionId,
                title: resolvedTitle,
                sizeText: saved?.sizeText,
                modifiedText: saved?.modifiedText,
                existsOnDisk: saved != nil
            )
        )
    }
    return items
}

/// 使わなくなったワークツリー・アーカイブ済みセッションの一括削除結果をユーザー向けメッセージに整形する。
nonisolated func formatUnusedCleanupSummary(
    deletedSessionCount: Int,
    reclaimedSizeText: String?,
    worktreeSummary: WorktreeRemovalSummary
) -> String {
    var parts: [String] = []
    let freedWorktreeText = worktreeSummary.removedBytes > 0
        ? formatStorageByteCount(worktreeSummary.removedBytes)
        : nil

    if worktreeSummary.removedCount == 1 {
        if let freedWorktreeText {
            parts.append(String(localized: "Removed 1 unused worktree (\(freedWorktreeText) freed)"))
        } else {
            parts.append(String(localized: "Removed 1 unused worktree"))
        }
    } else if worktreeSummary.removedCount > 1 {
        if let freedWorktreeText {
            parts.append(String(localized: "Removed \(worktreeSummary.removedCount) unused worktrees (\(freedWorktreeText) freed)"))
        } else {
            parts.append(String(localized: "Removed \(worktreeSummary.removedCount) unused worktrees"))
        }
    }

    if deletedSessionCount == 1 {
        if let reclaimedSizeText, !reclaimedSizeText.isEmpty {
            parts.append(String(localized: "Deleted 1 archived session (\(reclaimedSizeText) reclaimed)"))
        } else {
            parts.append(String(localized: "Deleted 1 archived session"))
        }
    } else if deletedSessionCount > 1 {
        if let reclaimedSizeText, !reclaimedSizeText.isEmpty {
            parts.append(String(localized: "Deleted \(deletedSessionCount) archived sessions (\(reclaimedSizeText) reclaimed)"))
        } else {
            parts.append(String(localized: "Deleted \(deletedSessionCount) archived sessions"))
        }
    }

    var notes: [String] = []
    if worktreeSummary.skippedDirtyCount == 1 {
        notes.append(String(localized: "Skipped 1 worktree with uncommitted changes."))
    } else if worktreeSummary.skippedDirtyCount > 1 {
        notes.append(String(localized: "Skipped \(worktreeSummary.skippedDirtyCount) worktrees with uncommitted changes."))
    }

    if worktreeSummary.failedCount == 1 {
        notes.append(String(localized: "Failed to remove 1 worktree."))
    } else if worktreeSummary.failedCount > 1 {
        notes.append(String(localized: "Failed to remove \(worktreeSummary.failedCount) worktrees."))
    }

    let headline: String
    if parts.isEmpty {
        headline = String(localized: "Nothing was deleted.")
    } else {
        headline = parts.joined(separator: " · ") + "."
    }

    if notes.isEmpty {
        return headline
    }
    return ([headline] + notes).joined(separator: "\n")
}

// MARK: - Pure Parsers

/// `agy conversations list` の標準出力をパースする。
nonisolated func parseConversationStorageList(from stdout: String) -> ConversationStorageSnapshot {
    let lines = stdout.components(separatedBy: .newlines)

    var conversations: [SavedConversationItem] = []
    var inTable = false

    for rawLine in lines {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            if inTable {
                inTable = false
            }
            continue
        }

        if !inTable {
            if isListTableHeader(trimmed) {
                inTable = true
            }
            continue
        }

        if trimmed.hasPrefix("Showing ") {
            inTable = false
            continue
        }
        let columns = splitTabwriterColumns(trimmed, maxColumns: 5)
        guard columns.count >= 4 else {
            inTable = false
            continue
        }
        let title = columns.count >= 5 ? columns[4] : ""
        conversations.append(
            SavedConversationItem(
                id: columns[0],
                sizeText: columns[1],
                modifiedText: columns[2],
                title: title
            )
        )
    }

    return ConversationStorageSnapshot(conversations: conversations)
}

/// `agy conversations clean --yes` の実行結果から解放サイズ文字列（例: `"7.9 MB"`）を抽出する。
nonisolated func parseCleanConversationReclaimedSize(from output: String) -> String? {
    for rawLine in output.components(separatedBy: .newlines) {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if let match = trimmed.firstMatch(of: #/^Deleted\s+\d+\s+conversation\(s\),\s+reclaimed\s+(.+)\.$/#) {
            return String(match.1)
        }
    }
    return nil
}

/// Go の `text/tabwriter` 形式（2 つ以上の連続スペース区切り）で最大 `maxColumns` 列に分割する。
nonisolated func splitTabwriterColumns(_ line: String, maxColumns: Int) -> [String] {
    guard maxColumns > 1 else { return [line] }
    var columns: [String] = []
    var currentStart = line.startIndex
    var index = line.startIndex

    while index < line.endIndex && columns.count < maxColumns - 1 {
        if line[index] == " " {
            let nextIndex = line.index(after: index)
            if nextIndex < line.endIndex && line[nextIndex] == " " {
                let piece = String(line[currentStart..<index]).trimmingCharacters(in: .whitespaces)
                if !piece.isEmpty {
                    columns.append(piece)
                }
                var skip = nextIndex
                while skip < line.endIndex && line[skip] == " " {
                    skip = line.index(after: skip)
                }
                currentStart = skip
                index = skip
                continue
            }
        }
        index = line.index(after: index)
    }

    if currentStart < line.endIndex {
        let tail = String(line[currentStart...]).trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty {
            columns.append(tail)
        }
    }
    return columns
}

// MARK: - Side-Effecting CLI Wrappers

/// 副作用: `agy conversations` サブコマンドを実行し、非ゼロ終了時は `ACPClientError.processTerminated` を投げる。
private nonisolated func runAgyConversations(
    _ arguments: [String],
    executablePath: String
) async throws -> ProcessOutput {
    let output = try await runProcess(executablePath: executablePath, arguments: arguments)
    guard output.status == 0 else {
        throw ACPClientError.processTerminated(
            code: output.status,
            stderr: preferredProcessErrorMessage(output)
        )
    }
    return output
}

/// 副作用: `agy conversations list --limit 0 --sort size` を実行して保存済み会話一覧を取得する。
nonisolated func fetchConversationStorage(
    executablePath: String
) async throws -> ConversationStorageSnapshot {
    let output = try await runAgyConversations(
        agyConversationsListArguments(limit: 0),
        executablePath: executablePath
    )
    return parseConversationStorageList(from: output.stdout)
}

/// 副作用: `agy conversations clean --yes <ids...>` を実行し、解放されたサイズ文字列を返す。
nonisolated func deleteArchivedConversations(
    ids: [String],
    executablePath: String
) async throws -> String? {
    guard !ids.isEmpty else { return nil }
    let output = try await runAgyConversations(
        agyConversationsCleanArguments(ids: ids),
        executablePath: executablePath
    )
    let combined = [output.stdout, output.stderr]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    return parseCleanConversationReclaimedSize(from: combined)
}

// MARK: - Private Parsing Helpers

private nonisolated func preferredProcessErrorMessage(_ output: ProcessOutput) -> String {
    let stderr = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    if !stderr.isEmpty {
        return stderr
    }
    return output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}

private nonisolated func isListTableHeader(_ line: String) -> Bool {
    guard line.hasPrefix("ID") else { return false }
    let tokens = line.split(whereSeparator: \.isWhitespace)
    return tokens.count >= 5
        && tokens[0] == "ID"
        && tokens[1] == "SIZE"
        && tokens[2] == "MODIFIED"
        && tokens[3] == "STATUS"
        && tokens[4] == "TITLE"
}
