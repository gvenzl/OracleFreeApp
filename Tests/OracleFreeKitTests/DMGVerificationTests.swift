import Foundation
import Testing

struct DMGVerificationTests {
    @Test(arguments: ["valid", "version", "signature", "icon", "link"])
    func verifiesMountedArtifactAndDetachesEvenOnFailure(defect: String) async throws {
        let fixture = try ScriptFixture()
        try fixture.copy("script/verify_dmg.sh")
        let contents = "volume/Oracle Free App.app/Contents"
        try fixture.write("archive.dmg", "image")
        let version = defect == "version" ? "1.2.3" : "9.8.7"
        try fixture.write("\(contents)/Info.plist", """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>CFBundleShortVersionString</key><string>\(version)</string>
        <key>CFBundleVersion</key><string>9.8.7</string>
        <key>CFBundleIconFile</key><string>OracleFreeAppIcon</string>
        <key>CFBundleExecutable</key><string>OracleFreeApp</string>
        </dict></plist>
        """)
        try fixture.write("\(contents)/Resources/OracleFreeAppIcon.icns", "icon")
        if defect != "icon" {
            try fixture.write("\(contents)/Resources/OracleFreeAppIcon.png", "PNG")
        }
        try fixture.write("\(contents)/MacOS/OracleFreeApp", "bin")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath:
            fixture.root.appendingPathComponent("\(contents)/MacOS/OracleFreeApp").path)
        try FileManager.default.createSymbolicLink(
            atPath: fixture.root.appendingPathComponent("volume/Applications").path,
            withDestinationPath: defect == "link" ? "/tmp" : "/Applications"
        )
        try fixture.stub("hdiutil", #"""
        if [[ "$1" == attach ]]; then
          [[ " $* " == *' -readonly '* ]]
          [[ " $* " == *' -noautoopen '* ]]
          while [[ "$1" != -mountpoint ]]; do shift; done
          [[ "$3" == archive.dmg ]]
          cp -R volume/. "$2"
          echo attach >> "$CALLS"
        else
          [[ "$1" == detach ]]
          echo detach >> "$CALLS"
          rm -rf "$2/Oracle Free App.app" "$2/Applications"
        fi
        """#)
        try fixture.stub("codesign", #"""
        [[ "$*" == --verify\ --deep\ --strict\ * ]]
        [[ "$DEFECT" != signature ]]
        """#)
        try fixture.stub("lipo", #"echo arm64"#)

        let result = try await fixture.run("script/verify_dmg.sh", ["archive.dmg", "9.8.7"], env: ["DEFECT": defect])

        #expect((result.status == 0) == (defect == "valid"), Comment(rawValue: result.output))
        #expect(try fixture.read("calls") == "attach\ndetach\n")
        if defect == "valid" {
            #expect(result.output.contains("arm64"))
        }
    }
}
