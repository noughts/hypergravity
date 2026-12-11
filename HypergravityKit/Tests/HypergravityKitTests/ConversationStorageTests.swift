import Foundation
import Testing
@testable import HypergravityKit

struct ConversationStorageTests {
    @Test func buildsListArguments() {
        #expect(
            agyConversationsListArguments(sort: .size)
                == ["conversations", "list", "--limit", "0", "--sort", "size"]
        )
        #expect(
            agyConversationsListArguments(sort: .age, limit: 20)
                == ["conversations", "list", "--limit", "20", "--sort", "age"]
        )
        #expect(
            agyConversationsListArguments(sort: .size, limit: -5)
                == ["conversations", "list", "--limit", "0", "--sort", "size"]
        )
    }

    @Test func buildsCompactAndBackupActionArguments() {
        #expect(
            agyConversationsActionArguments(for: .compact(ids: []), dryRun: true)
                == ["conversations", "compact", "--dry-run"]
        )
        #expect(
            agyConversationsActionArguments(for: .compact(ids: ["id-1", "id-2"]), dryRun: false)
                == ["conversations", "compact", "--yes", "id-1", "id-2"]
        )
        #expect(
            agyConversationsActionArguments(for: .undoCompact(ids: ["id-1"]), dryRun: true)
                == ["conversations", "compact", "--undo", "--dry-run", "id-1"]
        )
        #expect(
            agyConversationsActionArguments(for: .undoCompact(ids: ["id-1"]), dryRun: false)
                == ["conversations", "compact", "--undo", "--yes", "id-1"]
        )
        #expect(
            agyConversationsActionArguments(for: .deleteBackups(ids: []), dryRun: true)
                == ["conversations", "compact", "--delete-backups", "--dry-run"]
        )
        #expect(
            agyConversationsActionArguments(for: .deleteBackups(ids: ["id-1"]), dryRun: false)
                == ["conversations", "compact", "--delete-backups", "--yes", "id-1"]
        )
    }

    @Test func buildsCleanActionArguments() {
        let filter = ConversationCleanFilter(
            olderThan: " 30d ",
            minSize: " 50MB ",
            keepRecent: 5
        )
        #expect(filter.hasAnyCriteria)
        #expect(
            agyConversationsActionArguments(for: .clean(filter: filter, ids: []), dryRun: true)
                == ["conversations", "clean", "--dry-run", "--older-than", "30d", "--min-size", "50MB", "--keep-recent", "5"]
        )
        #expect(
            agyConversationsActionArguments(for: .clean(filter: ConversationCleanFilter(), ids: ["id-1"]), dryRun: false)
                == ["conversations", "clean", "--yes", "id-1"]
        )
        #expect(!ConversationCleanFilter(olderThan: "  ", minSize: "", keepRecent: 0).hasAnyCriteria)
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
        #expect(snapshot.totalCount == 44)
        #expect(snapshot.totalSizeText == "153.3 MB")
        #expect(snapshot.conversations.count == 3)

        let first = snapshot.conversations[0]
        #expect(first.id == "b6870b3b-0222-421b-9cc6-b15e5ad81786")
        #expect(first.sizeText == "13.5 MB")
        #expect(first.modifiedText == "2026-12-11 02:37")
        #expect(first.status == "running")
        #expect(first.isRunning)
        #expect(!first.isUntitled)
        #expect(first.title == "Agy Projects  GUI Wrapper")

        let second = snapshot.conversations[1]
        #expect(second.title == "ACPとagyのセッションアーカイブ")
        #expect(!second.isRunning)

        let third = snapshot.conversations[2]
        #expect(third.sizeText == "416.0 KB")
        #expect(third.isUntitled)
    }

    @Test func parsesEmptyConversationsListOutput() {
        let snapshot = parseConversationStorageList(from: "No saved conversations.\n")
        #expect(snapshot.totalCount == 0)
        #expect(snapshot.totalSizeText == "0 B")
        #expect(snapshot.conversations.isEmpty)
    }

    @Test func parsesCompactDryRunPreviewWithNotes() {
        let stdout = """
        Matched 2 conversation(s) to compact (22.5 MB on disk):
          ID                                    SIZE     MODIFIED    TITLE
          e3c4578c-bc03-4b0d-b790-bcaee1a2c1f6  12.5 MB  2026-12-10  ACPとagyのセッションアーカイブ
          f6865158-a9c9-4797-9b47-32cd0b22fa4e  10.0 MB  2026-12-10  SwiftUI OnScrollGeometryChange Warning Fix
        Skipping 1 conversation(s) modified in the last 10m0s.
        Originals are kept as backups in /Users/example/.gemini/antigravity-cli/conversations_precompact until you delete them.

        Dry run only; no changes made.
        """

        let preview = parseConversationActionPreview(from: stdout, action: .compact(ids: []))
        #expect(preview.hasMatches)
        #expect(preview.matchedCount == 2)
        #expect(preview.matchedSizeText == "22.5 MB")
        #expect(preview.items.count == 2)
        #expect(preview.items[0].id == "e3c4578c-bc03-4b0d-b790-bcaee1a2c1f6")
        #expect(preview.items[0].role == nil)
        #expect(preview.items[0].title == "ACPとagyのセッションアーカイブ")
        #expect(preview.items[1].sizeText == "10.0 MB")
        #expect(preview.notes.count == 2)
        #expect(preview.notes[0].contains("Skipping 1"))
    }

    @Test func parsesCleanDryRunPreviewWithRoleColumn() {
        let stdout = """
        Matched 2 conversation(s) to delete (22.5 MB on disk):
          ID                                    SIZE     MODIFIED    ROLE  TITLE
          e3c4578c-bc03-4b0d-b790-bcaee1a2c1f6  12.5 MB  2026-12-10  main  ACPとagyのセッションアーカイブ
          f6865158-a9c9-4797-9b47-32cd0b22fa4e  10.0 MB  2026-12-10  sub   Helper Task

        Dry run only; no changes made.
        """

        let action = ConversationStorageAction.clean(
            filter: ConversationCleanFilter(minSize: "10MB", keepRecent: 5),
            ids: []
        )
        let preview = parseConversationActionPreview(from: stdout, action: action)
        #expect(preview.hasMatches)
        #expect(preview.matchedCount == 2)
        #expect(preview.matchedSizeText == "22.5 MB")
        #expect(preview.items.count == 2)
        #expect(preview.items[0].role == "main")
        #expect(preview.items[1].role == "sub")
        #expect(preview.items[1].title == "Helper Task")
        #expect(preview.notes.isEmpty)
    }

    @Test func parsesNoMatchDryRunPreviews() {
        let cleanPreview = parseConversationActionPreview(
            from: "No conversations matched.\n",
            action: .clean(filter: ConversationCleanFilter(olderThan: "365d"), ids: [])
        )
        #expect(!cleanPreview.hasMatches)
        #expect(cleanPreview.matchedCount == 0)
        #expect(cleanPreview.items.isEmpty)
        #expect(cleanPreview.summaryLine == "No conversations matched.")

        let backupPreview = parseConversationActionPreview(
            from: "No pre-compact backups found.\n",
            action: .deleteBackups(ids: [])
        )
        #expect(!backupPreview.hasMatches)
        #expect(backupPreview.summaryLine == "No pre-compact backups found.")
    }

    @Test func extractsUUIDsAndFiltersConversations() {
        let text = "Backup: E3C4578C-BC03-4B0D-B790-BCAEE1A2C1F6 and f6865158-a9c9-4797-9b47-32cd0b22fa4e"
        let ids = extractConversationIDs(from: text)
        #expect(ids == [
            "e3c4578c-bc03-4b0d-b790-bcaee1a2c1f6",
            "f6865158-a9c9-4797-9b47-32cd0b22fa4e"
        ])

        let items = [
            SavedConversationItem(id: "aaa", sizeText: "10 MB", modifiedText: "2026-12-10 01:00", status: "idle", title: "Alpha Feature"),
            SavedConversationItem(id: "bbb", sizeText: "5 MB", modifiedText: "2026-12-10 02:00", status: "running", title: "Beta Fix")
        ]
        #expect(filteredSavedConversations(items, query: "").count == 2)
        #expect(filteredSavedConversations(items, query: "alpha").map(\.id) == ["aaa"])
        #expect(filteredSavedConversations(items, query: "running").map(\.id) == ["bbb"])
        #expect(filteredSavedConversations(items, query: "BBB").map(\.id) == ["bbb"])
    }

    @Test func parsesDeletedSingleConversationResultWithTitle() {
        let output = """
        Matched 1 conversation(s) to delete (7.9 MB on disk):
          ID                                    SIZE    MODIFIED    ROLE  TITLE
          757cfbc6-d4a1-4f56-b697-0956f984b7d3  7.9 MB  2026-12-10  main  token/sec表示されない原因の調査
        Deleted 1 conversation(s), reclaimed 7.9 MB.
        """

        let result = parseConversationActionResult(from: output)
        #expect(
            result == .deletedConversations(
                count: 1,
                reclaimedSizeText: "7.9 MB",
                singleTitle: "token/sec表示されない原因の調査",
                notes: []
            )
        )
    }

    @Test func parsesDeletedSingleUntitledConversationWithoutTitle() {
        let output = """
        Matched 1 conversation(s) to delete (416.0 KB on disk):
          ID                                    SIZE      MODIFIED    ROLE  TITLE
          7276771e-85bb-4ed1-85e3-1cb9ba5bda34  416.0 KB  2026-12-08  main  (untitled)
        Deleted 1 conversation(s), reclaimed 416.0 KB.
        """

        let result = parseConversationActionResult(from: output)
        #expect(
            result == .deletedConversations(
                count: 1,
                reclaimedSizeText: "416.0 KB",
                singleTitle: nil,
                notes: []
            )
        )
    }

    @Test func parsesDeletedConversationsWithSkippedNoteAndMultipleCandidates() {
        let output = """
        Matched 2 conversation(s) to delete (22.5 MB on disk):
          ID                                    SIZE     MODIFIED    ROLE  TITLE
          e3c4578c-bc03-4b0d-b790-bcaee1a2c1f6  12.5 MB  2026-12-10  main  First Conversation
          f6865158-a9c9-4797-9b47-32cd0b22fa4e  10.0 MB  2026-12-10  main  Second Conversation
        Skipped 1 conversation(s) that became active before deletion.
        Deleted 1 conversation(s), reclaimed 12.5 MB.
        """

        let result = parseConversationActionResult(from: output)
        #expect(
            result == .deletedConversations(
                count: 1,
                reclaimedSizeText: "12.5 MB",
                singleTitle: nil,
                notes: ["Skipped 1 conversation(s) that became active before deletion."]
            )
        )
        let formatted = formatConversationActionResult(result)
        #expect(formatted.contains("12.5 MB"))
        #expect(formatted.contains("Skipped 1 conversation(s) that became active before deletion."))
    }

    @Test func parsesBackupDeleteCompactAndRestoreResults() {
        let deleteBackups = parseConversationActionResult(
            from: "Deleted 2 backup(s), freed 12.5 MB.\n"
        )
        #expect(
            deleteBackups == .deletedBackups(
                count: 2,
                freedSizeText: "12.5 MB",
                notes: []
            )
        )

        let compactDetailed = parseConversationActionResult(
            from: "Compacted 2 conversation(s): 22.5 MB -> 4.2 MB; the 22.5 MB of originals stay in backups.\n"
        )
        #expect(
            compactDetailed == .compactedConversations(
                count: 2,
                beforeSizeText: "22.5 MB",
                afterSizeText: "4.2 MB",
                notes: []
            )
        )

        let compactSimple = parseConversationActionResult(
            from: "Compacted 1 conversation(s).\n"
        )
        #expect(
            compactSimple == .compactedConversations(
                count: 1,
                beforeSizeText: nil,
                afterSizeText: nil,
                notes: []
            )
        )

        let restored = parseConversationActionResult(
            from: "Restored 1 conversation(s).\n"
        )
        #expect(restored == .restoredConversations(count: 1, notes: []))

        let unknown = parseConversationActionResult(from: "Unexpected output line\n")
        #expect(unknown == .raw("Unexpected output line"))
        #expect(formatConversationActionResult(unknown) == "Unexpected output line")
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
}
