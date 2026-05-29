import Foundation
import Testing
@testable import OracleFreeKit

struct ContainerRuntimeProcessRunnerTests {
    @Test func runnerReturnsStandardOutputFromCompletedCommand() async throws {
        let data = try await ContainerRuntimeProcessRunner.runCommand(
            commandPath: "/bin/sh",
            runtimeName: "TestRuntime",
            arguments: ["-c", "printf stdout"],
            timeoutNanoseconds: 1_000_000_000
        )

        #expect(String(decoding: data, as: UTF8.self) == "stdout")
    }

    @Test func runnerPreservesStandardOutputAndErrorFromFailedCommands() async throws {
        do {
            _ = try await ContainerRuntimeProcessRunner.runCommand(
                commandPath: "/bin/sh",
                runtimeName: "TestRuntime",
                arguments: ["-c", "printf stdout; printf stderr >&2; exit 7"],
                timeoutNanoseconds: 1_000_000_000
            )
            Issue.record("Expected command failure")
        } catch let failure as ContainerRuntimeCommandFailure {
            #expect(failure.commandOutput == "stdout\nstderr")
        }
    }

    @Test func runnerPreservesStandardOutputAndErrorFromTimedOutCommands() async throws {
        do {
            _ = try await ContainerRuntimeProcessRunner.runCommand(
                commandPath: "/bin/sh",
                runtimeName: "TestRuntime",
                arguments: ["-c", "printf stdout; printf stderr >&2; sleep 1"],
                timeoutNanoseconds: 100_000_000
            )
            Issue.record("Expected command timeout")
        } catch let failure as ContainerRuntimeCommandFailure {
            #expect(failure.commandOutput.contains("stdout"))
            #expect(failure.commandOutput.contains("stderr"))
            #expect(failure.commandOutput.contains("Command timed out after"))
        }
    }

    @Test func runnerReturnsUsableStandardOutputFromTimedOutCommands() async throws {
        let data = try await ContainerRuntimeProcessRunner.runCommand(
            commandPath: "/bin/sh",
            runtimeName: "TestRuntime",
            arguments: ["-c", "printf usable-output; sleep 1"],
            timeoutNanoseconds: 100_000_000
        )

        #expect(String(decoding: data, as: UTF8.self) == "usable-output")
    }

    @Test func runnerDoesNotWaitForGrandchildProcessesToClosePipesAfterTimeout() async throws {
        let startedAt = Date()

        let data = try await ContainerRuntimeProcessRunner.runCommand(
            commandPath: "/bin/sh",
            runtimeName: "TestRuntime",
            arguments: ["-c", "printf usable-output; (sleep 1) & sleep 5"],
            timeoutNanoseconds: 100_000_000
        )

        let elapsed = Date().timeIntervalSince(startedAt)
        #expect(String(decoding: data, as: UTF8.self) == "usable-output")
        #expect(elapsed < 0.75)
    }

    @Test func runnerDoesNotWaitForGrandchildProcessesToClosePipesAfterCommandExit() async throws {
        let startedAt = Date()

        let data = try await ContainerRuntimeProcessRunner.runCommand(
            commandPath: "/bin/sh",
            runtimeName: "TestRuntime",
            arguments: ["-c", "printf usable-output; /bin/sh -c 'sleep 1' & exit 0"],
            timeoutNanoseconds: 1_000_000_000
        )

        let elapsed = Date().timeIntervalSince(startedAt)
        #expect(String(decoding: data, as: UTF8.self) == "usable-output")
        #expect(elapsed < 0.75)
    }
}
