import Foundation
import Testing
@testable import HypergravityKit

@Suite
struct ProcessRunnerTests {
    @Test func highConcurrencyRunProcessDoesNotDeadlockCooperativeThreadPool() async throws {
        let count = 64
        let outputs = try await withThrowingTaskGroup(of: (Int, ProcessOutput).self) { group in
            for i in 0..<count {
                group.addTask {
                    let output = try await runProcess(
                        executablePath: "/bin/sh",
                        arguments: ["-c", "echo out-\(i); echo err-\(i) >&2"]
                    )
                    return (i, output)
                }
            }

            var results: [Int: ProcessOutput] = [:]
            for try await (index, output) in group {
                results[index] = output
            }
            return results
        }

        #expect(outputs.count == count)
        for i in 0..<count {
            let output = try #require(outputs[i])
            #expect(output.status == 0)
            #expect(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "out-\(i)")
            #expect(output.stderr.trimmingCharacters(in: .whitespacesAndNewlines) == "err-\(i)")
        }
    }

    @Test func runProcessPassesStandardInputAndHandlesLargeStdoutAndStderr() async throws {
        let payload = String(repeating: "abcdef0123456789\n", count: 8_000)
        let inputData = Data(payload.utf8)

        let output = try await runProcess(
            executablePath: "/bin/sh",
            arguments: ["-c", "cat | tee /dev/stderr"],
            standardInput: inputData
        )

        #expect(output.status == 0)
        #expect(output.stdout == payload)
        #expect(output.stderr == payload)
    }

    @Test func runProcessPropagatesExitStatusAndMissingExecutableError() async throws {
        let failing = try await runProcess(
            executablePath: "/bin/sh",
            arguments: ["-c", "echo boom >&2; exit 7"]
        )
        #expect(failing.status == 7)
        #expect(failing.stderr.trimmingCharacters(in: .whitespacesAndNewlines) == "boom")

        await #expect(throws: Error.self) {
            _ = try await runProcess(
                executablePath: "/nonexistent/hypergravity-binary",
                arguments: []
            )
        }
    }
}
