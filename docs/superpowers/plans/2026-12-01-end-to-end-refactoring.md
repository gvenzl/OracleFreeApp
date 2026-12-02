# Oracle Free App Refactoring Implementation Plan

**Goal**  Fix incorrect runtime targeting and lifecycle state first, then remove duplicated and unused code and improve release verification.

**Architecture**  Keep SwiftUI composition in `OracleFreeApp`, runtime and lifecycle logic in `OracleFreeKit`, and all CLI execution in `ContainerRuntimeProcessRunner`. Each task is independently reviewable. The findings below are the basis for this plan.

**Baseline**  Reviewed `4195e52`. `swift build` and `swift test --quiet` passed, with 194 tests in 30 suites. Live runtime and DMG behavior still need smoke tests.

## Constraints

- Keep macOS 14 support, SwiftPM, the current settings file and defaults, and the main-window debug toggle.
- Keep command timeouts at 10 seconds for discovery/logs, 15 seconds for start/stop/delete, 30 seconds for Podman machine start, and 60 seconds for creation. Apply any overall Oracle readiness budget separately.
- Keep packaging and release dispatch manual. Run `swift build` and `swift test` after each code task and `./script/build_and_run.sh --verify` for bundle or app-flow changes. Use `git commit --signoff` for implementation commits.

## 1. Bind runtime actions to the active session (P1)

