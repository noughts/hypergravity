#if DEBUG
import Foundation
import SwiftUI

// SidebarView.swift 内に #Preview を置くと Xcode Previews の動的置換により
// macOS の OutlineListCoordinator (TableViewListCore_Mac2) でクラッシュするため、
// プレビュー定義を別ファイルに分離している。

private func sidebarPreview(
    configure: (HypergravityStore, String) -> Void
) -> some View {
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    let now = ISO8601DateFormatter().string(from: Date())
    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.27",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    configure(store, now)
    return ContentView(store: store)
        .frame(width: 980, height: 640)
}

#Preview("Sidebar - Pull Request Statuses") {
    sidebarPreview { store, now in
        let cwdOpen = "/Users/noughts/.hypergravity/worktrees/hypergravity/swift-falcon-517e"
        let cwdQueue = "/Users/noughts/.hypergravity/worktrees/hypergravity/gold-pebble-236d"
        let cwdDraft = "/Users/noughts/.hypergravity/worktrees/hypergravity/brisk-summit-ab5f"
        let cwdMerged = "/Users/noughts/.hypergravity/worktrees/hypergravity/calm-harbor-91c2"
        let cwdClosed = "/Users/noughts/.hypergravity/worktrees/hypergravity/quiet-ridge-44a1"
        let cwdNoPR = "/Users/noughts/Developer/hypergravity"

        store.sessions = [
            ACPSessionSummary(sessionId: "s-open", cwd: cwdOpen, title: "Show PR status in sidebar", updatedAt: now),
            ACPSessionSummary(sessionId: "s-queue", cwd: cwdQueue, title: "Queue PR for merge", updatedAt: now),
            ACPSessionSummary(sessionId: "s-draft", cwd: cwdDraft, title: "WIP: Refactor session rail", updatedAt: now),
            ACPSessionSummary(sessionId: "s-merged", cwd: cwdMerged, title: "Enlarge session rail fonts", updatedAt: now),
            ACPSessionSummary(sessionId: "s-closed", cwd: cwdClosed, title: "Closed experiment", updatedAt: now),
            ACPSessionSummary(sessionId: "s-nopr", cwd: cwdNoPR, title: "Local investigation", updatedAt: now)
        ]
        store.pullRequestsByCwd = [
            cwdOpen: GitHubPullRequest(
                number: 61,
                title: "Show PR status in sidebar",
                url: URL(string: "https://github.com/noughts/hypergravity/pull/61")!,
                status: .open,
                mergeableState: .conflicting,
                headRefName: "hypergravity/swift-falcon-517e",
                checks: PullRequestChecksSummary(passed: 34, failed: 0, pending: 2, skipped: 0)
            ),
            cwdQueue: GitHubPullRequest(
                number: 60,
                title: "Queue PR for merge",
                url: URL(string: "https://github.com/noughts/hypergravity/pull/60")!,
                status: .inMergeQueue(position: 2),
                headRefName: "hypergravity/gold-pebble-236d",
                checks: PullRequestChecksSummary(passed: 10, failed: 0, pending: 1, skipped: 0)
            ),
            cwdDraft: GitHubPullRequest(
                number: 59,
                title: "WIP: Refactor session rail",
                url: URL(string: "https://github.com/noughts/hypergravity/pull/59")!,
                status: .draft,
                headRefName: "hypergravity/brisk-summit-ab5f"
            ),
            cwdMerged: GitHubPullRequest(
                number: 58,
                title: "Enlarge session rail fonts",
                url: URL(string: "https://github.com/noughts/hypergravity/pull/58")!,
                status: .merged,
                headRefName: "hypergravity/calm-harbor-91c2"
            ),
            cwdClosed: GitHubPullRequest(
                number: 57,
                title: "Closed experiment",
                url: URL(string: "https://github.com/noughts/hypergravity/pull/57")!,
                status: .closed,
                headRefName: "hypergravity/quiet-ridge-44a1"
            )
        ]
        store.loadedSessions["s-open"] = SessionState(
            sessionId: "s-open",
            cwd: cwdOpen,
            title: "Show PR status in sidebar",
            updatedAt: now,
            gitBranch: "hypergravity/swift-falcon-517e",
            isWorktree: true
        )
        store.activeSessionId = "s-open"
    }
}

#Preview("Grouped Sessions") {
    sidebarPreview { store, now in
        let hypergravityCwd = "/Users/noughts/Developer/hypergravity"
        let wanderlandCwd = "/Users/noughts/Developer/wanderland"

        store.sessions = [
            ACPSessionSummary(sessionId: "s-hg-1", cwd: hypergravityCwd, title: "AutoFix Capability in agy", updatedAt: now),
            ACPSessionSummary(sessionId: "s-wl-1", cwd: wanderlandCwd, title: "マイページのフォロー新着削除", updatedAt: now),
            ACPSessionSummary(sessionId: "s-hg-2", cwd: hypergravityCwd, title: "Group sessions by project", updatedAt: now),
            ACPSessionSummary(sessionId: "s-wl-2", cwd: wanderlandCwd, title: "Improve map marker placement", updatedAt: now)
        ]
        store.pullRequestsByCwd = [
            wanderlandCwd: GitHubPullRequest(
                number: 6201,
                title: "マイページのフォロー新着削除",
                url: URL(string: "https://github.com/smartnews/wanderland/pull/6201")!,
                status: .draft,
                headRefName: "fix/mypage-follow"
            )
        ]
        store.loadedSessions["s-hg-1"] = SessionState(
            sessionId: "s-hg-1",
            cwd: hypergravityCwd,
            title: "AutoFix Capability in agy",
            updatedAt: now,
            isRunning: true
        )
        store.loadedSessions["s-hg-2"] = SessionState(
            sessionId: "s-hg-2",
            cwd: hypergravityCwd,
            title: "Group sessions by project",
            updatedAt: now,
            isRunning: true,
            isWaitingForBackgroundTasks: true
        )
        store.unreadSessionIds = ["s-wl-1", "s-wl-2"]
        store.activeSessionId = "s-hg-1"
    }
}

#Preview("Archived Sessions") {
    sidebarPreview { store, now in
        let cwd = "/Users/noughts/Developer/hypergravity"

        store.sessions = [
            ACPSessionSummary(sessionId: "s-active-1", cwd: cwd, title: "Add session archiving", updatedAt: now),
            ACPSessionSummary(sessionId: "s-active-2", cwd: cwd, title: "Fix sidebar layout", updatedAt: now),
            ACPSessionSummary(sessionId: "s-archived-1", cwd: cwd, title: "Old investigation", updatedAt: now),
            ACPSessionSummary(sessionId: "s-archived-2", cwd: cwd, title: "Completed refactor", updatedAt: now)
        ]
        store.archivedSessionIds = ["s-archived-1", "s-archived-2"]
        store.loadedSessions["s-active-1"] = SessionState(
            sessionId: "s-active-1",
            cwd: cwd,
            title: "Add session archiving",
            updatedAt: now
        )
        store.activeSessionId = "s-active-1"
    }
}
#endif
