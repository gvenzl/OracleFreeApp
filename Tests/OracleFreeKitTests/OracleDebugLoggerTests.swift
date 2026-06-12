import Foundation
import Testing
@testable import OracleFreeKit

struct OracleDebugLoggerTests {
    @Test func debugLoggerWritesMessagesWhenEnabled() throws {
        let logFileURL = temporaryLogFileURL()
        let logger = OracleDebugLogger(isEnabled: true, logFileURL: logFileURL)
        defer {
            try? FileManager.default.removeItem(at: logFileURL.deletingLastPathComponent())
        }

        logger.log("Runtime command started", metadata: [
            "runtime": "Podman",
            "arguments": "machine list --format json"
        ])

        let contents = try String(contentsOf: logFileURL, encoding: .utf8)
        #expect(contents.contains("Runtime command started"))
        #expect(contents.contains("runtime=Podman"))
        #expect(contents.contains("arguments=machine list --format json"))
    }

    @Test func debugLoggerDoesNotWriteMessagesWhenDisabled() throws {
        let logFileURL = temporaryLogFileURL()
        let logger = OracleDebugLogger(isEnabled: false, logFileURL: logFileURL)
        defer {
            try? FileManager.default.removeItem(at: logFileURL.deletingLastPathComponent())
        }

        logger.log("Should not be written")

        #expect(!FileManager.default.fileExists(atPath: logFileURL.path))
    }

    @Test func debugLoggerRedactsPasswordAssignments() {
        #expect(
            OracleDebugLogger.redacted("ORACLE_PASSWORD=Secret123 ORACLE_PWD=OtherSecret") ==
                "ORACLE_PASSWORD=<redacted> ORACLE_PWD=<redacted>"
        )
    }

    private func temporaryLogFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("oracle-debug-logger-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Oracle Free App Debug.log")
    }
}
