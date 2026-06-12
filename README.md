# Oracle Free App

Oracle Free App is a macOS app for running Oracle Database Free in a local container. It detects supported container runtimes, creates and manages one Oracle Database Free container, and shows the connection details needed to use the database.

## Requirements

- macOS 14 or newer
- Swift 6.1 or newer for local development
- One supported container runtime:
  - Docker, using the `docker` CLI
  - Podman, using the `podman` CLI
  - Rancher Desktop, using `rdctl` for detection and `nerdctl` for container commands

Podman machine management is only used for Podman. Docker and Rancher Desktop go directly to the Oracle Database Free lifecycle view.

The app resolves runtime commands by checking common macOS install locations, macOS path configuration files, and then the launch environment's `PATH`. This keeps packaged/Finder launches from depending solely on a terminal shell configuration. Runtime commands wait until the underlying Docker, Podman, or Rancher Desktop command exits or reaches an operation-specific timeout; failed and timed-out commands show a dialog with the command output.

For hard-to-reproduce runtime issues, enable **Debug Logging** in the main window. It is available even before a runtime is detected. When enabled, the app writes an extensive runtime flow log to `~/Downloads/Oracle Free App Debug.log`, including detection decisions, resolved executable paths, command lines, stdout/stderr, decoded machine/container state, stale async result guards, and app lifecycle events. Password environment assignments are redacted in the log.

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
./script/build_and_run.sh --telemetry
./script/build_and_run.sh --debug
./script/build_and_run.sh --package
```

The `--package` mode creates a disk image at `dist/Oracle Free App-<version>.dmg`, where `<version>` comes from the repository root `VERSION` file. Packaging requires the Python `dmgbuild` module. If your Python environment blocks direct package installation, install `dmgbuild` in a virtual environment and make that environment active before running `--package`. The assembled `.app` inside the DMG is ad hoc signed so its bundle resources validate correctly, but it is not Developer ID signed, notarized, or ready for Gatekeeper distribution.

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

Configuration changes are persisted in a JSON file under the user's Application Support folder and are reloaded on the next app start.

Extra environment variable keys are uppercased before they are passed to the runtime. `ORACLE_PASSWORD` and `ORACLE_PWD` are reserved for the password field, so user-provided extra variables with either name are ignored when the container command is built.

If the volume name is empty, the app does not pass a `--volume` option to the runtime. When deleting Oracle Database Free and a volume is configured, the delete dialog lets you choose whether to preserve that volume or delete it alongside the container.

## Connection Details

Once the container is ready, the app displays selectable connection details:

- Host: `localhost`
- Port: configured host port, default `1521`
- Service: `FREEPDB1`
- Username: `system`
- Password: configured password, default `OracleFree123`
- Connection string: `system/OracleFree123@localhost:1521/FREEPDB1`

The password is shown in clear text because it is local container configuration needed for connecting to the database.

## Runtime Behavior

On launch, the app detects installed runtimes. If multiple runtimes are available, it asks you to choose Docker, Podman, or Rancher Desktop. After a runtime is selected, the main window shows the active runtime and offers a **Change** button when more than one runtime is available.

Runtime detection records the resolved executable paths and reuses those paths for later container commands. Current lookup locations include Docker.app, Rancher Desktop.app, `~/.rd/bin`, the Podman pkg installer path `/opt/podman/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, standard system binary directories, `/etc/paths`, `/etc/paths.d`, and finally the launch environment's `PATH`.

For Podman, the app loads available Podman machines. A single running default machine is selected automatically. Otherwise, the app shows the machine list or a start button for a stopped machine. While a stopped Podman machine is starting, the start button is disabled until the command completes, fails, or times out.

The app checks the container health status and only marks Oracle Database Free as ready once the runtime reports a healthy container. While the container is starting or after failures, the app can show recent container logs. Runtime command failures and timeouts are also shown in a dialog with the command output so the user can decide the next recovery step.

If a runtime command reaches its timeout after writing standard output and no standard error, the app passes that output to the normal runtime operation instead of discarding it. This keeps delayed process exits from hiding otherwise usable command results. Commands that write standard error or no output still surface the timeout.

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

The packaging job runs on `macos-15` with read-only repository permissions. The optional release publishing job runs separately with write permission only when `publish_release` is enabled.

## Troubleshooting

**No supported container runtime found**

Install Docker, Podman, or Rancher Desktop. The app checks common macOS install locations, including the Podman pkg installer path `/opt/podman/bin`, reads `/etc/paths` and `/etc/paths.d`, and then falls back to `PATH`; if you installed a runtime somewhere custom, add its CLI to one of those path configuration files or symlink it into a common location such as `/opt/homebrew/bin` or `/usr/local/bin`.

**Rancher Desktop is not offered**

The app requires both `rdctl` and `nerdctl` to be available. Rancher Desktop must be installed and configured so its command line tools are available in Rancher Desktop.app, `~/.rd/bin`, or another location the app can resolve.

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

Runtime commands for Docker, Podman, and Rancher Desktop wait until the selected runtime command completes, fails, or reaches its operation-specific timeout. Discovery and log commands use 10 seconds, start/stop/delete operations use 15 seconds, Podman machine startup uses 30 seconds, and Oracle Database Free creation uses 60 seconds. If a command times out after writing standard output and no standard error, the app passes that output to the normal operation. If a command fails or times out without usable output, the app shows the command output in a dialog. Use that output with the selected runtime's own CLI to decide the next recovery step:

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
