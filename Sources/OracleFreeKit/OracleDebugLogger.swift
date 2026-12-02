import Foundation

public final class OracleDebugLogger: @unchecked Sendable {
    public static let shared = OracleDebugLogger()

    private static let maximumFileBytes = 512 * 1024
    private static let maximumPendingRecords = 256
    private static let maximumFieldBytes = 2_048
    private static let allowedFields: Set<String> = [
        "runtime", "runtimes", "supportedRuntimes", "availableRuntimes", "selectedRuntime",
        "previousRuntime", "operation", "operationID", "commandID", "context",
        "commandPath", "executable", "executablePath", "executablePaths", "path",
        "candidateCount", "target", "connection", "connectionName", "machine", "machineName", "isRunning",
        "containerName", "containerID", "volumeName", "image", "hostPort", "databasePort",
        "preservesVolume", "pid", "timeout", "timeoutSeconds", "elapsed", "elapsedMilliseconds",
        "terminationStatus", "terminationReason", "exitCode", "outcome",
        "stdoutBytes", "stderrBytes", "outputBytes", "argumentCount", "environmentVariableCount",
        "extraEnvironmentVariableCount", "containerCount", "machineCount", "hasLogs",
        "instanceState", "machineState", "containerState", "phase", "generation",
        "currentGeneration", "checkIndex", "maximumChecks", "debugLoggingEnabled",
        "errorDomain", "errorCode", "errorType"
    ]
    // Only ContainerRuntimeProcessRunner.redactedArguments may supply this field.
    // The generic "arguments" field is never persisted.
    private static let sanitizedArgumentsField = "sanitizedArguments"

    private typealias FailureHandler = @MainActor @Sendable () -> Void

    private struct Session: Sendable {
        let id = UUID()
        let url: URL
        let onWriteFailure: FailureHandler?
    }

    private let lock = NSLock()
    private var logFileURL: URL
    private var session: Session?
    private var pendingRecords = 0

    // File I/O and formatting state are confined to the serial writer.
    private let writer = DispatchQueue(label: "OracleFreeApp.debug-log", qos: .utility)
    private var preparedFileURL: URL?
    private var failedSessionID: UUID?
    private let dateFormatter: ISO8601DateFormatter

    public init(
        isEnabled: Bool = false,
        logFileURL: URL = OracleDebugLogger.defaultLogFileURL()
    ) {
        self.logFileURL = logFileURL
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.dateFormatter = formatter
        if isEnabled {
            configure(isEnabled: true)
        }
    }

    public func configure(isEnabled: Bool, logFileURL: URL? = nil) {
        configure(isEnabled: isEnabled, logFileURL: logFileURL, onWriteFailure: nil)
    }

    func configure(
        isEnabled: Bool,
        logFileURL: URL? = nil,
        onWriteFailure: (@MainActor @Sendable () -> Void)?
    ) {
        lock.withLock {
            self.logFileURL = logFileURL ?? self.logFileURL
            guard isEnabled else {
                session = nil
                return
            }
            guard session?.url != self.logFileURL else {
                return
            }

            let next = Session(url: self.logFileURL, onWriteFailure: onWriteFailure)
            session = next
            writer.async {
                self.write("=== Oracle Free App debug logging enabled ===", at: Date(), session: next)
            }
        }
    }

    /// Pass selected diagnostic fields only, never command text, raw output, or model descriptions.
    public func log(
        _ message: StaticString,
        metadata: [String: String] = [:],
        fileID: StaticString = #fileID,
        function: StaticString = #function,
        line: Int = #line
    ) {
        lock.withLock {
            guard let session, pendingRecords < Self.maximumPendingRecords else {
                return
            }

            let fields = metadata
                .filter { Self.allowedFields.contains($0.key) || $0.key == Self.sanitizedArgumentsField }
                .sorted { $0.key < $1.key }
                .prefix(16)
                .map { "\($0.key)=\(Self.singleLine($0.value))" }
            let text = ([message.description] + fields + ["source=\(fileID):\(line) \(function)"])
                .joined(separator: " ")
            let date = Date()

            pendingRecords += 1
            writer.async {
                self.write(text, at: date, session: session)
                self.lock.withLock { self.pendingRecords -= 1 }
            }
        }
    }

    func flush() {
        writer.sync {}
    }

    public static func defaultLogFileURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent("Oracle Free App Debug.log")
    }

    private static func singleLine(_ value: String) -> String {
        let prefix = String(decoding: value.utf8.prefix(maximumFieldBytes), as: UTF8.self)
        return prefix.components(separatedBy: .controlCharacters).joined(separator: " ")
    }

    private func write(_ text: String, at date: Date, session: Session) {
        guard failedSessionID != session.id else {
            return
        }
        let data = Data("\(dateFormatter.string(from: date)) \(text)\n".utf8)
        let url = session.url

        do {
            if preparedFileURL != url || !FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                // A previous app version may have persisted credentials. Never append to that file.
                try data.write(to: url, options: .atomic)
                preparedFileURL = url
                return
            }

            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            if size + UInt64(data.count) > Self.maximumFileBytes {
                try data.write(to: url, options: .atomic)
            } else {
                try handle.write(contentsOf: data)
            }
        } catch {
            failedSessionID = session.id
            if let onWriteFailure = session.onWriteFailure {
                Task { @MainActor in onWriteFailure() }
            }
        }
    }
}
