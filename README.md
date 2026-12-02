# Oracle Free App

Oracle Free App is a macOS app for running Oracle Database Free in a local container. It detects supported container runtimes, creates and manages one Oracle Database Free container, and shows the connection details needed to use the database.

## Requirements

- macOS 14 or newer. The GitHub release DMG is built for Apple Silicon.
- Swift 6.1 or newer for local development
- One supported container runtime:
  - Docker, using the `docker` CLI
  - Podman, using the `podman` CLI
  - Rancher Desktop with the containerd engine, using `rdctl` to check the engine and `nerdctl` for container commands

Podman requires a running machine and a matching system connection. Docker and Rancher Desktop use their active backend.

The app resolves runtime commands by checking common macOS install locations, macOS path configuration files, and then the launch environment's `PATH`. This keeps packaged/Finder launches from depending solely on a terminal shell configuration. Runtime commands wait until the underlying Docker, Podman, or Rancher Desktop command exits or reaches an operation-specific timeout; failed and timed-out commands show a dialog with the command output.

For runtime issues, turn on **Enable Debug Logging** in the main window. The app writes a bounded diagnostic log to `~/Downloads/Oracle Free App Debug.log` with runtime detection, executable paths, selected targets, sanitized commands, timing, and lifecycle transitions. To capture startup detection, relaunch with logging enabled. Command output sizes are recorded in the log. The failure dialog shows the captured output.

## Running Locally

Use the project script from the repository root:

```bash
./script/build_and_run.sh
```

The script builds the Swift package, creates `dist/Oracle Free App.app`, and launches the app bundle. It also stops any existing `OracleFreeApp` process before relaunching.

Useful variants:

```bash
./script/build_and_run.sh --verify
./script/build_and_run.sh --logs
./script/build_and_run.sh --debug
./script/build_and_run.sh --package
```

The `--package` mode creates `dist/Oracle Free App-<version>.dmg` from the repository root `VERSION`. In a Python virtual environment, run `python3 -m pip install -r script/requirements-dmgbuild.txt` before packaging. The DMG contains an ad hoc signed, non-notarized app and an Applications shortcut.

## Default Container Configuration

The default settings are:

- Image: `ghcr.io/gvenzl/oracle-free`
- Container name: `oracle-free`
- Host port: `1521`
- Container port: `1521`
- Volume: `oracle-free-data`
- Password: `OracleFree123`
- Environment: `ORACLE_PASSWORD=OracleFree123`
- Debug logging: disabled

Open **Configuration** from the main view or menu bar item to change the image, container name, host port, volume name, password, and extra environment variables before creating the container.

Debug logging is controlled from the main window so it can be enabled even when runtime detection fails.

Save the validated configuration in the dialog to persist it under Application Support. The app reloads those defaults on the next launch.

Extra environment variable keys are uppercased before they are passed to the runtime. `ORACLE_PASSWORD` and `ORACLE_PWD` are reserved for the password field, so user-provided extra variables with either name are ignored when the container command is built.

An empty volume name omits the `--volume` option when creating the container. Deletion uses the container's verified data mount. The delete dialog preserves its named volume by default. The runtime can refuse to remove a volume that another container uses.

## Connection Details

Once the container is ready, the app displays selectable connection details:

- Host: `localhost`
- Port: published host port, default `1521`
- Service: `FREEPDB1`
- Username: `system`
- Password: the configured value when reported for an app-managed container
- Connection string: `system/OracleFree123@localhost:1521/FREEPDB1`

The app shows the configured password in clear text and omits it from the connection string when unavailable. An existing database on a reused volume keeps its original password.

## Runtime Behavior

On launch, the app detects installed runtimes. If multiple runtimes are available, it asks you to choose Docker, Podman, or Rancher Desktop. After a runtime is selected, the main window shows the active runtime and offers a **Change** button when more than one runtime is available.

The main window and menu bar share the active session. Docker commands keep the context or explicit host selected when the session started. Containers created by the app carry a label so they can be rediscovered on the same backend after settings change. Older unlabeled Oracle Database Free containers require approval for each session before the app manages them.

