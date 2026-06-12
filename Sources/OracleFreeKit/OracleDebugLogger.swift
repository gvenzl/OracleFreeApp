import Foundation

public final class OracleDebugLogger: @unchecked Sendable {
    public static let shared = OracleDebugLogger()

    private let lock = NSLock()
    private var isEnabled = false
    private var logFileURL: URL
    private let dateFormatter: ISO8601DateFormatter

    public init(
        isEnabled: Bool = false,
        logFileURL: URL = OracleDebugLogger.defaultLogFileURL()
    ) {
        self.isEnabled = isEnabled
        self.logFileURL = logFileURL
        self.dateFormatter = ISO8601DateFormatter()
        self.dateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    public func configure(
        isEnabled: Bool,
        logFileURL: URL = OracleDebugLogger.defaultLogFileURL()
    ) {
        lock.withLock {
            self.isEnabled = isEnabled
            self.logFileURL = logFileURL

            guard isEnabled else {
                return
            }

            createLogFileIfNeeded(lockedLogFileURL: logFileURL)
            appendLine("=== Oracle Free App debug logging enabled ===", to: logFileURL)
        }
    }

    public func log(
        _ message: String,
        metadata: [String: String] = [:],
        fileID: String = #fileID,
        function: String = #function,
        line: Int = #line
    ) {
        lock.withLock {
            guard isEnabled else {
                return
            }

            createLogFileIfNeeded(lockedLogFileURL: logFileURL)
            appendLine(
                formattedLine(
                    message,
                    metadata: metadata,
                    fileID: fileID,
                    function: function,
                    line: line
                ),
                to: logFileURL
            )
        }
    }

    public static func defaultLogFileURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent("Oracle Free App Debug.log")
    }

    public static func redacted(_ text: String) -> String {
        text
            .replacingOccurrences(
                of: #"(?i)(ORACLE_PASSWORD=)[^\s]+"#,
                with: "$1<redacted>",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?i)(ORACLE_PWD=)[^\s]+"#,
                with: "$1<redacted>",
                options: .regularExpression
            )
    }

    private func formattedLine(
        _ message: String,
        metadata: [String: String],
        fileID: String,
        function: String,
        line: Int
    ) -> String {
        let timestamp = dateFormatter.string(from: Date())
        let metadataText = metadata
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\(Self.redacted($0.value))" }
            .joined(separator: " ")
        let source = "\(fileID):\(line) \(function)"
        let redactedMessage = Self.redacted(message)

        if metadataText.isEmpty {
            return "\(timestamp) \(redactedMessage) source=\(source)"
        }

        return "\(timestamp) \(redactedMessage) \(metadataText) source=\(source)"
    }

    private func createLogFileIfNeeded(lockedLogFileURL: URL) {
        let directoryURL = lockedLogFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )

        if !FileManager.default.fileExists(atPath: lockedLogFileURL.path) {
            FileManager.default.createFile(atPath: lockedLogFileURL.path, contents: nil)
        }
    }

    private func appendLine(_ line: String, to fileURL: URL) {
        guard let data = "\(line)\n".data(using: .utf8) else {
            return
        }

        guard let fileHandle = try? FileHandle(forWritingTo: fileURL) else {
            return
        }

        defer {
            try? fileHandle.close()
        }

        do {
            try fileHandle.seekToEnd()
            try fileHandle.write(contentsOf: data)
        } catch {
            return
        }
    }
}
