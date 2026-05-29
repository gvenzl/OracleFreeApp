import Foundation
import Testing

struct GitHubActionsWorkflowTests {
    @Test func buildAppWorkflowDoesNotHardCodeVersionedDMGPath() throws {
        let workflow = try String(
            contentsOfFile: ".github/workflows/build-app.yml",
            encoding: .utf8
        )

        #expect(
            workflow.range(
                of: #"Oracle Free App-[0-9]+\.[0-9]+\.[0-9]+\.dmg"#,
                options: .regularExpression
            ) == nil
        )
        #expect(workflow.contains("dist/Oracle Free App-${{ steps.version.outputs.app_version }}.dmg"))
    }

    @Test func buildAppWorkflowInstallsDmgbuildBeforePackaging() throws {
        let workflow = try String(
            contentsOfFile: ".github/workflows/build-app.yml",
            encoding: .utf8
        )

        let venvIndex = try #require(workflow.range(of: "python3 -m venv .venv-dmgbuild")?.lowerBound)
        let pathIndex = try #require(workflow.range(of: "echo \"$PWD/.venv-dmgbuild/bin\" >> \"$GITHUB_PATH\"")?.lowerBound)
        let installIndex = try #require(workflow.range(of: "python -m pip install dmgbuild")?.lowerBound)
        let packageIndex = try #require(workflow.range(of: "./script/build_and_run.sh --package")?.lowerBound)

        #expect(workflow.range(of: "pip install --user") == nil)
        #expect(venvIndex < installIndex)
        #expect(pathIndex < packageIndex)
        #expect(installIndex < packageIndex)
    }

    @Test func buildAppWorkflowDerivesPackageVersionAndReleaseTagFromVersionFile() throws {
        let workflow = try String(
            contentsOfFile: ".github/workflows/build-app.yml",
            encoding: .utf8
        )

        let readVersionIndex = try #require(workflow.range(of: "id: version")?.lowerBound)
        let packageIndex = try #require(workflow.range(of: "./script/build_and_run.sh --package")?.lowerBound)
        let releaseIndex = try #require(workflow.range(of: "gh release create \"$RELEASE_TAG\"")?.lowerBound)

        #expect(workflow.contains("app_version=\"$(tr -d '[:space:]' < VERSION)\""))
        #expect(workflow.contains("echo \"app_version=$app_version\" >> \"$GITHUB_OUTPUT\""))
        #expect(workflow.contains("echo \"release_tag=v$app_version\" >> \"$GITHUB_OUTPUT\""))
        #expect(workflow.contains("PACKAGE_IMAGE: dist/Oracle Free App-${{ steps.version.outputs.app_version }}.dmg"))
        #expect(workflow.contains("release_tag: ${{ steps.version.outputs.release_tag }}"))
        #expect(workflow.contains("RELEASE_TAG: ${{ needs.package-app.outputs.release_tag }}"))
        #expect(workflow.range(of: "inputs.release_tag") == nil)
        #expect(readVersionIndex < packageIndex)
        #expect(packageIndex < releaseIndex)
    }

    @Test func buildAppWorkflowUsesWritePermissionOnlyForReleasePublishing() throws {
        let workflow = try String(
            contentsOfFile: ".github/workflows/build-app.yml",
            encoding: .utf8
        )

        let packageJobIndex = try #require(workflow.range(of: "package-app:")?.lowerBound)
        let releaseJobIndex = try #require(workflow.range(of: "publish-release:")?.lowerBound)

        #expect(workflow.contains("permissions:\n  contents: read"))
        #expect(workflow.contains("permissions:\n      contents: write"))
        #expect(packageJobIndex < releaseJobIndex)
    }

    @Test func buildAppWorkflowPublishesReleaseWithoutRequiringGitCheckout() throws {
        let workflow = try String(
            contentsOfFile: ".github/workflows/build-app.yml",
            encoding: .utf8
        )

        let downloadIndex = try #require(workflow.range(of: "uses: actions/download-artifact@v4")?.lowerBound)
        let releaseIndex = try #require(workflow.range(of: "gh release create \"$RELEASE_TAG\"")?.lowerBound)

        #expect(workflow.contains("--repo \"$GITHUB_REPOSITORY\""))
        #expect(downloadIndex < releaseIndex)
    }
}
