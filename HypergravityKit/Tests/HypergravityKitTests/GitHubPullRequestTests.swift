import Foundation
import Testing
@testable import HypergravityKit

struct GitHubPullRequestTests {
    @Test func parseRemoteURLs() {
        #expect(
            parseGitHubRepositoryRef(fromRemoteURL: "https://github.com/noughts/hypergravity.git")
                == GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "hypergravity")
        )
        #expect(
            parseGitHubRepositoryRef(fromRemoteURL: "https://github.com/noughts/hypergravity")
                == GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "hypergravity")
        )
        #expect(
            parseGitHubRepositoryRef(fromRemoteURL: "git@github.com:noughts/hypergravity.git")
                == GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "hypergravity")
        )
        #expect(
            parseGitHubRepositoryRef(fromRemoteURL: "ssh://git@github.example.com/org/repo.git")
                == GitHubRepositoryRef(host: "github.example.com", owner: "org", name: "repo")
        )
        #expect(
            parseGitHubRepositoryRef(fromRemoteURL: "git@github.example.com:org/repo")
                == GitHubRepositoryRef(host: "github.example.com", owner: "org", name: "repo")
        )
        #expect(parseGitHubRepositoryRef(fromRemoteURL: "") == nil)
        #expect(parseGitHubRepositoryRef(fromRemoteURL: "/local/path/repo") == nil)
    }

    @Test func resolveStatuses() {
        #expect(
            resolvePullRequestStatus(state: "OPEN", isDraft: true, hasMergeQueueEntry: false, mergeQueuePosition: nil)
                == .draft
        )
        #expect(
            resolvePullRequestStatus(state: "OPEN", isDraft: false, hasMergeQueueEntry: false, mergeQueuePosition: nil)
                == .open
        )
        #expect(
            resolvePullRequestStatus(state: "OPEN", isDraft: false, hasMergeQueueEntry: true, mergeQueuePosition: 2)
                == .inMergeQueue(position: 2)
        )
        #expect(
            resolvePullRequestStatus(state: "OPEN", isDraft: false, hasMergeQueueEntry: true, mergeQueuePosition: nil)
                == .inMergeQueue(position: nil)
        )
        #expect(
            resolvePullRequestStatus(state: "MERGED", isDraft: false, hasMergeQueueEntry: false, mergeQueuePosition: nil)
                == .merged
        )
        #expect(
            resolvePullRequestStatus(state: "CLOSED", isDraft: false, hasMergeQueueEntry: false, mergeQueuePosition: nil)
                == .closed
        )
    }

    @Test func resolveMergeableState() {
        #expect(resolvePullRequestMergeableState(status: .open, mergeable: "CONFLICTING") == .conflicting)
        #expect(resolvePullRequestMergeableState(status: .draft, mergeable: "CONFLICTING") == .conflicting)
        #expect(resolvePullRequestMergeableState(status: .inMergeQueue(position: 1), mergeable: "conflicting") == .conflicting)
        #expect(resolvePullRequestMergeableState(status: .open, mergeable: "MERGEABLE") == .mergeable)
        #expect(resolvePullRequestMergeableState(status: .open, mergeable: "mergeable") == .mergeable)
        #expect(resolvePullRequestMergeableState(status: .open, mergeable: "UNKNOWN") == .unknown)
        #expect(resolvePullRequestMergeableState(status: .open, mergeable: nil) == .unknown)
        #expect(resolvePullRequestMergeableState(status: .merged, mergeable: "CONFLICTING") == .unknown)
        #expect(resolvePullRequestMergeableState(status: .closed, mergeable: "CONFLICTING") == .unknown)
        #expect(resolvePullRequestMergeableState(status: .merged, mergeable: "MERGEABLE") == .unknown)
    }

    @Test func parseGraphQLResponseParsesMergeConflict() throws {
        let json = """
        {
          "data": {
            "repository": {
              "pullRequests": {
                "nodes": [
                  {
                    "number": 6282,
                    "title": "feat(territory): paint current hex automatically",
                    "url": "https://github.com/smartnews/wanderland/pull/6282",
                    "state": "OPEN",
                    "isDraft": false,
                    "mergeable": "CONFLICTING",
                    "headRefName": "hypergravity/clear-summit-42c2",
                    "mergeQueueEntry": null
                  }
                ]
              }
            }
          }
        }
        """

        let pr = try #require(parsePullRequestGraphQLResponse(Data(json.utf8)).pullRequest)
        #expect(pr.number == 6282)
        #expect(pr.status == .open)
        #expect(pr.hasMergeConflict)
    }

    @Test func parseGraphQLResponsePrioritizesOpenOverMergedAndClosed() throws {
        let json = """
        {
          "data": {
            "repository": {
              "pullRequests": {
                "nodes": [
                  {
                    "number": 50,
                    "title": "Old closed attempt",
                    "url": "https://github.com/noughts/hypergravity/pull/50",
                    "state": "CLOSED",
                    "isDraft": false,
                    "headRefName": "hypergravity/feature",
                    "mergeQueueEntry": null
                  },
                  {
                    "number": 51,
                    "title": "Queued PR",
                    "url": "https://github.com/noughts/hypergravity/pull/51",
                    "state": "OPEN",
                    "isDraft": false,
                    "headRefName": "hypergravity/feature",
                    "mergeQueueEntry": {
                      "state": "QUEUED",
                      "position": 1
                    }
                  }
                ]
              }
            }
          }
        }
        """

        let pr = try #require(parsePullRequestGraphQLResponse(Data(json.utf8)).pullRequest)
        #expect(pr.number == 51)
        #expect(pr.title == "Queued PR")
        #expect(pr.url.absoluteString == "https://github.com/noughts/hypergravity/pull/51")
        #expect(pr.status == .inMergeQueue(position: 1))
    }

    @Test func parseGraphQLResponsePrefersMergedOverClosed() throws {
        let json = """
        {
          "data": {
            "repository": {
              "pullRequests": {
                "nodes": [
                  {
                    "number": 58,
                    "title": "Closed follow-up",
                    "url": "https://github.com/noughts/hypergravity/pull/58",
                    "state": "CLOSED",
                    "isDraft": false,
                    "headRefName": "hypergravity/feature",
                    "mergeQueueEntry": null
                  },
                  {
                    "number": 57,
                    "title": "Merged PR",
                    "url": "https://github.com/noughts/hypergravity/pull/57",
                    "state": "MERGED",
                    "isDraft": false,
                    "headRefName": "hypergravity/feature",
                    "mergeQueueEntry": null
                  }
                ]
              }
            }
          }
        }
        """

        let pr = try #require(parsePullRequestGraphQLResponse(Data(json.utf8)).pullRequest)
        #expect(pr.number == 57)
        #expect(pr.status == .merged)
    }

    @Test func parseGraphQLResponseDistinguishesEmptyAndInvalid() {
        let empty = """
        {"data":{"repository":{"pullRequests":{"nodes":[]}}}}
        """
        let rateLimited = """
        {"errors":[{"type":"RATE_LIMIT","code":"graphql_rate_limit","message":"API rate limit already exceeded"}]}
        """
        let nullRepo = """
        {"data":{"repository":null}}
        """
        #expect(parsePullRequestGraphQLResponse(Data(empty.utf8)) == .notFound)
        #expect(parsePullRequestGraphQLResponse(Data(rateLimited.utf8)) == .failed)
        #expect(parsePullRequestGraphQLResponse(Data(nullRepo.utf8)) == .failed)
        #expect(parsePullRequestGraphQLResponse(Data("not json".utf8)) == .failed)
    }

    @Test func findGitHubCLIPathSearchesEnvThenFallbacks() {
        let fromEnv = findGitHubCLIPath(
            pathEnvironment: "/custom/bin:/usr/bin",
            isExecutable: { $0 == "/custom/bin/gh" }
        )
        #expect(fromEnv == "/custom/bin/gh")

        let fromFallback = findGitHubCLIPath(
            pathEnvironment: "/usr/bin:/bin",
            isExecutable: { $0 == "/opt/local/bin/gh" }
        )
        #expect(fromFallback == "/opt/local/bin/gh")

        let missing = findGitHubCLIPath(
            pathEnvironment: "/usr/bin:/bin",
            isExecutable: { _ in false }
        )
        #expect(missing == nil)
    }

    @Test func buildBatchGraphQLQueryDeduplicatesAndSkipsEmptyBranches() throws {
        #expect(buildBatchPullRequestGraphQLQuery(branches: []) == nil)
        #expect(buildBatchPullRequestGraphQLQuery(branches: ["", ""]) == nil)

        let batch = try #require(
            buildBatchPullRequestGraphQLQuery(branches: ["feat/a", "", "feat/b", "feat/a"])
        )
        #expect(batch.variables.map(\.name) == ["b0", "b1"])
        #expect(batch.variables.map(\.value) == ["feat/a", "feat/b"])
        #expect(batch.branchByAlias == ["b0": "feat/a", "b1": "feat/b"])
        #expect(batch.query.contains("$b0: String!"))
        #expect(batch.query.contains("$b1: String!"))
        #expect(batch.query.contains("b0: pullRequests(headRefName: $b0"))
        #expect(batch.query.contains("b1: pullRequests(headRefName: $b1"))
        #expect(batch.query.contains("mergeable"))
        #expect(batch.query.contains("checkRunCountsByState"))
        #expect(batch.query.contains("statusContextCountsByState"))
    }

    @Test func parseGraphQLResponseParsesChecksSummary() throws {
        let json = """
        {
          "data": {
            "repository": {
              "pullRequests": {
                "nodes": [
                  {
                    "number": 6201,
                    "title": "Refactor My Page",
                    "url": "https://github.com/smartnews/wanderland/pull/6201",
                    "state": "OPEN",
                    "isDraft": false,
                    "headRefName": "refactor/ios-remove-mypage-following-updates",
                    "mergeQueueEntry": null,
                    "commits": {
                      "nodes": [
                        {
                          "commit": {
                            "statusCheckRollup": {
                              "contexts": {
                                "checkRunCountsByState": [
                                  { "state": "SUCCESS", "count": 34 },
                                  { "state": "FAILURE", "count": 1 },
                                  { "state": "TIMED_OUT", "count": 1 },
                                  { "state": "IN_PROGRESS", "count": 2 },
                                  { "state": "QUEUED", "count": 1 },
                                  { "state": "SKIPPED", "count": 1 },
                                  { "state": "NEUTRAL", "count": 0 }
                                ],
                                "statusContextCountsByState": [
                                  { "state": "SUCCESS", "count": 1 },
                                  { "state": "PENDING", "count": 1 },
                                  { "state": "ERROR", "count": 1 }
                                ]
                              }
                            }
                          }
                        }
                      ]
                    }
                  }
                ]
              }
            }
          }
        }
        """

        let pr = try #require(parsePullRequestGraphQLResponse(Data(json.utf8)).pullRequest)
        let checks = try #require(pr.checks)
        #expect(checks == PullRequestChecksSummary(passed: 35, failed: 3, pending: 4, skipped: 1))
        #expect(checks.total == 43)
        #expect(checks.completed == 39)
        #expect(checks.isPending)
    }

    @Test func parseGraphQLResponseOmitsChecksWhenEmptyOrNull() throws {
        let json = """
        {
          "data": {
            "repository": {
              "pullRequests": {
                "nodes": [
                  {
                    "number": 62,
                    "title": "No checks yet",
                    "url": "https://github.com/noughts/hypergravity/pull/62",
                    "state": "OPEN",
                    "isDraft": false,
                    "headRefName": "feat/no-checks",
                    "mergeQueueEntry": null,
                    "commits": {
                      "nodes": [
                        {
                          "commit": {
                            "statusCheckRollup": {
                              "contexts": {
                                "checkRunCountsByState": [
                                  { "state": "SUCCESS", "count": 0 }
                                ],
                                "statusContextCountsByState": []
                              }
                            }
                          }
                        }
                      ]
                    }
                  }
                ]
              }
            }
          }
        }
        """

        let pr = try #require(parsePullRequestGraphQLResponse(Data(json.utf8)).pullRequest)
        #expect(pr.checks == nil)
    }

    @Test func pollIntervalSpeedsUpOnlyWhenOpenPRHasPendingChecks() {
        let url = URL(string: "https://github.com/noughts/hypergravity/pull/1")!

        #expect(pullRequestPollIntervalSeconds(for: [:]) == 15)

        let completedOpen = GitHubPullRequest(
            number: 1,
            title: "Done",
            url: url,
            status: .open,
            headRefName: "feat/done",
            checks: PullRequestChecksSummary(passed: 10, failed: 0, pending: 0, skipped: 1)
        )
        #expect(pullRequestPollIntervalSeconds(for: ["/a": completedOpen]) == 15)

        let pendingMerged = GitHubPullRequest(
            number: 2,
            title: "Merged",
            url: url,
            status: .merged,
            headRefName: "feat/merged",
            checks: PullRequestChecksSummary(passed: 9, failed: 0, pending: 1, skipped: 0)
        )
        #expect(pullRequestPollIntervalSeconds(for: ["/a": pendingMerged]) == 15)

        let pendingOpen = GitHubPullRequest(
            number: 3,
            title: "Running",
            url: url,
            status: .open,
            headRefName: "feat/running",
            checks: PullRequestChecksSummary(passed: 9, failed: 0, pending: 1, skipped: 0)
        )
        #expect(pullRequestPollIntervalSeconds(for: ["/a": completedOpen, "/b": pendingOpen]) == 5)
    }

    @Test func parseBatchGraphQLResponseResolvesEachBranchWithPriority() throws {
        let json = """
        {
          "data": {
            "repository": {
              "b0": {
                "nodes": [
                  {
                    "number": 50,
                    "title": "Old closed",
                    "url": "https://github.com/noughts/hypergravity/pull/50",
                    "state": "CLOSED",
                    "isDraft": false,
                    "headRefName": "feat/a",
                    "mergeQueueEntry": null
                  },
                  {
                    "number": 51,
                    "title": "Active PR",
                    "url": "https://github.com/noughts/hypergravity/pull/51",
                    "state": "OPEN",
                    "isDraft": false,
                    "headRefName": "feat/a",
                    "mergeQueueEntry": {
                      "state": "QUEUED",
                      "position": 3
                    }
                  }
                ]
              },
              "b1": {
                "nodes": [
                  {
                    "number": 48,
                    "title": "Merged PR",
                    "url": "https://github.com/noughts/hypergravity/pull/48",
                    "state": "MERGED",
                    "isDraft": false,
                    "headRefName": "feat/b",
                    "mergeQueueEntry": null
                  }
                ]
              },
              "b2": {
                "nodes": []
              }
            }
          }
        }
        """

        let branchByAlias = ["b0": "feat/a", "b1": "feat/b", "b2": "feat/c"]
        let results = try #require(
            parseBatchPullRequestGraphQLResponse(Data(json.utf8), branchByAlias: branchByAlias)
        )
        #expect(results.count == 3)
        #expect(results["feat/a"]?.pullRequest?.number == 51)
        #expect(results["feat/a"]?.pullRequest?.status == .inMergeQueue(position: 3))
        #expect(results["feat/b"]?.pullRequest?.number == 48)
        #expect(results["feat/b"]?.pullRequest?.status == .merged)
        #expect(results["feat/c"] == .notFound)
        #expect(parseBatchPullRequestGraphQLResponse(Data("invalid".utf8), branchByAlias: branchByAlias) == nil)
    }

    @MainActor
    @Test func storeLooksUpPullRequestUsingNormalizedCwd() {
        let defaults = UserDefaults(suiteName: "GitHubPullRequestTests.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        let pr = GitHubPullRequest(
            number: 61,
            title: "Show PR status in sidebar",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/61")!,
            status: .open,
            headRefName: "hypergravity/swift-falcon-517e"
        )
        store.pullRequestsByCwd["/tmp/workspace/repo"] = pr

        #expect(store.pullRequest(forCwd: "/tmp/workspace/repo") == pr)
        #expect(store.pullRequest(forCwd: "/tmp/workspace/repo/") == pr)
        #expect(store.pullRequest(forCwd: "") == nil)
        #expect(store.pullRequest(forCwd: "/tmp/workspace/other") == nil)
    }

    @Test func prunedPullRequestsByCwdKeepsListedAndActiveAndDropsStale() {
        let prA = GitHubPullRequest(
            number: 71,
            title: "PR A",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/71")!,
            status: .merged,
            headRefName: "feat/a"
        )
        let prB = GitHubPullRequest(
            number: 72,
            title: "PR B",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/72")!,
            status: .open,
            headRefName: "feat/b"
        )
        let prStale = GitHubPullRequest(
            number: 73,
            title: "PR Stale",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/73")!,
            status: .closed,
            headRefName: "feat/stale"
        )

        let existing: [String: GitHubPullRequest] = [
            "/tmp/workspace/a": prA,
            "/tmp/workspace/b": prB,
            "/tmp/workspace/stale": prStale
        ]
        let sessions = [
            ACPSessionSummary(sessionId: "s-a", cwd: "/tmp/workspace/a/", title: "A", updatedAt: nil)
        ]

        let prunedWithActive = prunedPullRequestsByCwd(
            existing,
            validSessions: sessions,
            activeSessionCwd: "/tmp/workspace/b"
        )
        #expect(prunedWithActive == [
            "/tmp/workspace/a": prA,
            "/tmp/workspace/b": prB
        ])

        let prunedWithoutActive = prunedPullRequestsByCwd(
            existing,
            validSessions: sessions,
            activeSessionCwd: nil
        )
        #expect(prunedWithoutActive == [
            "/tmp/workspace/a": prA
        ])
    }

    @MainActor
    @Test(.enabled(if: liveAgyTestsEnabled))
    func refreshSessionsPreservesPullRequestsForListedSessions() async {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        let defaults = UserDefaults(suiteName: "GitHubPullRequestTests.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        defer { store.disconnect() }

        await store.connect()
        guard case .ready = store.connectionState,
              let listedSession = store.sessions.first(where: { !normalizeWorkspacePath($0.cwd).isEmpty }) else {
            return
        }

        let listedCwd = normalizeWorkspacePath(listedSession.cwd)
        let pr = GitHubPullRequest(
            number: 999,
            title: "Preserve PR status across refreshSessions",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/999")!,
            status: .open,
            headRefName: "feat/preserve"
        )
        let stalePr = GitHubPullRequest(
            number: 998,
            title: "Stale PR",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/998")!,
            status: .closed,
            headRefName: "feat/stale"
        )
        store.pullRequestsByCwd = [
            listedCwd: pr,
            "/tmp/hypergravity-nonexistent-\(UUID().uuidString)": stalePr
        ]

        store.startNewSessionDraft()
        await store.refreshSessions()

        #expect(store.pullRequest(forCwd: listedSession.cwd) == pr)
        #expect(store.pullRequestsByCwd.count == 1)
    }

    @Test func parseGraphQLResponseExtractsHeadOidAndUnaddressedComments() throws {
        let json = """
        {
          "data": {
            "viewer": {
              "login": "Noughts"
            },
            "repository": {
              "pullRequests": {
                "nodes": [
                  {
                    "number": 6201,
                    "title": "refactor(ios): remove following updates",
                    "url": "https://github.com/smartnews/wanderland/pull/6201",
                    "state": "OPEN",
                    "isDraft": true,
                    "headRefName": "refactor/ios-remove",
                    "headRefOid": "ca76ef84dfd2a59955a9a18c015a6f2409be79fc",
                    "mergeQueueEntry": null,
                    "reviewThreads": {
                      "nodes": [
                        {
                          "isResolved": false,
                          "comments": {
                            "nodes": [
                              {
                                "id": "PRRC_copilot_1",
                                "author": { "login": "copilot-pull-request-reviewer" }
                              }
                            ]
                          }
                        },
                        {
                          "isResolved": false,
                          "comments": {
                            "nodes": [
                              {
                                "id": "PRRC_self_reply",
                                "author": { "login": "noughts" }
                              }
                            ]
                          }
                        },
                        {
                          "isResolved": true,
                          "comments": {
                            "nodes": [
                              {
                                "id": "PRRC_resolved",
                                "author": { "login": "reviewer" }
                              }
                            ]
                          }
                        }
                      ]
                    },
                    "comments": {
                      "nodes": [
                        {
                          "id": "IC_old_other",
                          "author": { "login": "reviewer" }
                        },
                        {
                          "id": "IC_self_reply",
                          "author": { "login": "noughts" }
                        },
                        {
                          "id": "IC_new_other_1",
                          "author": { "login": "teammate" }
                        },
                        {
                          "id": "IC_new_other_2",
                          "author": null
                        }
                      ]
                    }
                  }
                ]
              }
            }
          }
        }
        """

        let pr = try #require(parsePullRequestGraphQLResponse(Data(json.utf8)).pullRequest)
        #expect(pr.headRefOid == "ca76ef84dfd2a59955a9a18c015a6f2409be79fc")
        #expect(pr.unresolvedReviewCommentIds == ["PRRC_copilot_1"])
        #expect(pr.unaddressedIssueCommentIds == ["IC_new_other_1", "IC_new_other_2"])
    }

    @Test func parseGraphQLResponseIgnoresCommentsWhenViewerIsMissing() throws {
        let json = """
        {
          "data": {
            "repository": {
              "pullRequests": {
                "nodes": [
                  {
                    "number": 6201,
                    "title": "No viewer",
                    "url": "https://github.com/smartnews/wanderland/pull/6201",
                    "state": "OPEN",
                    "isDraft": false,
                    "headRefName": "feat/no-viewer",
                    "headRefOid": "abc123",
                    "mergeQueueEntry": null,
                    "reviewThreads": {
                      "nodes": [
                        {
                          "isResolved": false,
                          "comments": {
                            "nodes": [
                              { "id": "PRRC_1", "author": { "login": "someone" } }
                            ]
                          }
                        }
                      ]
                    },
                    "comments": {
                      "nodes": [
                        { "id": "IC_1", "author": { "login": "someone" } }
                      ]
                    }
                  }
                ]
              }
            }
          }
        }
        """

        let pr = try #require(parsePullRequestGraphQLResponse(Data(json.utf8)).pullRequest)
        #expect(pr.unresolvedReviewCommentIds.isEmpty)
        #expect(pr.unaddressedIssueCommentIds.isEmpty)
    }

    @Test func batchGraphQLQueryIncludesAutoFixFieldsAndParsesViewer() throws {
        let batch = try #require(buildBatchPullRequestGraphQLQuery(branches: ["feat/a"]))
        #expect(batch.query.contains("viewer {"))
        #expect(batch.query.contains("headRefOid"))
        #expect(batch.query.contains("reviews(last: 20)"))
        #expect(batch.query.contains("reviewThreads(first: 20)"))
        #expect(batch.query.contains("comments(last: 10)"))

        let json = """
        {
          "data": {
            "viewer": { "login": "noughts" },
            "repository": {
              "b0": {
                "nodes": [
                  {
                    "number": 10,
                    "title": "Batch PR",
                    "url": "https://github.com/noughts/hypergravity/pull/10",
                    "state": "OPEN",
                    "isDraft": false,
                    "headRefName": "feat/a",
                    "headRefOid": "deadbeef",
                    "mergeQueueEntry": null,
                    "reviewThreads": {
                      "nodes": [
                        {
                          "isResolved": false,
                          "comments": {
                            "nodes": [
                              { "id": "PRRC_1", "author": { "login": "copilot-pull-request-reviewer" } }
                            ]
                          }
                        }
                      ]
                    },
                    "comments": {
                      "nodes": [
                        { "id": "IC_1", "author": { "login": "noughts" } }
                      ]
                    }
                  }
                ]
              }
            }
          }
        }
        """

        let parsed = try #require(
            parseBatchPullRequestGraphQLResponse(Data(json.utf8), branchByAlias: batch.branchByAlias)
        )
        let pr = try #require(parsed["feat/a"]?.pullRequest)
        #expect(pr.headRefOid == "deadbeef")
        #expect(pr.unresolvedReviewCommentIds == ["PRRC_1"])
        #expect(pr.unaddressedIssueCommentIds.isEmpty)
    }

    @Test func parseBatchPullRequestGraphQLResponseDistinguishesEmptyFromFailureAndPartialNull() throws {
        let branchByAlias = ["b0": "feat/a", "b1": "feat/b", "b2": "feat/c"]

        let rateLimited = """
        {"errors":[{"type":"RATE_LIMIT","code":"graphql_rate_limit","message":"API rate limit already exceeded"}]}
        """
        #expect(parseBatchPullRequestGraphQLResponse(Data(rateLimited.utf8), branchByAlias: branchByAlias) == nil)
        #expect(parseBatchPullRequestGraphQLResponse(Data("invalid".utf8), branchByAlias: branchByAlias) == nil)

        let partial = """
        {
          "data": {
            "repository": {
              "b0": {
                "nodes": [
                  {
                    "number": 110,
                    "title": "Add duration",
                    "url": "https://github.com/noughts/hypergravity/pull/110",
                    "state": "MERGED",
                    "isDraft": false,
                    "headRefName": "feat/a",
                    "mergeQueueEntry": null
                  }
                ]
              },
              "b1": { "nodes": [] },
              "b2": null
            }
          }
        }
        """

        let result = try #require(
            parseBatchPullRequestGraphQLResponse(Data(partial.utf8), branchByAlias: branchByAlias)
        )
        #expect(result["feat/a"]?.pullRequest?.number == 110)
        #expect(result["feat/a"]?.pullRequest?.status == .merged)
        #expect(result["feat/b"] == .notFound)
        #expect(!result.keys.contains("feat/c"))
    }

    @Test func mergePullRequestsByCwdPreservesExistingOnFailureAndClearsConfirmedNotFound() {
        let prMerged = GitHubPullRequest(
            number: 110,
            title: "Merged PR",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/110")!,
            status: .merged,
            headRefName: "feat/a"
        )
        let prOpen = GitHubPullRequest(
            number: 111,
            title: "Open PR",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/111")!,
            status: .open,
            headRefName: "feat/b"
        )
        let prUpdated = GitHubPullRequest(
            number: 112,
            title: "Now Merged",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/112")!,
            status: .merged,
            headRefName: "feat/c"
        )
        let prStale = GitHubPullRequest(
            number: 113,
            title: "Stale PR",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/113")!,
            status: .merged,
            headRefName: "feat/stale"
        )

        let existing: [String: GitHubPullRequest] = [
            "/tmp/a": prMerged,
            "/tmp/b": prOpen,
            "/tmp/c": prOpen,
            "/tmp/stale": prStale
        ]
        // /tmp/a は API 失敗により未確定（キーなし）、/tmp/b は PR なし確定（.notFound）、/tmp/c は更新確定
        let fetched: [String: PullRequestFetchResult] = [
            "/tmp/b": .notFound,
            "/tmp/c": .found(prUpdated)
        ]
        let validSessions = [
            ACPSessionSummary(sessionId: "s-a", cwd: "/tmp/a", title: "A", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-b", cwd: "/tmp/b", title: "B", updatedAt: nil)
        ]

        let merged = mergePullRequestsByCwd(
            existing: existing,
            fetchedByCwd: fetched,
            validSessions: validSessions,
            activeSessionCwd: "/tmp/c"
        )

        #expect(merged == [
            "/tmp/a": prMerged,
            "/tmp/c": prUpdated
        ])
    }

    @MainActor
    @Test func storeExcludesArchivedSessionsFromPullRequestQueryTargets() {
        let defaults = UserDefaults(suiteName: "GitHubPullRequestTests.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        store.sessions = [
            ACPSessionSummary(sessionId: "s-active", cwd: "/tmp/active", title: "Active", updatedAt: nil),
            ACPSessionSummary(sessionId: "s-archived", cwd: "/tmp/archived", title: "Archived", updatedAt: nil)
        ]
        store.archivedSessionIds = ["s-archived"]
        store.loadedSessions["s-archived"] = SessionState(sessionId: "s-archived", cwd: "/tmp/archived")
        store.activeSessionId = "s-archived"

        #expect(store.unarchivedActiveSession == nil)
        #expect(store.pullRequestQueryTargets.map(\.cwd) == ["/tmp/active"])
    }

    @Test func parseGraphQLResponseExtractsReviewsExcludingViewerAndPending() throws {
        let json = """
        {
          "data": {
            "viewer": { "login": "Noughts" },
            "repository": {
              "pullRequests": {
                "nodes": [
                  {
                    "number": 6239,
                    "title": "Refactor area",
                    "url": "https://github.com/smartnews/wanderland/pull/6239",
                    "state": "OPEN",
                    "isDraft": true,
                    "headRefName": "feat/area",
                    "headRefOid": "sha-1",
                    "mergeQueueEntry": null,
                    "reviews": {
                      "nodes": [
                        {
                          "id": "PRR_copilot",
                          "state": "COMMENTED",
                          "author": { "login": "copilot-pull-request-reviewer" }
                        },
                        {
                          "id": "PRR_self",
                          "state": "COMMENTED",
                          "author": { "login": "noughts" }
                        },
                        {
                          "id": "PRR_pending",
                          "state": "PENDING",
                          "author": { "login": "alice" }
                        },
                        {
                          "id": "PRR_approved",
                          "state": "APPROVED",
                          "author": { "login": "alice" }
                        },
                        {
                          "id": "PRR_dismissed",
                          "state": "DISMISSED",
                          "author": { "login": "bob" }
                        }
                      ]
                    }
                  }
                ]
              }
            }
          }
        }
        """

        let pr = try #require(parsePullRequestGraphQLResponse(Data(json.utf8)).pullRequest)
        #expect(pr.reviews == [
            PullRequestReviewSummary(id: "PRR_copilot", state: .commented, authorLogin: "copilot-pull-request-reviewer"),
            PullRequestReviewSummary(id: "PRR_approved", state: .approved, authorLogin: "alice"),
            PullRequestReviewSummary(id: "PRR_dismissed", state: .dismissed, authorLogin: "bob")
        ])
    }

    private func makeTestPullRequest(
        status: PullRequestStatus,
        checks: PullRequestChecksSummary?
    ) -> GitHubPullRequest {
        GitHubPullRequest(
            number: 100,
            title: "Test PR",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/100")!,
            status: status,
            headRefName: "feat/test",
            checks: checks
        )
    }

    @Test func pullRequestHasPendingChecksOnlyWhenOpenAndPending() {
        let pendingChecks = PullRequestChecksSummary(passed: 3, failed: 0, pending: 1, skipped: 0)
        let passedChecks = PullRequestChecksSummary(passed: 4, failed: 0, pending: 0, skipped: 0)

        #expect(makeTestPullRequest(status: .open, checks: pendingChecks).hasPendingChecks)
        #expect(makeTestPullRequest(status: .draft, checks: pendingChecks).hasPendingChecks)
        #expect(makeTestPullRequest(status: .inMergeQueue(position: 1), checks: pendingChecks).hasPendingChecks)
        #expect(!makeTestPullRequest(status: .open, checks: passedChecks).hasPendingChecks)
        #expect(!makeTestPullRequest(status: .open, checks: nil).hasPendingChecks)
        #expect(!makeTestPullRequest(status: .merged, checks: pendingChecks).hasPendingChecks)
        #expect(!makeTestPullRequest(status: .closed, checks: pendingChecks).hasPendingChecks)
    }

    @Test func sidebarSessionIndicatorReflectsPullRequestChecksAndPriority() {
        let pendingChecks = PullRequestChecksSummary(passed: 34, failed: 0, pending: 2, skipped: 0)
        let passedChecks = PullRequestChecksSummary(passed: 36, failed: 0, pending: 0, skipped: 0)
        let pendingPR = makeTestPullRequest(status: .open, checks: pendingChecks)
        let passedPR = makeTestPullRequest(status: .open, checks: passedChecks)
        let mergedWithPendingPR = makeTestPullRequest(status: .merged, checks: pendingChecks)

        #expect(sidebarSessionIndicator(loadedState: nil, pullRequest: pendingPR) == .checksInProgress)
        #expect(sidebarSessionIndicator(loadedState: nil, pullRequest: passedPR) == nil)
        #expect(sidebarSessionIndicator(loadedState: nil, pullRequest: mergedWithPendingPR) == nil)
        #expect(sidebarSessionIndicator(loadedState: nil, pullRequest: pendingPR, isUnread: true) == .unread)
        #expect(sidebarSessionIndicator(loadedState: nil, pullRequest: nil, isUnread: true) == .unread)

        let idleSession = SessionState(sessionId: "s-1", cwd: "/tmp/repo")
        #expect(sidebarSessionIndicator(loadedState: idleSession, pullRequest: pendingPR) == .checksInProgress)
        #expect(sidebarSessionIndicator(loadedState: idleSession, pullRequest: pendingPR, isUnread: true) == .unread)

        let waitingSession = SessionState(
            sessionId: "s-1",
            cwd: "/tmp/repo",
            isRunning: true,
            isWaitingForBackgroundTasks: true
        )
        #expect(sidebarSessionIndicator(loadedState: waitingSession, pullRequest: pendingPR) == .checksInProgress)
        #expect(sidebarSessionIndicator(loadedState: waitingSession, pullRequest: passedPR) == .waitingForBackgroundTasks)
        #expect(sidebarSessionIndicator(loadedState: waitingSession, pullRequest: pendingPR, isUnread: true) == .unread)

        let runningSession = SessionState(sessionId: "s-1", cwd: "/tmp/repo", isRunning: true)
        #expect(sidebarSessionIndicator(loadedState: runningSession, pullRequest: pendingPR) == .running)
        #expect(sidebarSessionIndicator(loadedState: runningSession, pullRequest: pendingPR, isUnread: true) == .running)

        let permission = ACPPermissionRequest(
            requestID: .int(1),
            sessionId: "s-1",
            toolCallId: "t-1",
            toolName: "run_command",
            title: "ls",
            argsText: "ls",
            options: []
        )
        let permissionSession = appendPermissionRequest(permission, to: runningSession)
        #expect(sidebarSessionIndicator(loadedState: permissionSession, pullRequest: pendingPR, isUnread: true) == .permissionRequired)

        let elicitation = ACPElicitationRequest(
            requestID: .int(2),
            sessionId: "s-1",
            message: "Proceed?",
            fields: []
        )
        let elicitationSession = appendElicitationRequest(elicitation, to: runningSession)
        #expect(sidebarSessionIndicator(loadedState: elicitationSession, pullRequest: pendingPR, isUnread: true) == .inputRequired)
    }

    @Test func extractGitHubPullRequestRefsFromText() {
        let text = """
        Check [PR #101](https://github.com/Noughts/Hypergravity/pull/101/files#diff-1),
        duplicate https://github.com/noughts/hypergravity/pull/101?w=1,
        enterprise https://github.example.com/org/service/pull/42/checks.
        Ignore issues https://github.com/noughts/hypergravity/issues/10 and invalid https://github.com/noughts/hypergravity/pull/0.
        """
        let refs = extractGitHubPullRequestRefs(from: text)
        #expect(refs == [
            GitHubPullRequestRef(
                repository: GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "hypergravity"),
                number: 101
            ),
            GitHubPullRequestRef(
                repository: GitHubRepositoryRef(host: "github.example.com", owner: "org", name: "service"),
                number: 42
            )
        ])
    }

    @Test func extractGitHubPullRequestRefsFromTimelineOnlyExtractsCreatedPullRequests() {
        let timeline: [TimelineItem] = [
            // ユーザー発話・エージェント思考・応答に貼られただけの古い PR URL は無視する
            .userMessage(id: "u1", text: "Please review https://github.com/noughts/hypergravity/pull/10"),
            .agentThought(id: "th1", text: "Maybe look at https://github.com/noughts/hypergravity/pull/999"),
            .agentMessage(id: "a0", text: "Referenced https://github.com/noughts/hypergravity/pull/42"),
            // read_file / grep_search などの非実行系ツールは無視する
            .toolCall(
                ToolCallState(
                    toolCallId: "t0",
                    name: "read_file",
                    title: "Read terminology.md",
                    kind: "read",
                    status: .completed,
                    outputText: "- 用語整合 PR 例: [wanderland#1390](https://github.com/smartnews/wanderland/pull/1390)\n"
                )
            ),
            .toolCall(
                ToolCallState(
                    toolCallId: "t0b",
                    name: "grep_search",
                    title: "Search docs",
                    kind: "search",
                    status: .completed,
                    outputText: "docs/guide.md:10: https://github.com/smartnews/wanderland/pull/1391\n"
                )
            ),
            // rg / git show / gh pr view など execute でも PR 作成ではないコマンドは無視する（実際の再現ケース）
            makeExecuteToolCall(
                id: "t-rg",
                title: "Search PR refs",
                commandLine: "rg -n \"gh pr create\" HypergravityKit/",
                outputText: "GitHubPullRequestTests.swift:1: https://github.com/noughts/hypergravity/pull/42\n"
            ),
            makeExecuteToolCall(
                id: "t-git-show",
                title: "git show",
                commandLine: "git show 76524f2",
                outputText: "+ https://github.com/noughts/hypergravity/pull/10\n"
            ),
            makeExecuteToolCall(
                id: "t-view",
                title: "gh pr view",
                commandLine: "gh pr view https://github.com/noughts/hypergravity/pull/11",
                outputText: "https://github.com/noughts/hypergravity/pull/11\n"
            ),
            // 失敗した gh pr create や実行中の gh pr create は無視する
            makeExecuteToolCall(
                id: "t-failed",
                status: .failed,
                commandLine: "gh pr create --title \"dup\"",
                outputText: "a pull request for branch \"feat\" already exists:\nhttps://github.com/noughts/hypergravity/pull/88\n"
            ),
            makeExecuteToolCall(
                id: "t-pending",
                status: .inProgress,
                commandLine: "gh pr create --title \"wip\"",
                outputText: "https://github.com/noughts/hypergravity/pull/89\n"
            ),
            // 完了した gh pr create: --body 内の参考 PR URL は無視し、outputText に返された URL のみ抽出する
            makeExecuteToolCall(
                id: "t-create-1",
                title: "Create PR",
                commandLine: "gh pr create --title \"feat\" --body \"See https://github.com/noughts/hypergravity/pull/10\"",
                outputText: "Creating pull request for feat into main in noughts/hypergravity\n\r\r⣾\rhttps://github.com/noughts/hypergravity/pull/11\n"
            ),
            // 複合コマンド・環境変数・コマンド置換・絶対パス付きの gh pr create
            makeExecuteToolCall(
                id: "t-create-2",
                title: "Push and create companion PR",
                commandLine: "git push -u origin HEAD && PR_URL=\"$(GH_TOKEN=xxx /opt/homebrew/bin/gh pr create --title \"companion\")\"",
                outputText: "https://github.com/noughts/companion/pull/22\n"
            ),
            // 重複 URL と title フォールバック
            makeExecuteToolCall(
                id: "t-create-3",
                commandLine: "gh pr create --title \"dup\"",
                outputText: "https://github.com/noughts/hypergravity/pull/11\n"
            ),
            makeExecuteToolCall(
                id: "t-create-4",
                commandLine: nil,
                outputText: "https://github.com/noughts/companion/pull/23\n"
            ),
            .agentMessage(id: "a1", text: "Created https://github.com/noughts/companion/pull/24 (actually not from tool output).")
        ]

        let refs = extractGitHubPullRequestRefs(from: timeline)
        #expect(refs == [
            GitHubPullRequestRef(
                repository: GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "hypergravity"),
                number: 11
            ),
            GitHubPullRequestRef(
                repository: GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "companion"),
                number: 22
            ),
            GitHubPullRequestRef(
                repository: GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "companion"),
                number: 23
            )
        ])
    }

    @Test func extractGitHubPullRequestRefsIgnoresOldPRReferencesInShellOutputs() {
        let timeline: [TimelineItem] = [
            makeExecuteToolCall(
                id: "t1",
                title: "Search",
                commandLine: "echo \"gh pr create\" && cat README.md",
                outputText: "https://github.com/noughts/hypergravity/pull/10"
            ),
            makeExecuteToolCall(
                id: "t2",
                title: "Commit",
                commandLine: "git commit -m \"fix gh pr create parsing\"",
                outputText: "See https://github.com/noughts/hypergravity/pull/42"
            ),
            makeExecuteToolCall(
                id: "t3",
                commandLine: "gh api repos/noughts/hypergravity/pulls/11",
                outputText: "https://github.com/noughts/hypergravity/pull/11"
            )
        ]

        #expect(extractGitHubPullRequestRefs(from: timeline).isEmpty)
    }

    @Test func buildAndParseBatchPullRequestNumberGraphQL() throws {
        let batch = try #require(buildBatchPullRequestNumberGraphQLQuery(numbers: [101, 0, -1, 101, 202]))
        #expect(batch.variables.map(\.name) == ["p0", "p1"])
        #expect(batch.variables.map(\.value) == [101, 202])
        #expect(batch.numberByAlias == ["p0": 101, "p1": 202])
        #expect(batch.query.contains("$p0: Int!"))
        #expect(batch.query.contains("p0: pullRequest(number: $p0)"))

        let json = """
        {
          "data": {
            "viewer": { "login": "noughts" },
            "repository": {
              "p0": {
                "number": 101,
                "title": "First PR",
                "url": "https://github.com/noughts/hypergravity/pull/101",
                "state": "OPEN",
                "isDraft": false,
                "mergeable": "MERGEABLE",
                "headRefName": "feat/first",
                "mergeQueueEntry": null
              },
              "p1": null
            }
          },
          "errors": [
            { "type": "NOT_FOUND", "path": ["repository", "p1"], "message": "Could not resolve to a PullRequest with the number of 202." }
          ]
        }
        """
        let parsed = try #require(
            parseBatchPullRequestNumberGraphQLResponse(Data(json.utf8), numberByAlias: batch.numberByAlias)
        )
        #expect(parsed[101]?.pullRequest?.title == "First PR")
        #expect(parsed[202] == .notFound)
    }

    @Test func resolvedPullRequestsOrdersCurrentBranchFirstThenOpenThenClosed() {
        let cwdPR = GitHubPullRequest(
            number: 12,
            title: "Current branch PR",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/12")!,
            status: .open,
            headRefName: "feat/current"
        )
        let mergedPR = GitHubPullRequest(
            number: 10,
            title: "Earlier merged PR",
            url: URL(string: "https://github.com/noughts/hypergravity/pull/10")!,
            status: .merged,
            headRefName: "feat/earlier"
        )
        let otherOpenPR = GitHubPullRequest(
            number: 11,
            title: "Companion open PR",
            url: URL(string: "https://github.com/noughts/companion/pull/11")!,
            status: .draft,
            headRefName: "feat/companion"
        )
        let session = SessionState(
            sessionId: "s1",
            cwd: "/tmp/repo",
            timeline: [
                makeExecuteToolCall(id: "t1", outputText: "https://github.com/noughts/hypergravity/pull/10"),
                makeExecuteToolCall(id: "t2", outputText: "https://github.com/noughts/companion/pull/11"),
                makeExecuteToolCall(id: "t3", outputText: "https://github.com/noughts/hypergravity/pull/12")
            ]
        )

        let byRef: [GitHubPullRequestRef: GitHubPullRequest] = [
            mergedPR.ref!: mergedPR,
            otherOpenPR.ref!: otherOpenPR,
            cwdPR.ref!: cwdPR
        ]
        let resolved = resolvedPullRequests(
            for: session,
            pullRequestsByCwd: ["/tmp/repo": cwdPR],
            pullRequestsByRef: byRef
        )
        #expect(resolved.map(\.number) == [12, 11, 10])
    }

    @Test func pollIntervalUsesFiveSecondsWhenRefPullRequestHasPendingChecks() {
        let pendingPR = GitHubPullRequest(
            number: 11,
            title: "Companion PR",
            url: URL(string: "https://github.com/noughts/companion/pull/11")!,
            status: .open,
            headRefName: "feat/companion",
            checks: PullRequestChecksSummary(passed: 1, failed: 0, pending: 1, skipped: 0)
        )
        #expect(pullRequestPollIntervalSeconds(for: [:], pullRequestsByRef: [pendingPR.ref!: pendingPR]) == 5)
        #expect(pullRequestPollIntervalSeconds(for: [:], pullRequestsByRef: [:]) == 15)
    }

    @Test @MainActor func cachedPullRequestRefsInvalidatesWhenMiddleTimelineItemChanges() {
        let store = HypergravityStore()
        let initialSession = SessionState(
            sessionId: "s-cache",
            cwd: "/tmp/repo",
            timeline: [
                .toolCall(ToolCallState(toolCallId: "t1", name: "run_command", title: "gh pr create", kind: "execute", status: .inProgress, outputText: nil)),
                .agentMessage(id: "a1", text: "完了待ちです。")
            ]
        )

        #expect(store.cachedPullRequestRefs(for: initialSession).isEmpty)

        let updatedSession = SessionState(
            sessionId: "s-cache",
            cwd: "/tmp/repo",
            timeline: [
                .toolCall(
                    ToolCallState(
                        toolCallId: "t1",
                        name: "run_command",
                        title: "gh pr create",
                        kind: "execute",
                        status: .completed,
                        outputText: "作成しました: https://github.com/noughts/hypergravity/pull/999"
                    )
                ),
                .agentMessage(id: "a1", text: "完了待ちです。")
            ]
        )
        let refs = store.cachedPullRequestRefs(for: updatedSession)
        #expect(refs.map(\.number) == [999])
    }

    @Test func extractGitHubPullRequestRefsHandlesShortAndMultibyteText() {
        #expect(extractGitHubPullRequestRefs(from: "").isEmpty)
        #expect(extractGitHubPullRequestRefs(from: "/pull").isEmpty)
        #expect(extractGitHubPullRequestRefs(from: "日本語テキストだけで PR URL はありません").isEmpty)
        let refs = extractGitHubPullRequestRefs(from: "詳細：https://github.com/noughts/hypergravity/pull/42（確認済み）")
        #expect(refs.map(\.number) == [42])
    }

    @Test func parseGitHubRemoteInfoPrefersOriginFetchAndNormalizesAllRemotes() {
        let output = """
        alpha\thttps://github.com/Org/Alpha.git (fetch)
        alpha\thttps://github.com/Org/Alpha.git (push)
        local\t/tmp/bare-repo.git (fetch)
        origin\tgit@github.com:Noughts/House-Books.git (push)
        origin\thttps://github.com/Noughts/House-Books.git (fetch)
        upstream\tgit@github.com:ExampleOrg/House-Books.git (fetch)
        malformed line without tab
        """

        let info = parseGitHubRemoteInfo(fromRemoteVerboseOutput: output)
        #expect(info.primaryRemote == GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "house-books"))
        #expect(info.repositories == [
            GitHubRepositoryRef(host: "github.com", owner: "org", name: "alpha"),
            GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "house-books"),
            GitHubRepositoryRef(host: "github.com", owner: "exampleorg", name: "house-books")
        ])

        let noOrigin = """
        upstream\tgit@github.com:ExampleOrg/House-Books.git (fetch)
        upstream\tgit@github.com:ExampleOrg/House-Books.git (push)
        """
        #expect(
            parseGitHubRemoteInfo(fromRemoteVerboseOutput: noOrigin).primaryRemote
                == GitHubRepositoryRef(host: "github.com", owner: "exampleorg", name: "house-books")
        )
        #expect(parseGitHubRemoteInfo(fromRemoteVerboseOutput: "") == GitHubRemoteInfo(primaryRemote: nil, repositories: []))
    }

    @Test func filterAndResolvePullRequestsRestrictToAllowedRepositories() {
        let projectRepo = GitHubRepositoryRef(host: "github.com", owner: "Noughts", name: "House-Books")
        let upstreamRepo = GitHubRepositoryRef(host: "github.com", owner: "ExampleOrg", name: "House-Books")
        let projectPR = GitHubPullRequest(
            number: 50,
            title: "Project PR",
            url: URL(string: "https://github.com/noughts/house-books/pull/50")!,
            status: .open,
            headRefName: "feat/sticky"
        )
        let upstreamPR = GitHubPullRequest(
            number: 12,
            title: "Upstream PR",
            url: URL(string: "https://github.com/exampleorg/house-books/pull/12")!,
            status: .open,
            headRefName: "feat/upstream"
        )
        let unrelatedPR = GitHubPullRequest(
            number: 4592,
            title: "Improve responsiveness of `tsc build` to interruption",
            url: URL(string: "https://github.com/microsoft/typescript-go/pull/4592")!,
            status: .closed,
            headRefName: "tsc-build"
        )
        let session = SessionState(
            sessionId: "s-house-books",
            cwd: "/tmp/house-books",
            timeline: [
                makeExecuteToolCall(id: "t1", outputText: unrelatedPR.url.absoluteString),
                makeExecuteToolCall(id: "t2", outputText: upstreamPR.url.absoluteString),
                makeExecuteToolCall(id: "t3", outputText: projectPR.url.absoluteString)
            ]
        )
        let byRef: [GitHubPullRequestRef: GitHubPullRequest] = [
            projectPR.ref!: projectPR,
            upstreamPR.ref!: upstreamPR,
            unrelatedPR.ref!: unrelatedPR
        ]

        let allowed = resolvedPullRequests(
            for: session,
            pullRequestsByCwd: [:],
            pullRequestsByRef: byRef,
            allowedRepositories: [projectRepo, upstreamRepo]
        )
        #expect(allowed.map(\.number) == [50, 12])

        let cwdOnly = resolvedPullRequests(
            for: session,
            pullRequestsByCwd: ["/tmp/house-books": projectPR],
            pullRequestsByRef: byRef,
            allowedRepositories: []
        )
        #expect(cwdOnly.map(\.number) == [50])

        let allRefs = extractGitHubPullRequestRefs(from: session.timeline)
        #expect(filterPullRequestRefs(allRefs, allowedRepositories: nil).count == 3)
        #expect(filterPullRequestRefs(allRefs, allowedRepositories: []).isEmpty)
        #expect(filterPullRequestRefs(allRefs, allowedRepositories: [projectRepo]).map(\.number) == [50])
    }

    @Test func mergeAndPruneRepositoriesByCwdNormalizesAndDropsRemovedSessions() {
        let s1 = ACPSessionSummary(sessionId: "s1", cwd: "/tmp/repo-a", title: "A", updatedAt: nil)
        let s2 = ACPSessionSummary(sessionId: "s2", cwd: "/tmp/repo-b", title: "B", updatedAt: nil)
        let merged = mergeRepositoriesByCwd(
            existing: [
                "/tmp/stale": [GitHubRepositoryRef(host: "github.com", owner: "old", name: "repo")],
                "/tmp/repo-a": [GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "a")]
            ],
            fetched: [
                "/tmp/repo-b": [GitHubRepositoryRef(host: "GitHub.com", owner: "Noughts", name: "B")],
                "/tmp/ignored": [GitHubRepositoryRef(host: "github.com", owner: "x", name: "y")]
            ],
            validSessions: [s1, s2],
            activeSessionCwd: nil
        )
        #expect(merged == [
            "/tmp/repo-a": [GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "a")],
            "/tmp/repo-b": [GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "b")]
        ])

        let pruned = prunedRepositoriesByCwd(merged, validSessions: [s1], activeSessionCwd: "/tmp/repo-b")
        #expect(pruned == merged)
        #expect(prunedRepositoriesByCwd(merged, validSessions: [s1], activeSessionCwd: nil).keys.sorted() == ["/tmp/repo-a"])
    }

    @Test @MainActor func storeFiltersTimelinePullRequestsByProjectRepositories() {
        let suiteName = "HypergravityTests.RepoFilter.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        let projectPR = GitHubPullRequest(
            number: 50,
            title: "Project PR",
            url: URL(string: "https://github.com/noughts/house-books/pull/50")!,
            status: .open,
            headRefName: "feat/books"
        )
        let unrelatedPR = GitHubPullRequest(
            number: 4592,
            title: "Improve responsiveness of `tsc build` to interruption",
            url: URL(string: "https://github.com/microsoft/typescript-go/pull/4592")!,
            status: .closed,
            headRefName: "tsc-build"
        )
        let session = SessionState(
            sessionId: "s1",
            cwd: "/tmp/house-books",
            timeline: [
                makeExecuteToolCall(id: "t1", outputText: unrelatedPR.url.absoluteString),
                makeExecuteToolCall(id: "t2", outputText: projectPR.url.absoluteString)
            ]
        )
        store.loadedSessions["s1"] = session
        store.pullRequestsByRef = [
            projectPR.ref!: projectPR,
            unrelatedPR.ref!: unrelatedPR
        ]

        // 未取得の間は安全側に倒し、タイムライン PR を表示・取得対象に含めない
        #expect(store.pullRequests(for: session).isEmpty)
        #expect(store.pullRequestRefTargets.isEmpty)

        // プロジェクトのリモートが判明したら一致する repo の PR のみを表示・取得対象に含める
        store.repositoriesByCwd["/tmp/house-books"] = [
            GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "house-books")
        ]
        #expect(store.pullRequests(for: session).map(\.number) == [50])
        #expect(store.pullRequestRefTargets.map(\.number) == [50])
    }

    @Test func inspectGitHubRemoteInfoReadsRealGitRepository() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("hypergravity-remote-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let initResult = try await runProcess(
            executablePath: "/usr/bin/git",
            arguments: ["init"],
            workingDirectory: tempRoot.path
        )
        #expect(initResult.status == 0)

        let addOrigin = try await runProcess(
            executablePath: "/usr/bin/git",
            arguments: ["remote", "add", "origin", "https://github.com/Noughts/House-Books.git"],
            workingDirectory: tempRoot.path
        )
        #expect(addOrigin.status == 0)

        let addUpstream = try await runProcess(
            executablePath: "/usr/bin/git",
            arguments: ["remote", "add", "upstream", "git@github.com:ExampleOrg/House-Books.git"],
            workingDirectory: tempRoot.path
        )
        #expect(addUpstream.status == 0)

        let info = await inspectGitHubRemoteInfo(at: tempRoot.path)
        #expect(info.primaryRemote == GitHubRepositoryRef(host: "github.com", owner: "Noughts", name: "House-Books"))
        #expect(info.repositories == [
            GitHubRepositoryRef(host: "github.com", owner: "noughts", name: "house-books"),
            GitHubRepositoryRef(host: "github.com", owner: "exampleorg", name: "house-books")
        ])
    }
}

private extension PullRequestFetchResult {
    var pullRequest: GitHubPullRequest? {
        guard case .found(let pr) = self else { return nil }
        return pr
    }
}

func makeExecuteToolCall(
    id: String,
    title: String = "gh pr create",
    status: ToolCallStatus = .completed,
    commandLine: String? = "gh pr create",
    outputText: String?
) -> TimelineItem {
    .toolCall(
        ToolCallState(
            toolCallId: id,
            name: "run_command",
            title: title,
            kind: "execute",
            status: status,
            rawInput: commandLine.map { .object(["CommandLine": .string($0)]) },
            outputText: outputText
        )
    )
}
