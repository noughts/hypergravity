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

        let pr = try #require(parsePullRequestGraphQLResponse(Data(json.utf8)))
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

        let pr = try #require(parsePullRequestGraphQLResponse(Data(json.utf8)))
        #expect(pr.number == 57)
        #expect(pr.status == .merged)
    }

    @Test func parseGraphQLResponseReturnsNilForEmptyOrInvalid() {
        let empty = """
        {"data":{"repository":{"pullRequests":{"nodes":[]}}}}
        """
        #expect(parsePullRequestGraphQLResponse(Data(empty.utf8)) == nil)
        #expect(parsePullRequestGraphQLResponse(Data("not json".utf8)) == nil)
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
}
