import Foundation
import Network

/// `NWPathMonitor` から受け取るネットワーク経路の軽量スナップショット。
nonisolated struct NetworkPathSnapshot: Equatable, Sendable {
    let isSatisfied: Bool
    let interfaceNames: [String]

    init(isSatisfied: Bool, interfaceNames: [String] = []) {
        self.isSatisfied = isSatisfied
        self.interfaceNames = interfaceNames.sorted()
    }
}

/// half-open 状態の SSE ストリーム復旧後に `agy` へ送る再開プロンプト。
nonisolated let networkRecoveryContinuationPrompt = "Network connection was restored. Please continue from where you left off."

/// 前回のネットワーク経路状態から、half-open ソケットの復旧チェックを走らせるべき遷移かを判定する。
/// - 初回通知（`previous == nil`）やオフライン状態では発火しない。
/// - オフライン → オンライン復旧、またはオンライン中のインターフェース構成変化（Wi-Fi 切替・VPN 切替等）で発火する。
nonisolated func shouldTriggerNetworkRecovery(
    previous: NetworkPathSnapshot?,
    current: NetworkPathSnapshot
) -> Bool {
    guard let previous, current.isSatisfied else { return false }
    return previous != current
}

/// ネットワーク復旧後の無応答チェック・ワーカー再起動リカバリの対象となるセッションかを判定する。
/// ローカルツール実行中やユーザー応答待ち・バックグラウンドタスク待ちのセッションは誤中断を防ぐため対象外とする。
nonisolated func isSessionEligibleForNetworkRecovery(_ session: SessionState) -> Bool {
    guard session.isActivelyRunning,
          session.pendingPermissions.isEmpty,
          session.pendingElicitations.isEmpty else {
        return false
    }
    let hasInFlightToolCall = session.timeline.reversed().contains { item in
        guard case .toolCall(let state, _) = item else { return false }
        return state.status.isActive
    }
    return !hasInFlightToolCall
}

/// macOS の `NWPathMonitor` を `AsyncStream<NetworkPathSnapshot>` として提供する薄いラッパー。
/// ストリームがキャンセル／終了されると自動で `NWPathMonitor` を停止する。
nonisolated func makeNetworkPathStream() -> AsyncStream<NetworkPathSnapshot> {
    AsyncStream { continuation in
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "Hypergravity.NetworkPathMonitor")
        monitor.pathUpdateHandler = { path in
            continuation.yield(
                NetworkPathSnapshot(
                    isSatisfied: path.status == .satisfied,
                    interfaceNames: path.availableInterfaces.map(\.name)
                )
            )
        }
        continuation.onTermination = { _ in
            monitor.pathUpdateHandler = nil
            monitor.cancel()
        }
        monitor.start(queue: queue)
    }
}
