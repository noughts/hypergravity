import Foundation
import Testing
@testable import HypergravityKit

struct ConversationStorageTests {
    @Test func buildsListAndCleanArguments() {
        #expect(
            agyConversationsListArguments()
                == ["conversations", "list", "--limit", "0", "--sort", "size"]
        )
        #expect(
            agyConversationsListArguments(limit: 20)
                == ["conversations", "list", "--limit", "20", "--sort", "size"]
        )
        #expect(
            agyConversationsListArguments(limit: -5)
                == ["conversations", "list", "--limit", "0", "--sort", "size"]
        )
        #expect(
            agyConversationsCleanArguments(ids: ["id-1", "id-2"])
                == ["conversations", "clean", "--yes", "id-1", "id-2"]
        )
    }

    @Test func parsesAgyConversationsListOutput() {
        let stdout = """
        Saved conversations: 44 (total 153.3 MB)

        ID                                    SIZE      MODIFIED          STATUS   TITLE
        b6870b3b-0222-421b-9cc6-b15e5ad81786  13.5 MB   2026-12-11 02:37  running  Agy Projects  GUI Wrapper
        e3c4578c-bc03-4b0d-b790-bcaee1a2c1f6  12.5 MB   2026-12-10 05:40  idle     ACPとagyのセッションアーカイブ
        7276771e-85bb-4ed1-85e3-1cb9ba5bda34  416.0 KB  2026-12-08 23:33  idle     (untitled)

        Showing 3 of 44 conversations (use --limit 0 to show all).
        """

        let snapshot = parseConversationStorageList(from: stdout)
        #expect(snapshot.conversations.count == 3)

        let first = snapshot.conversations[0]
        #expect(first.id == "b6870b3b-0222-421b-9cc6-b15e5ad81786")
        #expect(first.sizeText == "13.5 MB")
        #expect(first.modifiedText == "2026-12-11 02:37")
        #expect(first.title == "Agy Projects  GUI Wrapper")

        let third = snapshot.conversations[2]
        #expect(third.sizeText == "416.0 KB")
        #expect(third.title == "(untitled)")
    }

    @Test func parsesEmptyConversationsListOutput() {
        let snapshot = parseConversationStorageList(from: "No saved conversations.\n")
        #expect(snapshot.conversations.isEmpty)
    }

    @Test func parsesCleanConversationReclaimedSize() {
        let output = """
        Matched 2 conversation(s) to delete (22.5 MB on disk):
          ID                                    SIZE     MODIFIED    ROLE  TITLE
          e3c4578c-bc03-4b0d-b790-bcaee1a2c1f6  12.5 MB  2026-12-10  main  First Conversation
        Deleted 1 conversation(s), reclaimed 12.5 MB.
        """
        #expect(parseCleanConversationReclaimedSize(from: output) == "12.5 MB")
        #expect(parseCleanConversationReclaimedSize(from: "No conversations matched.\n") == nil)
    }

    @Test func windowNavigationTitleShowsStorage() {
        #expect(
            windowNavigationTitle(
                selectedUtilityPage: .storage,
                isConnected: true,
                activeSessionTitle: "Session"
            ) == String(localized: "Storage")
        )
    }

    @Test func buildsUnusedSessionCleanupItemsAndCalculatesPlanBytes() {
        let snapshot = ConversationStorageSnapshot(
            conversations: [
                SavedConversationItem(
                    id: "AAA-111",
                    sizeText: "12.5 MB",
                    modifiedText: "2026-12-10 05:40",
                    title: "Fallback Title From Disk"
                )
            ]
        )
        let archived = [
            ACPSessionSummary(sessionId: "aaa-111", cwd: "/tmp/wt1", title: "  ", updatedAt: nil),
            ACPSessionSummary(sessionId: "AAA-111", cwd: "/tmp/wt1", title: "Duplicate", updatedAt: nil),
            ACPSessionSummary(sessionId: "bbb-222", cwd: "/tmp/wt2", title: "Archived Without Disk File", updatedAt: nil)
        ]

        let items = buildUnusedSessionCleanupItems(archivedSessions: archived, snapshot: snapshot)
        #expect(items.count == 2)
        #expect(items[0].id == "aaa-111")
        #expect(items[0].title == "Fallback Title From Disk")
        #expect(items[0].sizeText == "12.5 MB")
        #expect(items[0].existsOnDisk)
        #expect(items[1].id == "bbb-222")
        #expect(items[1].title == "Archived Without Disk File")
        #expect(items[1].sizeText == nil)
        #expect(!items[1].existsOnDisk)

        let cleanWorktree = ManagedWorktreeCandidate(
            path: "/Users/example/.hypergravity/worktrees/repo/clean-wt",
            repositorySlug: "repo",
            worktreeName: "clean-wt",
            branchName: "hypergravity/clean-wt",
            mainRepositoryRoot: "/Users/example/repo",
            status: .clean,
            reason: .archivedSession,
            sizeBytes: 1_000_000_000
        )
        let dirtyWorktree = ManagedWorktreeCandidate(
            path: "/Users/example/.hypergravity/worktrees/repo/dirty-wt",
            repositorySlug: "repo",
            worktreeName: "dirty-wt",
            branchName: "hypergravity/dirty-wt",
            mainRepositoryRoot: "/Users/example/repo",
            status: .dirty,
            reason: .orphaned,
            sizeBytes: 2_500_000_000
        )

        let mixedPlan = UnusedCleanupPlan(archivedSessions: [], worktrees: [dirtyWorktree, cleanWorktree])
        #expect(mixedPlan.totalWorktreeBytes == 3_500_000_000)
        #expect(mixedPlan.cleanWorktreeBytes == 1_000_000_000)
        #expect(mixedPlan.dirtyWorktreeBytes == 2_500_000_000)
        #expect(mixedPlan.selectedWorktreeBytes(includeDirty: false) == 1_000_000_000)
        #expect(mixedPlan.selectedWorktreeBytes(includeDirty: true) == 3_500_000_000)
        #expect(mixedPlan.selectedWorktreeCount(includeDirty: false) == 1)
        #expect(mixedPlan.selectedWorktreeCount(includeDirty: true) == 2)

        let dirtyOnlyPlan = UnusedCleanupPlan(archivedSessions: [], worktrees: [dirtyWorktree])
        #expect(!dirtyOnlyPlan.isEmpty)
        #expect(dirtyOnlyPlan.dirtyWorktreeCount == 1)
        #expect(!dirtyOnlyPlan.hasDeletableTargets(includeDirty: false))
        #expect(dirtyOnlyPlan.hasDeletableTargets(includeDirty: true))
    }

    @Test func formatsUnusedCleanupSummaryForVariousOutcomes() {
        let combined = formatUnusedCleanupSummary(
            deletedSessionCount: 2,
            reclaimedSizeText: "22.5 MB",
            worktreeSummary: WorktreeRemovalSummary(
                removedCount: 3,
                removedBytes: 5_000_000_000,
                skippedDirtyCount: 1,
                failedCount: 0
            )
        )
        #expect(combined.contains("2"))
        #expect(combined.contains("22.5 MB"))
        #expect(combined.contains("3"))
        #expect(combined.contains("5 GB"))
        #expect(combined.contains("1"))

        let nothing = formatUnusedCleanupSummary(
            deletedSessionCount: 0,
            reclaimedSizeText: nil,
            worktreeSummary: WorktreeRemovalSummary(removedCount: 0, removedBytes: 0, skippedDirtyCount: 0, failedCount: 0)
        )
        #expect(!nothing.isEmpty)
    }
}
