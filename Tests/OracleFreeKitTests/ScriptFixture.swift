import Foundation

final class ScriptFixture: Sendable {
    static let sourceRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let processQueue = DispatchQueue(label: "release-script-tests", qos: .utility)

    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init() throws {
        try write("calls", "")
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func write(_ path: String, _ contents: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func copy(_ path: String) throws {
        let contents = try String(contentsOf: Self.sourceRoot.appendingPathComponent(path), encoding: .utf8)
        try write(path, contents)
    }

    func copySystemBinary() throws {
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: "/usr/bin/true"),
            to: bin.appendingPathComponent("OracleFreeApp")
        )
    }

    func stub(_ command: String, _ script: String) throws {
        try write("bin/\(command)", "#!/bin/bash\nset -euo pipefail\n" + script + "\n")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: root.appendingPathComponent("bin/\(command)").path
        )
    }

    func distEntries() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("dist").path).sorted()
    }

    func run(
        _ script: String,
        _ arguments: [String] = [],
        env: [String: String] = [:]
    ) async throws -> (status: Int32, output: String) {
        try await command("/bin/bash", [script] + arguments, env: env)
    }

    func command(
        _ executable: String,
        _ arguments: [String],
        env: [String: String] = [:]
    ) async throws -> (status: Int32, output: String) {
        try await withCheckedThrowingContinuation { continuation in
            Self.processQueue.async {
                continuation.resume(with: Result { try self.runProcess(executable, arguments, env: env) })
            }
        }
    }

    private func runProcess(
        _ executable: String,
        _ arguments: [String],
        env: [String: String]
    ) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = root
        process.environment = ProcessInfo.processInfo.environment.merging([
            "PATH": "\(root.path)/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "CALLS": root.appendingPathComponent("calls").path,
            "TMPDIR": root.path
        ].merging(env) { _, custom in custom }) { _, custom in custom }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }
}
