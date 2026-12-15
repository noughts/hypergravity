import Foundation

@MainActor
func waitForValue<T>(
    timeout: Duration = .milliseconds(1500),
    pollInterval: Duration = .milliseconds(10),
    produce: () -> T?
) async -> T? {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if let value = produce() {
            return value
        }
        try? await Task.sleep(for: pollInterval)
    }
    return produce()
}

@MainActor
func waitUntil(
    timeout: Duration = .milliseconds(1500),
    pollInterval: Duration = .milliseconds(10),
    condition: () -> Bool
) async {
    _ = await waitForValue(timeout: timeout, pollInterval: pollInterval) {
        condition() ? true : nil
    }
}