Runtime detection records the resolved executable paths and reuses those paths for later container commands. Current lookup locations include Docker.app, Rancher Desktop.app, `~/.rd/bin`, the Podman pkg installer path `/opt/podman/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, standard system binary directories, `/etc/paths`, `/etc/paths.d`, and finally the launch environment's `PATH`.

For Podman, the app loads available machines and selects a running default machine when one is available. Container commands use the selected machine's resolved system connection. After starting a machine the app checks its reported status before enabling actions.

The app checks the container health status and only marks Oracle Database Free as ready once the runtime reports a healthy container. While the container is starting or after failures, the app can show recent container logs. Runtime command failures and timeouts are also shown in a dialog with the command output so the user can decide the next recovery step.

The app can recover complete, validated output from supported discovery commands that timed out. A mutation that times out reports the timeout and triggers a state check.

Runtime and machine state updates are guarded so stale async responses from an earlier runtime selection, Podman machine load, or Oracle lifecycle operation cannot overwrite newer UI state. With debug logging enabled, ignored stale responses are written to the log with their generation metadata.

When the app quits or the main window closes, it attempts to stop the Oracle Database Free container.

## Development

Build:

```bash
swift build
```

Run all tests:

```bash
swift test
```

List tests:

```bash
swift test list
```

Run one test suite:

```bash
swift test --filter 'OracleFreeKitTests.RootViewTests'
```

This project uses Swift Testing, not XCTest.

## Continuous Integration

GitHub Actions workflows are defined under `.github/workflows/`:

- `tests.yml` runs `swift build` and `swift test`.
- `build-app.yml` is on-demand only, runs `./script/build_and_run.sh --package`, and uploads the ad hoc signed, non-notarized app archive as an artifact. When manually dispatching the workflow, enable `publish_release` to publish the DMG directly as a GitHub Release; the release tag is derived from `VERSION` as `v<VERSION>`.

The packaging job runs on `macos-15` with read-only repository permissions. It verifies the mounted artifact before upload. The optional publishing job has write permission and checks that an existing version tag points to the commit used for the build.

## Troubleshooting

**No supported container runtime found**

Install Docker, Podman, or Rancher Desktop. The app checks common macOS install locations, including the Podman pkg installer path `/opt/podman/bin`, reads `/etc/paths` and `/etc/paths.d`, and then falls back to `PATH`; if you installed a runtime somewhere custom, add its CLI to one of those path configuration files or symlink it into a common location such as `/opt/homebrew/bin` or `/usr/local/bin`.

**Rancher Desktop is not offered**

The app requires both `rdctl` and `nerdctl` and a running containerd backend. Rancher Desktop makes its command-line tools available in Rancher Desktop.app or `~/.rd/bin`.

**Configuration warning on startup or save**

The app stores container configuration as JSON in the user's Application Support folder. If that file is corrupt or cannot be written, the app shows a configuration warning, uses defaults when loading fails, and keeps the current in-memory values when saving fails.

**Podman machine cannot be started**

Check Podman directly:

```bash
podman machine list
podman machine start <machine-name>
podman ps
```

**Runtime command failed**

Discovery and log commands use 10 seconds, start/stop/delete operations use 15 seconds, Podman machine startup uses 30 seconds, and Oracle Database Free creation uses 60 seconds. Check the failure dialog for captured command output and compare it with the selected runtime's CLI.

The app captures runtime stdout and stderr while commands are running and uses a nonblocking final drain when a command exits or times out. This prevents a child process that inherited stdout or stderr from keeping the app stuck after the main runtime command has already completed.

If the UI appears stale or a runtime operation is hard to diagnose, enable **Debug Logging** in the main window, reproduce the issue, and inspect `~/Downloads/Oracle Free App Debug.log`.

```bash
docker ps
podman machine list
podman ps
nerdctl ps
```

**Port conflict while creating Oracle Database Free**

Another process or container is already using the configured host port. Change the host port in Configuration or stop the other process/container.

**Image pull failure**

Check the configured image name and network access. The default image is `ghcr.io/gvenzl/oracle-free`.

**Container stays in starting state**

Oracle Database Free can take a while to initialize on first startup. Check the container logs shown in the app. You can also inspect them directly:

```bash
docker logs --tail 120 oracle-free
podman logs --tail 120 oracle-free
nerdctl logs --tail 120 oracle-free
```

Use the command for the runtime you selected.