`OracleFreeMacOSApp` creates an Oracle view model before runtime selection; the Podman callback ignores the chosen machine, and clearing selection leaves the old model and shutdown handler installed. The menu bar can offer Create or Stop when the main window is waiting on detection, a machine, or a runtime choice. See [app bootstrap](../../../Sources/OracleFreeApp/OracleFreeMacOSApp.swift#L157), [menu bar](../../../Sources/OracleFreeKit/OracleFreeMenuBarView.swift#L28), and [Podman commands](../../../Sources/OracleFreeKit/PodmanCommandRuntime.swift#L69).

- [x] Add tests that select a non-default Podman machine while the CLI default points elsewhere. Assert that all container operations use the selected connection and machine commands stay local. Assert that clearing selection disables both action surfaces, cancels the old session's status work, and prevents an old completion from activating it again.
- [x] Replace the 10 ms delay in `machineSelectionIgnoresDuplicateStartRequestsWhileMachineIsStarting` with an explicit synchronization point. Verify the second request has been handled before counting calls and release all suspended operations during test cleanup.
- [x] Move session ownership into a testable main-actor coordinator in `OracleFreeKit`. Let one activation path serve auto-selection and explicit selection. Expose a session to the UI only after runtime prerequisites are known, and have quit consult the coordinator instead of a closure capturing an old view model. Settle an in-flight mutation before changing targets.
- [x] Resolve the chosen Podman machine's actual rootful or rootless connection from runtime data, pass `--connection` before the subcommand, and fail clearly if the target cannot be resolved. Recheck machine state after startup. Keep discovery and machine start separate from connection-scoped commands. Pass the operation explicitly to the runner before adding global flags, using Task 2's command result contract. [Podman connection option](https://docs.podman.io/en/stable/markdown/podman.1.html#connection-c) and [connection listing](https://docs.podman.io/en/latest/markdown/podman-system-connection-list.1.html).
- [x] Distinguish CLI presence from backend availability. For Rancher Desktop, validate the active engine before offering container actions and report the needed engine when `nerdctl` cannot be used. Cover its list and inspection formats with runtime fixtures. [Rancher Desktop engine docs](https://docs.rancherdesktop.io/tutorials/working-with-images/).
- [x] Pin the Docker context or explicit host for the active session, so switching the CLI default cannot redirect subsequent volume commands.
- [ ] Validate live Rancher Desktop container listing and health on an installed containerd backend.

## 2. Give command execution an explicit outcome (P1)

The shared runner can turn any timeout with nonempty stdout and empty stderr into success, including create/delete. It advances elapsed time by requested sleep intervals. Its final pipe drain and readability callback also have separate read paths, so the pipe lifecycle deserves a regression test. See [process runner](../../../Sources/OracleFreeKit/ContainerRuntimeProcessRunner.swift#L67) and [timeout loop](../../../Sources/OracleFreeKit/ContainerRuntimeProcessRunner.swift#L143).

- [x] Add tests for timed-out mutations that print stdout, complete and truncated discovery output, cancellation with inherited pipes, and burst output captured without dropping or reordering bytes.
- [x] Pass `ContainerRuntimeOperation` explicitly and record stdout, stderr and termination outcome separately. Use a monotonic deadline and one serialized nonblocking reader per pipe. Clean up readers on exit, timeout, cancellation, and launch failure. Preserve user-facing command output and the existing operation budgets.
- [x] Allow recovery from a timeout only in explicitly supported read-only discovery paths whose payload can be validated as complete. Keep all mutating timeouts visible and reconcile runtime state before allowing another mutation. Remove Podman's hand-written JSON scan once structured stdout recovery replaces it.

## 3. Keep container state and data ownership accurate (P1)

The service finds a container by name and reports port, volume, and password from the latest settings snapshot. A restart after settings edits can therefore show the wrong connection details or target the wrong volume. Lifecycle generation checks also miss log assignments after an `await`, and successful startup polling only happens after Create/Start. See [inspection](../../../Sources/OracleFreeKit/OracleInstanceService.swift#L63), [delete and connection details](../../../Sources/OracleFreeKit/OracleInstanceService.swift#L129), and [lifecycle refresh](../../../Sources/OracleFreeKit/OracleInstanceViewModel.swift#L125).

- [x] Add regressions for settings changed before relaunch, a same-name unrelated container, a shared volume, partial delete success, stale log results, duplicate commands from both UI surfaces, and attaching to a container that is already starting.
- [x] Separate desired defaults from the managed instance identity. Use runtime inspection for container ID, bindings, mounts and structured health where available. Define a compatibility path for pre-existing containers using verifiable metadata and require confirmation before adopting an ambiguous legacy match. Use verified container ID and mounts for mutations. Treat unknown credentials as unknown and avoid logging inspect environment data.
- [x] Keep volume preservation explicit in the service and UI contracts. Avoid forced removal of a shared or unverified volume. If container removal succeeds but volume removal fails, refresh the container state and report the leftover volume separately.
- [x] Separate observed container state from in-flight work. Guard every async state/log write with the active operation/session, prevent conflicting mutations, and poll readiness from initial attach as well as after actions. Stop polling when the session changes and make readiness expiry and recovery visible.

## 4. Make debug output shareable and settings predictable (P1/P2)

The logger redacts only two whitespace-delimited assignments. Command argument logging includes extra environment values and a generic lifecycle status dump can contain `OracleConnectionInfo.password`. File writes happen synchronously and failures are ignored. The settings sheet saves through its binding on each edit. See [log redaction](../../../Sources/OracleFreeKit/OracleDebugLogger.swift#L70), [status logging](../../../Sources/OracleFreeKit/OracleInstanceViewModel.swift#L157), and [settings binding](../../../Sources/OracleFreeApp/OracleFreeMacOSApp.swift#L46).

- [x] Add file-level tests that use a multiline/spaced password, a custom environment secret, and a ready status, plus tests for a failed write and bounded log size.
- [x] Log safe typed fields, redact environment values before assembling command text, and avoid printing whole model values. Apply a deliberate policy for runtime output that may include secrets, then serialize and cap persisted output off the UI thread. Keep timing, operation IDs, executable/target context, exit reason and bounded diagnostics. Show a warning when the Downloads log cannot be written. Write one session marker per enablement instead of another marker on every settings edit.
- [x] Edit a draft in the settings sheet, validate before saving, and commit once. Check a port in `1...65535`, required image/name, and environment keys, and keep blank volume support. Preserve the existing JSON format, independent debug toggle and load/save warnings. Cover invalid intermediate values, cancel, and save failure.
- [x] Preserve dynamic resizing for small content and add bounded scrolling for oversized main content and settings rows. [Window sizing bridge](../../../Sources/OracleFreeKit/OracleFreeDynamicWindowSizing.swift#L13).
- [ ] Validate on a small display with a long runtime error and 30 environment rows, including reachability of Done.

## 5. Remove redundant code after behavior is covered (P3)

- [x] Remove `ContainerContext` and the unused `ContainerRuntimeSelection` wrapper/property after checking library consumers. Keep `ContainerRuntimeKind` as the selection value. Remove the old environment text parser/serializer and its parser-only tests after confirming the table editor is the only input path.
- [x] Remove test-only forwarding methods where no supported callers depend on them. Remove the default protocol implementations that silently ignore `preservesVolume` and update test doubles to implement that behavior explicitly.
- [x] Consolidate common CLI argument construction after command fixtures establish the supported differences. Preserve runtime-specific machine discovery, structured output and health semantics.
- [x] Remove the unreachable selection label in `MachineListView` and verify that choosing a running or stopped machine still advances to the appropriate view. Fold repeated view wiring where it obscures action availability. Treat menu removal, keyboard shortcuts, dynamic resizing and icon generation as active behavior until a replacement or maintenance check proves otherwise.

## 6. Verify the artifact and simplify release tooling (P1/P2/P3)

The build script stops the running app before handling `--package` and still removes a legacy ZIP. The packaging workflow checks only that a DMG file exists. Script-source substring tests currently lock in incidental implementation details. See [build script](../../../script/build_and_run.sh#L29), [package workflow](../../../.github/workflows/build-app.yml#L62), and [packaging tests](../../../Tests/OracleFreeKitTests/BuildScriptPackagingTests.swift#L9).

- [x] Reject a publish if the existing version tag resolves to a different commit than the package build. Test missing tags, matching tags, and mismatched tags including annotated tags. Preserve the explicit `--repo` argument. [GitHub release API](https://docs.github.com/en/rest/releases/releases#create-a-release).
- [x] Separate launch/restart from bundle assembly. Validate mode before side effects, use temporary staging with cleanup, drop legacy ZIP deletion and keep the previous DMG until replacement succeeds. Pin the tested `dmgbuild` version and prune unused DMG settings and redundant copies after verifying the artifact. Use `VERSION` as the common source for the built bundle and release metadata. Remove or replace the fallback that searches the launch directory's ancestors for an arbitrary `VERSION` file after documenting the SwiftPM development path.
- [x] Add a packaging smoke check that mounts the built DMG read-only, verifies the mounted bundle signature, version, icons and Applications link, then detaches it. Keep the release tag, asset name, manual trigger and job permissions covered. Use behavioral checks for the shell script, and structured workflow checks where useful. Verify `--package` leaves a running app alone.
- [x] Remove `--telemetry` from the script and README. Keep `--logs` for general process diagnostics. Retain `TestPlan.xctestplan` because the local SwiftPM-generated Xcode scheme references it.
- [x] Update `AGENTS.md` and `README.md` with the resulting behavior. Document the downloaded DMG's Apple Silicon requirement after verifying the binary with `lipo -archs`; the release workflow builds on `macos-15` without an Intel build. Keep historical specs as reference. [GitHub runner architectures](https://docs.github.com/en/actions/reference/runners/github-hosted-runners#standard-github-hosted-runners-for-public-repositories).

## Execution order and exit checks

Start with credential redaction from Task 4 and operation typing from Task 2. Complete Task 1, Task 2's timeout handling, and Task 3 next. The release-tag check can proceed independently and should land before the next publish. Finish the settings work, cleanup, and artifact checks. Before release, smoke test Podman pkg/Homebrew paths with a non-default connection, Docker with the current context, Rancher Desktop with containerd and a mismatched engine, the installed DMG outside the checkout, and debug logging enabled from the missing-runtime state. Use disposable instances and volumes for mutation tests.
