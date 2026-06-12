import Foundation

public struct DefaultContainerRuntimeDetector: ContainerRuntimeDetector {
    private let lookupExecutableNamed: @Sendable (String) -> String?

    public init() {
        self.lookupExecutableNamed = Self.defaultLookupExecutable(named:)
    }

    public init(lookupExecutableNamed: @escaping @Sendable (String) -> String?) {
        self.lookupExecutableNamed = lookupExecutableNamed
    }

    public func detectInstalledRuntimes() async throws -> ContainerRuntimeInstallationStatus {
        OracleDebugLogger.shared.log("Runtime detection started", metadata: [
            "supportedRuntimes": ContainerRuntimeKind.allCases.map(\.displayName).joined(separator: ", ")
        ])
        var executablePathsByRuntime: [ContainerRuntimeKind: ContainerRuntimeExecutablePaths] = [:]
        let installedRuntimes = ContainerRuntimeKind.allCases.compactMap { runtime -> ContainerRuntimeKind? in
            var pathsByExecutableName: [String: String] = [:]

            for executableName in runtime.requiredExecutableNames {
                guard let path = lookupExecutableNamed(executableName) else {
                    OracleDebugLogger.shared.log("Runtime executable missing", metadata: [
                        "runtime": runtime.displayName,
                        "executable": executableName
                    ])
                    return nil
                }

                pathsByExecutableName[executableName] = path
                OracleDebugLogger.shared.log("Runtime executable found", metadata: [
                    "runtime": runtime.displayName,
                    "executable": executableName,
                    "path": path
                ])
            }

            executablePathsByRuntime[runtime] = ContainerRuntimeExecutablePaths(
                pathsByExecutableName: pathsByExecutableName
            )
            return runtime
        }

        switch installedRuntimes.count {
        case 0:
            OracleDebugLogger.shared.log("Runtime detection completed", metadata: [
                "status": "noSupportedRuntimeInstalled"
            ])
            return .noSupportedRuntimeInstalled
        case 1:
            let runtime = installedRuntimes[0]
            OracleDebugLogger.shared.log("Runtime detection completed", metadata: [
                "status": "oneRuntimeAvailable",
                "runtime": runtime.displayName
            ])
            return .oneRuntimeAvailable(
                runtime,
                executablePaths: executablePathsByRuntime[runtime] ?? .empty
            )
        default:
            OracleDebugLogger.shared.log("Runtime detection completed", metadata: [
                "status": "multipleRuntimesAvailable",
                "runtimes": installedRuntimes.map(\.displayName).joined(separator: ", ")
            ])
            return .multipleRuntimesAvailable(
                installedRuntimes,
                executablePathsByRuntime: executablePathsByRuntime
            )
        }
    }

    static func defaultLookupExecutable(named executableName: String) -> String? {
        let fileManager = FileManager.default
        let candidates = candidateExecutablePaths(named: executableName)
        OracleDebugLogger.shared.log("Looking up runtime executable", metadata: [
            "executable": executableName,
            "candidateCount": String(candidates.count),
            "candidates": candidates.joined(separator: ", ")
        ])
        if let candidatePath = candidates.first(where: {
            fileManager.isExecutableFile(atPath: $0)
        }) {
            return candidatePath
        }

        return lookupExecutableOnLaunchPath(named: executableName)
    }

    static func candidateExecutablePaths(named executableName: String) -> [String] {
        candidateExecutablePaths(
            named: executableName,
            systemPathDirectories: systemPathDirectories()
        )
    }

    static func candidateExecutablePaths(
        named executableName: String,
        systemPathDirectories: [String]
    ) -> [String] {
        let homeDirectory = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates: [String] = []

        func append(_ path: String) {
            if !candidates.contains(path) {
                candidates.append(path)
            }
        }

        switch executableName {
        case "docker":
            append("/Applications/Docker.app/Contents/Resources/bin/docker")
        case "podman":
            append("/opt/podman/bin/podman")
        case "rdctl":
            append("/Applications/Rancher Desktop.app/Contents/Resources/resources/darwin/bin/rdctl")
            append("\(homeDirectory)/.rd/bin/rdctl")
        case "nerdctl":
            append("/Applications/Rancher Desktop.app/Contents/Resources/resources/darwin/bin/nerdctl")
            append("\(homeDirectory)/.rd/bin/nerdctl")
        default:
            break
        }

        for directory in [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ] {
            append("\(directory)/\(executableName)")
        }

        for directory in systemPathDirectories {
            append("\(directory)/\(executableName)")
        }

        return candidates
    }

    static func systemPathDirectories(
        pathsFile: String = "/etc/paths",
        pathsDirectory: String = "/etc/paths.d"
    ) -> [String] {
        let fileManager = FileManager.default
        var directories: [String] = []

        func appendDirectory(_ line: String) {
            let directory = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !directory.isEmpty, !directory.hasPrefix("#"), !directories.contains(directory) else {
                return
            }

            directories.append(directory)
        }

        func appendDirectories(from filePath: String) {
            guard let contents = try? String(contentsOfFile: filePath, encoding: .utf8) else {
                return
            }

            contents.components(separatedBy: .newlines).forEach(appendDirectory)
        }

        appendDirectories(from: pathsFile)

        guard let pathEntries = try? fileManager.contentsOfDirectory(atPath: pathsDirectory).sorted() else {
            return directories
        }

        for pathEntry in pathEntries {
            let path = (pathsDirectory as NSString).appendingPathComponent(pathEntry)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                continue
            }

            appendDirectories(from: path)
        }

        return directories
    }

    static func launchPathExecutablePaths(named executableName: String, path: String) -> [String] {
        path
            .split(separator: ":")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { "\($0)/\(executableName)" }
    }

    private static func lookupExecutableOnLaunchPath(named executableName: String) -> String? {
        let fileManager = FileManager.default
        let launchPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        return launchPathExecutablePaths(named: executableName, path: launchPath)
            .first(where: { fileManager.isExecutableFile(atPath: $0) })
    }
}
