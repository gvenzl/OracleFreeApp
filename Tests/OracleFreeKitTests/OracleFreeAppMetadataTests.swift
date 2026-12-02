import Foundation
import Testing
@testable import OracleFreeKit

struct OracleFreeAppMetadataTests {
    @Test func metadataDefinesApplicationDisplayNameAuthorAndVersion() {
        #expect(OracleFreeAppMetadata.displayName == "Oracle Free App")
        #expect(OracleFreeAppMetadata.author == "Gerald Venzl")
        #expect(!OracleFreeAppMetadata.version.isEmpty)
    }

    @Test func swiftPMBuildReportsDevelopmentInsteadOfUsingTheCheckoutVersionFile() {
        #expect(OracleFreeAppMetadata.version == "development")
    }

    @Test func metadataVersionUsesAssembledBundleVersion() throws {
        let fixture = try ScriptFixture()
        try fixture.write("Fixture.app/Contents/Info.plist", """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>CFBundleShortVersionString</key><string>9.8.7</string>
        </dict></plist>
        """)
        let bundle = try #require(Bundle(url: fixture.root.appendingPathComponent("Fixture.app")))

        #expect(OracleFreeAppMetadata.resolveVersion(in: bundle) == "9.8.7")
    }
}
