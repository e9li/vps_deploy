# Changelog

All notable changes to this project are grouped by day.

## 0.2.0 — 2026-12-28

- **Breaking change:** `mix deploy` now previews changes and asks for confirmation in a terminal. Update scripts and CI to use `mix deploy --force` to skip the preview and prompt. Existing deployment safety checks still run.
- Added a summary of new, modified and deleted entries, with highlighted deletions. `mix deploy --dry-run` remains preview-only. A failed or incomplete scan aborts the preview. First deployments can preview a missing destination without creating it.
- Added `mix deploy.exclude [list]`, `add` and `remove` for local configuration edits. Manage files, folders and wildcard patterns in batches. Disable and restore individual defaults with `disabled_default_excludes` while retaining future defaults.
- Protected exclusions cannot be removed. A standalone `!` is rejected because it resets rsync filters.

## 0.1.13 — 2026-12-27

- Fixed a race in `mix deploy` and `mix deploy.restart`: if SSH closes its input just as Mix sends the start command, Mix now reports `Lost deploy lock` instead of crashing with `:epipe`. Neither task retries automatically.
- Added a regression test that closes SSH input while keeping the connection open for output.
- Upgrading from 0.1.12 requires no configuration changes or server setup.

## 0.1.12 — 2026-12-25

- Split configuration, shell quoting, transfer arguments and generated scripts into focused modules. Preserved the public `VpsDeploy` helpers and configuration map.
- Added executable tests for the Mix tasks, lock protocol, HTTP retries, migration failures and setup file replacement. Forgejo CI runs ShellCheck and coverage tests, then builds the docs and Hex package on Elixir 1.20/OTP 29.
- `deploy.check` warns about unknown settings and distinguishes missing units from inactive services.
- Upgrade: no new configuration or server changes. When updating from 0.1.9, review the 0.1.11 destination and setup safeguards below.

## 0.1.11 — 2026-12-25

- Setup leaves password handling to SSH/sudo. It stages and validates files, shows differences and requires `--force` to replace changed files with backups.
- Fixed sudoers rules for short or dotted service names. New database-free units support optional `.env`; `require_env: true` keeps it mandatory.
- `extra_excludes` extends existing patterns. Protect `.releases` and `.vps_deploy` and warn when custom exclusions omit `_build`.
- Upgrade: no setup required for working installations. Check paths and option types with `mix deploy.check`; unsafe destinations, unsupported characters and invalid types now fail early.

## 0.1.10 — 2026-12-25

- Deploy and restart share a remote lock and retry HTTP readiness within a configurable deadline.
- `deploy.check` now checks tools, permissions, storage and service state in one SSH session.
- Reject unsupported CLI arguments consistently and avoid claiming default steps for custom scripts.
- Upgrade: existing applications need no setup or config changes. Install util-linux `flock` for locking; `lock: :required` makes it mandatory.

## 2026-08-26

### Changed

- Version 0.1.9
- `mix deploy --dry-run` is now a real preflight instead of a script dump: structured deploy plan, the exact rsync command, an SSH connectivity check, the files rsync would transfer/delete (`rsync --dry-run --itemize-changes`), and the remote script as a delimited, dimmed preview. Exits nonzero when the server is unreachable or the rsync probe fails; takes no deploy lock and changes nothing.

### Fixed

- `--dry-run` was silently accepted and ignored by `mix deploy.check`, `deploy.status`, `deploy.logs`, and `deploy.restart` — `mix deploy.restart --dry-run` actually restarted the service. These tasks now reject the flag with an error.

### Removed

- Dead `release_strategy` config key: it was read into the config and returned, but nothing ever acted on it (never documented; releases always use `mix release --overwrite`).

## 2026-08-24

### Added

- `mix deploy.check`, `mix deploy.status`, `mix deploy.logs`, `mix deploy.restart`
- `mix deploy --dry-run`
- Optional systemd unit install via `mix deploy.setup` (`--unit`, `--enable`; prompt defaults to no)
- Opt-in config: `delete_mix_lock`, `assets` (`true` / `false` / `:detect`), `install_assets`, `migrate_module`, `health_path`

### Changed

- Version 0.1.8
- Shared SSH helper for Mix tasks; default `mix deploy` pipeline is unchanged

## 2026-08-23

### Added

- Changelog
- MIT `LICENSE.md` (e9li GmbH) and `CONTRIBUTING.md`
- ExDoc (`mix docs`) for Hex publication
- ExUnit coverage for config, remote script, sudoers rendering, and exclude merging
- Optional remote deploy lock (`flock` when installed on the server; no-op otherwise so existing hosts keep working)
- SSH `ConnectTimeout` / `ServerAliveInterval` on deploy and setup
- `.deploy.lock` rsync exclude

### Fixed

- Deploy reported success when the systemd service never became active (now waits up to ~60s, then fails)
- `mix deploy.init` printed “configuration written” even when it skipped an existing config block
- Sudo check grepped for the English word “password” (locale-fragile); now uses `sudo -n` exit codes
- `systemctl stop … || true` ignored real stop failures; inactive units are still skipped so first-start deploys work
- Remote script interpolated `app_name` / `service_name` / `deploy_dir` unquoted
- `mix deploy.setup` ran `scp`/`ssh` through a shell string and a predictable `/tmp/vps_deploy_setup.sh` path
- Setup used `sudo -S bash -s` with temporary input and attempted to hide terminal echo. See 0.1.11 for its replacement.
- Overridden `excludes` could omit `.env`, so `rsync --delete` could wipe the server env file
- Failed migrate after stop left the service down with no restart attempt

### Changed

- Version 0.1.7
- `.env` is sourced in a subshell around migrations only (same values, no leak into later commands)

## 2026-06-21

### Fixed

- Environment variables leaking between apps when several applications share the same server

## 2026-05-18

### Added

- `esbuild.install` during the remote build

### Changed

- Version bump

## 2026-03-17

### Changed

- Git dependency URL

## 2026-03-11

### Added

- `mix deploy.setup` and sudoers installation for passwordless `systemctl`
- Optional database / Ecto migrations (`use_database` yes/no)

### Fixed

- SSH errors during deploy
- Sudo prompting mid-deploy
- Password prompt echoing in the terminal

## 2026-03-10

### Changed

- Gitignore
- Remote build deletes `mix.lock` before `mix deps.get` (kept for compatibility with existing projects)

## 2026-02-11

### Added

- Initial `mix deploy` / `mix deploy.init` for Phoenix apps over rsync + SSH

### Fixed

- `:stdin` handling
- Dumping all environment variables during deploy
