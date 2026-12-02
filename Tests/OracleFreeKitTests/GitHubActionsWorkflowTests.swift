import Foundation
import Testing

struct GitHubActionsWorkflowTests {
    @Test func packagingIsManualAndOnlyOptionalPublishingHasWriteAccess() async throws {
        let workflow = try await Workflow()
        let triggers = try #require(workflow.root["on"] as? [String: [String: Any]])
        #expect(Set(triggers.keys) == ["workflow_dispatch"])
        let inputs = try #require(triggers["workflow_dispatch"]?["inputs"] as? [String: [String: Any]])
        #expect(inputs["publish_release"]?["type"] as? String == "boolean")
        #expect(inputs["publish_release"]?["default"] as? Bool == false)
        #expect(inputs["release_tag"] == nil)
        #expect(workflow.root["permissions"] as? [String: String] == ["contents": "read"])
        #expect(workflow.package["permissions"] == nil)
        #expect(workflow.release["permissions"] as? [String: String] == ["contents": "write"])
        #expect(workflow.release["if"] as? String == "${{ inputs.publish_release }}")
        #expect(workflow.release["needs"] as? String == "package-app")
    }

    @Test func versionAndCommitFollowThePackagedCheckoutAndAsset() async throws {
        let workflow = try await Workflow()
        let versionStep = try #require(workflow.packageSteps.first { $0["id"] as? String == "version" })
        let run = try #require(versionStep["run"] as? String)
        let fixture = try ScriptFixture()
        try fixture.copy("script/read_version.sh")
        try fixture.write("VERSION", "9.8.7\n")
        try fixture.stub("git", #"echo abc123"#)
        try fixture.write("version.sh", run)
        let outputs = fixture.root.appendingPathComponent("outputs").path
        let result = try await fixture.run("version.sh", env: ["GITHUB_OUTPUT": outputs])
        #expect(result.status == 0, Comment(rawValue: result.output))
        #expect(Set(try fixture.read("outputs").split(separator: "\n")) == [
            "app_version=9.8.7", "release_tag=v9.8.7", "package_sha=abc123"
        ])
        #expect(workflow.package["outputs"] as? [String: String] == [
            "app_version": "${{ steps.version.outputs.app_version }}",
            "release_tag": "${{ steps.version.outputs.release_tag }}",
            "package_sha": "${{ steps.version.outputs.package_sha }}"
        ])
        let upload = try #require(workflow.packageSteps.first { ($0["uses"] as? String)?.hasPrefix("actions/upload-artifact@") == true })
        let download = try #require(workflow.releaseSteps.first { ($0["uses"] as? String)?.hasPrefix("actions/download-artifact@") == true })
        let checkout = try #require(workflow.releaseSteps.first { ($0["uses"] as? String)?.hasPrefix("actions/checkout@") == true })
        let uploadSettings = try #require(upload["with"] as? [String: String])
        let downloadSettings = try #require(download["with"] as? [String: String])
        #expect(uploadSettings["name"] == "oracle-free-app-dmg")
        #expect(downloadSettings == ["name": "oracle-free-app-dmg", "path": "dist"])
        #expect(uploadSettings["path"] == "dist/Oracle Free App-${{ steps.version.outputs.app_version }}.dmg")
        #expect(uploadSettings["if-no-files-found"] == "error")
        #expect((checkout["with"] as? [String: String])?["ref"] == "${{ needs.package-app.outputs.package_sha }}")
        let env = try #require(workflow.publishStep["env"] as? [String: String])
        #expect(env["RELEASE_ASSET"] == "dist/Oracle Free App-${{ needs.package-app.outputs.app_version }}.dmg")
        #expect(env["RELEASE_TAG"] == "${{ needs.package-app.outputs.release_tag }}")
        #expect(env["PACKAGE_SHA"] == "${{ needs.package-app.outputs.package_sha }}")
    }

    enum Tag: String, CaseIterable {
        case missing, matching, annotatedMatching, moved, annotatedMoved, movedAfterCreate, lookupFailed, createFailed

        var shouldPublish: Bool { [.missing, .matching, .annotatedMatching].contains(self) }
        var shouldCreateTag: Bool { [.missing, .movedAfterCreate, .createFailed].contains(self) }
    }

    @Test(arguments: Tag.allCases)
    func releaseOnlyPublishesAnAssetAgainstItsBuildCommit(tag: Tag) async throws {
        let workflow = try await Workflow()
        let fixture = try ScriptFixture()
        try fixture.copy("script/publish_release.sh")
        try fixture.write("publish-step.sh", try #require(workflow.publishStep["run"] as? String))
        try fixture.write("dist/Oracle Free App-9.8.7.dmg", "DMG")
        try fixture.stub("git", #"""
        printf '%s\n' "$*" >> lookup-args
        echo lookup >> "$CALLS"
        case "$TAG" in
          matching) printf '%s\trefs/tags/v9.8.7\n' "$PACKAGE_SHA";;
          annotatedMatching)
            printf 'tag-object\trefs/tags/v9.8.7\n%s\trefs/tags/v9.8.7^{}\n' "$PACKAGE_SHA";;
          moved) printf 'other-commit\trefs/tags/v9.8.7\n';;
          annotatedMoved)
            printf '%s\trefs/tags/v9.8.7\nother-commit\trefs/tags/v9.8.7^{}\n' "$PACKAGE_SHA";;
          missing|movedAfterCreate)
            if [[ -f tag-created ]]; then
              sha="$PACKAGE_SHA"
              if [[ "$TAG" == movedAfterCreate ]]; then sha=other-commit; fi
              printf '%s\trefs/tags/v9.8.7\n' "$sha"
            fi;;
          lookupFailed) exit 128;;
        esac
        """#)
        try fixture.stub("gh", #"""
        if [[ "$1" == api ]]; then
          echo create-tag >> "$CALLS"
          [[ "$*" == "api --method POST repos/owner/repo/git/refs -f ref=refs/tags/v9.8.7 -f sha=$PACKAGE_SHA" ]]
          [[ "$TAG" != createFailed ]]
          touch tag-created
        else
          echo publish >> "$CALLS"
          printf '%s\n' "$@" > release-args
        fi
        """#)
        let sha = String(repeating: "a", count: 40)
        let result = try await fixture.run("publish-step.sh", env: [
            "TAG": tag.rawValue,
            "PACKAGE_SHA": sha,
            "GITHUB_SERVER_URL": "https://github.com",
            "GITHUB_REPOSITORY": "owner/repo",
            "RELEASE_ASSET": "dist/Oracle Free App-9.8.7.dmg",
            "RELEASE_TAG": "v9.8.7",
            "RELEASE_NAME": "",
            "RELEASE_NOTES": ""
        ])
        let calls = try fixture.read("calls").split(separator: "\n")
        #expect(calls.first == "lookup")
        #expect(Set(try fixture.read("lookup-args").split(separator: "\n")) == [
            "ls-remote https://github.com/owner/repo.git refs/tags/v9.8.7 refs/tags/v9.8.7^{}"
        ])
        #expect(calls.contains("create-tag") == tag.shouldCreateTag)
        #expect(calls.contains("publish") == tag.shouldPublish)
        #expect((result.status == 0) == tag.shouldPublish, Comment(rawValue: result.output))
        if tag.shouldPublish {
            #expect(try fixture.read("release-args").split(separator: "\n") == [
                "release", "create", "v9.8.7", "dist/Oracle Free App-9.8.7.dmg",
                "--repo", "owner/repo", "--verify-tag", "--target", Substring(sha),
                "--title", "v9.8.7", "--notes", "Ad hoc signed, non-notarized Oracle Free App build."
            ])
        }
    }

    private struct Workflow {
        let root: [String: Any]
        let package: [String: Any]
        let release: [String: Any]
        let packageSteps: [[String: Any]]
        let releaseSteps: [[String: Any]]
        let publishStep: [String: Any]

        init() async throws {
            let result = try await ScriptFixture().command("/usr/bin/ruby", [
                "-ryaml", "-rjson", "-e",
                """
                workflow = YAML.safe_load(File.read(ARGV.first))
                # Ruby's system YAML parser interprets an unquoted YAML 1.1 'on' as true.
                workflow['on'] = workflow.delete(true) if workflow.key?(true)
                puts JSON.generate(workflow)
                """,
                ScriptFixture.sourceRoot.appendingPathComponent(".github/workflows/build-app.yml").path
            ])
            try #require(result.status == 0, Comment(rawValue: result.output))
            root = try #require(JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any])
            let jobs = try #require(root["jobs"] as? [String: [String: Any]])
            package = try #require(jobs["package-app"])
            release = try #require(jobs["publish-release"])
            packageSteps = try #require(package["steps"] as? [[String: Any]])
            releaseSteps = try #require(release["steps"] as? [[String: Any]])
            let steps = releaseSteps
            publishStep = try #require(steps.first { $0["name"] as? String == "Publish GitHub release" })
        }
    }
}
