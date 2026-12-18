import Testing
@testable import HypergravityKit

@Test func sidebarFiltersAndCyclesWithinSearchResults() {
    let sessions = ["Approval", "Question", "Build", "Idle"].map {
        ACPSessionSummary(sessionId: $0, cwd: "/tmp/repo", title: $0, updatedAt: nil)
    }
    let groups = [SessionProjectGroup(id: "p", displayName: "Project", workspacePath: nil, sessions: sessions)]
    let permission = ACPPermissionRequest(requestID: .int(1), sessionId: "Approval", toolCallId: "t",
                                          toolName: "run_command", title: "ls", argsText: "ls", options: [])
    let question = ACPElicitationRequest(requestID: .int(2), sessionId: "Question", message: "Proceed?", fields: [])
    let loaded = [
        "Approval": appendPermissionRequest(permission, to: SessionState(sessionId: "Approval", cwd: "/tmp/repo", isRunning: true)),
        "Question": appendElicitationRequest(question, to: SessionState(sessionId: "Question", cwd: "/tmp/repo")),
        "Build": SessionState(sessionId: "Build", cwd: "/tmp/repo", isRunning: true)
    ]
    let result = SidebarMatches(groups: groups, query: "project", filter: .needsYou, loaded: loaded)
    #expect(result.groups.first?.sessions.map(\.id) == ["Approval", "Question"])
    #expect(result.runningCount == 1)
    #expect(result.nextWaiting(after: nil)?.id == "Approval")
    #expect(result.nextWaiting(after: "Approval")?.id == "Question")
    #expect(result.nextWaiting(after: "Question")?.id == "Approval")
    let running = SidebarMatches(groups: groups, query: "REPO", filter: .running, loaded: loaded)
    #expect(running.groups.first?.sessions.map(\.id) == ["Build"])
    #expect(running.waiting.count == 2)
    let idle = SidebarMatches(groups: groups, query: "idl", filter: .all, loaded: loaded)
    #expect(idle.groups.first?.sessions.map(\.id) == ["Idle"])
    #expect(idle.nextWaiting(after: nil) == nil)
    #expect(SidebarMatches(groups: groups, query: "missing", filter: .all, loaded: loaded).groups.isEmpty)
}
