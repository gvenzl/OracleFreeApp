import Foundation
import Testing

struct BuildScriptPackagingTests {
    @Test(arguments: ["--not-a-mode", "--telemetry"])
    func invalidModeDoesNotBuildOrStopTheApp(mode: String) async throws {
        let fixture = try packagingFixture()
        let result = try await fixture.run("script/build_and_run.sh", [mode])

        #expect(result.status == 2)
        #expect(result.output.contains("usage:"))
        #expect(try fixture.read("calls").isEmpty)
    }

    @Test func packageDoesNotRestartOrReplaceTheRunningAppBundle() async throws {
        let fixture = try packagingFixture()
        let result = try await fixture.run("script/build_and_run.sh", ["--package"])

        #expect(result.status == 0, Comment(rawValue: result.output))
        #expect(try fixture.read("calls") == "build\nsign\npackage\ncheck\n")
        #expect(try fixture.read("dist/Oracle Free App.app/running") == "running")
        #expect(try fixture.read("dist/Oracle Free App-9.8.7.dmg") == "new image")
        #expect(try fixture.read("dist/Oracle Free App-9.8.7-unsigned.zip") == "legacy ZIP")
        #expect(try fixture.distEntries() == expectedDistEntries)
    }

    @Test(arguments: ["dmgbuild", "verify"])
    func failedPackageKeepsPreviousImageAndCleansStaging(failure: String) async throws {
        let fixture = try packagingFixture()
        let result = try await fixture.run("script/build_and_run.sh", ["--package"], env: ["FAIL": failure])

        #expect(result.status != 0)
        let expectedCalls = failure == "dmgbuild" ? "build\nsign\npackage\n" : "build\nsign\npackage\ncheck\n"
        #expect(try fixture.read("calls") == expectedCalls)
        #expect(try fixture.read("dist/Oracle Free App-9.8.7.dmg") == "old image")
        #expect(try fixture.read("dist/Oracle Free App.app/running") == "running")
        #expect(try fixture.distEntries() == expectedDistEntries)
    }

    private var expectedDistEntries: [String] {
        ["Oracle Free App-9.8.7-unsigned.zip", "Oracle Free App-9.8.7.dmg", "Oracle Free App.app"]
    }

    private func packagingFixture() throws -> ScriptFixture {
        let fixture = try ScriptFixture()
        try fixture.copy("script/build_and_run.sh")
        try fixture.copy("script/read_version.sh")
        try fixture.write("VERSION", "9.8.7\n")
        try fixture.write("dist/Oracle Free App.app/running", "running")
        try fixture.write("dist/Oracle Free App-9.8.7.dmg", "old image")
        try fixture.write("dist/Oracle Free App-9.8.7-unsigned.zip", "legacy ZIP")
        try fixture.write("Sources/OracleFreeKit/Resources/OracleFreeAppIcon.icns", "ICNS")
        try fixture.write("Sources/OracleFreeKit/Resources/OracleFreeAppIcon.png", "PNG")
        try fixture.copySystemBinary()
        try fixture.stub("pkill", #"echo stop >> "$CALLS""#)
        try fixture.stub("open", #"echo open >> "$CALLS""#)
        try fixture.stub("swift", #"""
        if [[ $1 == */generate_dmg_background.swift ]]; then
          echo background > "$2"
        elif [[ ${2:-} == --show-bin-path ]]; then
          printf '%s\n' "$PWD/bin"
        else
          echo build >> "$CALLS"
        fi
        """#)
        try fixture.stub("codesign", #"""
        if [[ $1 == --force ]]; then
          app="${@: -1}"
          [[ -s "$app/Contents/Resources/OracleFreeAppIcon.icns" ]]
          [[ -s "$app/Contents/Resources/OracleFreeAppIcon.png" ]]
          [[ $(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist") == 9.8.7 ]]
          [[ $(/usr/bin/plutil -extract CFBundleVersion raw "$app/Contents/Info.plist") == 9.8.7 ]]
          touch "$app/Contents/signed"
          echo sign >> "$CALLS"
        fi
        """#)
        try fixture.stub("python3", #"""
        if [[ $1 == -m ]]; then
          echo package >> "$CALLS"
          for arg do
            case $arg in
              app=*) [[ -f "${arg#app=}/Contents/signed" ]];;
              background=*) [[ -s "${arg#background=}" ]];;
            esac
          done
          printf 'new image' > "${@: -1}"
          [[ ${FAIL:-} != dmgbuild ]]
        fi
        """#)
        try fixture.write("script/verify_dmg.sh", #"""
        set -eu
        echo check >> "$CALLS"
        [[ -s "$1" ]]
        [[ ${FAIL:-} != verify ]]
        """#)
        return fixture
    }
}
