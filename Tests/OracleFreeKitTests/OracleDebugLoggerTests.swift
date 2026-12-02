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
            "operation": "List machines"
        ])
        logger.flush()

        let contents = try String(contentsOf: logFileURL, encoding: .utf8)
        #expect(contents.contains("Runtime command started"))
        #expect(contents.contains("runtime=Podman"))
        #expect(contents.contains("operation=List machines"))
    }

    @Test func debugLoggerDoesNotWriteMessagesWhenDisabled() throws {
        let logFileURL = temporaryLogFileURL()
        let logger = OracleDebugLogger(isEnabled: false, logFileURL: logFileURL)
        defer {
            try? FileManager.default.removeItem(at: logFileURL.deletingLastPathComponent())
        }

        logger.log("Should not be written")
        logger.flush()

        #expect(!FileManager.default.fileExists(atPath: logFileURL.path))
    }

    @Test func debugLoggerOmitsRawArgumentsOutputAndStatusFromFile() throws {
        let logFileURL = temporaryLogFileURL()
        let logger = OracleDebugLogger(isEnabled: true, logFileURL: logFileURL)
        defer { try? FileManager.default.removeItem(at: logFileURL.deletingLastPathComponent()) }

        logger.log("Runtime command completed", metadata: [
            "arguments": "--env ORACLE_PASSWORD=first part\nsecond part --env APP_TOKEN=custom-secret",
            "sanitizedArguments": "run --env <redacted>",
            "stdout": "first part\nsecond part and custom-secret",
            "status": "ready(OracleConnectionInfo(password: ready-secret))",
            "operation": "Create container",
            "commandID": "command-1",
            "elapsed": "0.125 seconds",
            "stdoutBytes": "43"
        ])
        logger.flush()

        let contents = try String(contentsOf: logFileURL, encoding: .utf8)
        #expect(contents.contains("operation=Create container"))
        #expect(contents.contains("sanitizedArguments=run --env <redacted>"))
        #expect(contents.contains("commandID=command-1"))
        #expect(contents.contains("elapsed=0.125 seconds"))
        #expect(contents.contains("stdoutBytes=43"))
        for secret in ["first part", "second part", "custom-secret", "ready-secret"] {
            #expect(!contents.contains(secret))
        }
    }

    @Test func debugLoggerWritesOneMarkerPerEnablement() throws {
        let logFileURL = temporaryLogFileURL()
        let logger = OracleDebugLogger(logFileURL: logFileURL)
        defer { try? FileManager.default.removeItem(at: logFileURL.deletingLastPathComponent()) }

        logger.configure(isEnabled: true, logFileURL: logFileURL)
        logger.configure(isEnabled: true, logFileURL: logFileURL)
        logger.flush()
        let firstSession = try String(contentsOf: logFileURL, encoding: .utf8)
        #expect(firstSession.components(separatedBy: "debug logging enabled").count == 2)

        logger.configure(isEnabled: false, logFileURL: logFileURL)
        logger.configure(isEnabled: true, logFileURL: logFileURL)
        logger.flush()
        let twoSessions = try String(contentsOf: logFileURL, encoding: .utf8)
        #expect(twoSessions.components(separatedBy: "debug logging enabled").count == 3)
    }

    @Test func debugLoggerReplacesLegacyLogOnFirstEnablement() throws {
        let logFileURL = temporaryLogFileURL()
        defer { try? FileManager.default.removeItem(at: logFileURL.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: logFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Credentials from an older app version".utf8).write(to: logFileURL)
        let logger = OracleDebugLogger(logFileURL: logFileURL)
        logger.configure(isEnabled: true, logFileURL: logFileURL)
        logger.flush()

        let contents = try String(contentsOf: logFileURL, encoding: .utf8)
        #expect(!contents.contains("Credentials from an older app version"))
    }

    @Test func debugLoggerKeepsFileBoundedAndRetainsRecentEntries() throws {
        let logFileURL = temporaryLogFileURL()
        let logger = OracleDebugLogger(isEnabled: true, logFileURL: logFileURL)
        defer { try? FileManager.default.removeItem(at: logFileURL.deletingLastPathComponent()) }
        for index in 0..<300 {
            logger.log("Command completed", metadata: ["path": String(repeating: "x", count: 8_192), "pid": String(index)])
            if index.isMultiple(of: 30) { logger.flush() }
        }
        logger.log("Recent command completed")
        logger.flush()

        let contents = try String(contentsOf: logFileURL, encoding: .utf8)
        #expect(contents.utf8.count <= 512 * 1024)
        #expect(contents.hasSuffix("\n"))
        #expect(contents.contains("Recent command completed"))
    }

    private func temporaryLogFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("oracle-debug-logger-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Oracle Free App Debug.log")
    }
}
