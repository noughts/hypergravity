import Foundation
import Testing
@testable import HypergravityKit

@Suite
struct NetworkRecoveryTests {
    @Test func shouldTriggerNetworkRecoveryDetectsReconnectAndInterfaceChangesOnly() {
        let offline = NetworkPathSnapshot(isSatisfied: false, interfaceNames: [])
        let wifi = NetworkPathSnapshot(isSatisfied: true, interfaceNames: ["en0"])
        let wifiWithVPN = NetworkPathSnapshot(isSatisfied: true, interfaceNames: ["utun4", "en0"])
        let wifiWithVPNSorted = NetworkPathSnapshot(isSatisfied: true, interfaceNames: ["en0", "utun4"])
        let ethernet = NetworkPathSnapshot(isSatisfied: true, interfaceNames: ["en7"])

        // 初回通知では発火しない
        #expect(shouldTriggerNetworkRecovery(previous: nil, current: wifi) == false)
        #expect(shouldTriggerNetworkRecovery(previous: nil, current: offline) == false)

        // オフライン遷移・オフライン継続では発火しない
        #expect(shouldTriggerNetworkRecovery(previous: wifi, current: offline) == false)
        #expect(shouldTriggerNetworkRecovery(previous: offline, current: offline) == false)

        // オフライン → オンライン復旧で発火する
        #expect(shouldTriggerNetworkRecovery(previous: offline, current: wifi) == true)

        // 同じインターフェース構成のままでは発火しない（順序違いも同一扱い）
        #expect(shouldTriggerNetworkRecovery(previous: wifi, current: wifi) == false)
        #expect(shouldTriggerNetworkRecovery(previous: wifiWithVPN, current: wifiWithVPNSorted) == false)

        // オンライン中のインターフェース構成変化（Wi-Fi ⇔ 有線、VPN 切替等）で発火する
        #expect(shouldTriggerNetworkRecovery(previous: wifi, current: ethernet) == true)
        #expect(shouldTriggerNetworkRecovery(previous: wifi, current: wifiWithVPN) == true)
        #expect(shouldTriggerNetworkRecovery(previous: wifiWithVPN, current: wifi) == true)
    }

    @Test func isSessionEligibleForNetworkRecoveryExcludesToolCallsAndUserWaits() {
        let runningLLM = SessionState(sessionId: "s1", cwd: "/tmp", isRunning: true)
        #expect(isSessionEligibleForNetworkRecovery(runningLLM) == true)

        let idle = SessionState(sessionId: "s1", cwd: "/tmp", isRunning: false)
        #expect(isSessionEligibleForNetworkRecovery(idle) == false)

        let waitingBg = SessionState(
            sessionId: "s1",
            cwd: "/tmp",
            isRunning: true,
            isWaitingForBackgroundTasks: true
        )
        #expect(isSessionEligibleForNetworkRecovery(waitingBg) == false)

        let withPermission = SessionState(
            sessionId: "s1",
            cwd: "/tmp",
            pendingPermissions: [
                ACPPermissionRequest(
                    requestID: .int(1),
                    sessionId: "s1",
                    toolCallId: "t1",
                    toolName: "run_command",
                    title: "Run",
                    argsText: "",
                    options: []
                )
            ],
            isRunning: true
        )
        #expect(isSessionEligibleForNetworkRecovery(withPermission) == false)

        let withElicitation = SessionState(
            sessionId: "s1",
            cwd: "/tmp",
            pendingElicitations: [
                ACPElicitationRequest(
                    requestID: .int(2),
                    sessionId: "s1",
                    message: "Pick one",
                    fields: []
                )
            ],
            isRunning: true
        )
        #expect(isSessionEligibleForNetworkRecovery(withElicitation) == false)

        let inProgressTool = ToolCallState(
            toolCallId: "tc-1",
            name: "run_command",
            title: "swift test",
            kind: "execute",
            status: .inProgress,
            outputText: nil
        )
        let runningTool = SessionState(
            sessionId: "s1",
            cwd: "/tmp",
            timeline: [.toolCall(inProgressTool)],
            isRunning: true
        )
        #expect(isSessionEligibleForNetworkRecovery(runningTool) == false)

        let pendingTool = ToolCallState(
            toolCallId: "tc-2",
            name: "run_command",
            title: "swift test",
            kind: "execute",
            status: .pending,
            outputText: nil
        )
        let runningPendingTool = SessionState(
            sessionId: "s1",
            cwd: "/tmp",
            timeline: [.toolCall(pendingTool)],
            isRunning: true
        )
        #expect(isSessionEligibleForNetworkRecovery(runningPendingTool) == false)

        let completedTool = ToolCallState(
            toolCallId: "tc-3",
            name: "read_file",
            title: "README.md",
            kind: "read",
            status: .completed,
            outputText: nil
        )
        let runningAfterCompletedTool = SessionState(
            sessionId: "s1",
            cwd: "/tmp",
            timeline: [.toolCall(completedTool)],
            isRunning: true
        )
        #expect(isSessionEligibleForNetworkRecovery(runningAfterCompletedTool) == true)
    }
}
