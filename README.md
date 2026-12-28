# VPS deploy

Simple VPS deployment for Phoenix applications via rsync + SSH.

Syncs your source code to a server, builds a release remotely, and restarts the systemd service — all with `mix deploy`.

See [CHANGELOG.md](CHANGELOG.md) for version history.

## Installation

Add `vps_deploy` to your list of dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:vps_deploy, "~> 0.2.0", only: :dev}
  ]
end
```

Then fetch:

```bash
mix deps.get
```

## Setup

Run the interactive setup to generate your configuration:

```bash
mix deploy.init
```

This will ask you for:

- **App name** — your application name (e.g. `my_app`)
- **Service name** — systemd service name (e.g. `my-app`)
- **VPS user** — SSH user on the server
- **VPS host** — server IP or domain
- **Deploy directory** — where the app lives on the server
- **Use database** — whether the app uses Ecto/database (default: yes)
- **Excludes** — files/directories to skip during rsync

The configuration is written to your `config/config.exs`.

### Upgrading to 0.2.0

**Breaking change for scripts and CI:** replace `mix deploy` with `mix deploy --force`
for unattended deployments. Plain `mix deploy` now requires a terminal, shows a
preview and asks for confirmation. Pressing Enter cancels. Piping `yes` into the
command is unsupported.

Update the version requirement in `mix.exs` as shown above. Keep your existing
configuration, systemd unit and sudoers rules. Working installations can skip
`mix deploy.setup`.

```bash
mix deps.update vps_deploy
mix deploy.check
mix deploy --dry-run
```

The update preserves custom scripts and the default `mix.lock` behavior.
If you're upgrading from 0.1.10 or earlier, review the destination checks
introduced in 0.1.11 before your first deploy.

Deployment uses `rsync --delete`. Use an absolute, dedicated application
directory with simple path components (letters, numbers, `_`, `.`, `+`, `@`, `-`).
Relative paths, traversal, home directories and shared roots such as `/var/www`
are rejected. Check paths containing symlinks before upgrading. Use actual
booleans in configuration, e.g. `false` rather than `"false"`.

## Commands

| Command | What it does |
|---|---|
| `mix deploy.init` | Write `config :vps_deploy` interactively |
| `mix deploy.setup` | Passwordless sudo for systemctl (optional systemd unit) |
| `mix deploy.check` | Preflight SSH/sudo/Elixir/`.env` (no rsync, no build) |
| `mix deploy.exclude [list]` | List active and disabled exclusions locally |
| `mix deploy.exclude add <patterns...>` | Add files, directories or patterns, or restore defaults |
| `mix deploy.exclude remove <patterns...>` | Remove exact patterns from the exclusion list |
| `mix deploy --dry-run` | Preflight over SSH: plan, exact rsync command, files that would change, remote script preview |
| `mix deploy` | Preview changes, then confirm before syncing, building and restarting |
| `mix deploy --force` | Deploy immediately, skipping the preview and confirmation |
| `mix deploy.status` | `systemctl status` |
| `mix deploy.logs` | last 100 journal lines |
| `mix deploy.restart` | `systemctl restart` and wait until active |

`--dry-run` connects to the server, takes no deployment lock and exits without
prompting or changing files. Only `mix deploy` accepts it. `--dry-run` and
`--force` cannot be combined.

## Manual Configuration

You can also add the configuration manually:

```elixir
# config/config.exs
config :vps_deploy,
  app_name: "my_app",
  service_name: "my-app",
  vps_user: "deploy",
  vps_host: "1.2.3.4",
  deploy_dir: "/home/deploy/www/my_app",
  use_database: true
```

### Options

| Option | Required | Default | Description |
|---|---|---|---|
| `app_name` | yes | — | Application name |
| `service_name` | no | `"{app_name}-app"` | Systemd service name |
| `vps_user` | no | `app_name` | SSH user |
| `vps_host` | yes | — | Server IP or hostname |
| `deploy_dir` | no | `"/home/{vps_user}/www/{app_name}"` | Remote deploy path |
| `use_database` | no | `true` | Set to `false` to skip Ecto migrations during deploy |
| `require_env` | no | `use_database` | Require `.env` even without migrations. Migrations always require it. Existing systemd units retain their own requirements. |
| `excludes` | no | see defaults below | Files/dirs to exclude from rsync |
| `extra_excludes` | no | `[]` | Append patterns to defaults or to custom `excludes` |
| `disabled_default_excludes` | no | `[]` | Remove individual defaults while keeping future additions; ignored with a custom `excludes` base |
| `remote_script` | no | Phoenix build script | Custom remote build script (never rewritten) |
| `delete_mix_lock` | no | `true` | Set `false` to keep `mix.lock` on the server |
| `assets` | no | `true` | `false` skips esbuild/tailwind/`assets.deploy`; `:detect` runs them only if those deps exist locally |
| `install_assets` | no | `true` | Set `false` to skip `esbuild.install` / `tailwind.install` (still runs `assets.deploy` unless `assets: false`) |
| `migrate_module` | no | `{App}.Release` | Module used as `eval "Module.migrate"` |
| `health_path` | no | unset | After systemd is active, `curl` this path on `127.0.0.1:$PORT` (skipped if `PORT` is missing) |
| `health_timeout` | no | `60` | Total startup check budget in seconds |
| `health_interval` | no | `2` | Seconds between failed checks |
| `health_request_timeout` | no | `5` | Maximum seconds per HTTP request, capped by remaining budget |
| `lock` | no | `:auto` | Warn if `flock` is missing; `:required` aborts, `false` disables locking |
| `lock_timeout` | no | `30` | Seconds for the SSH lock handshake; contention fails immediately |

### If SSH disconnects

`mix deploy` and `mix deploy.restart` share a lock per deployment directory.
If the SSH session holding the lock closes during rsync, the build cannot start.
If the connection drops as the remote command starts, Mix may be unable to
confirm whether the server received it. Neither task retries automatically.

If you see `Lost deploy lock` or `SSH connection lost`, reconnect and check
`mix deploy.status` and `mix deploy.logs`. Confirm the previous operation has
finished before retrying.

### Environment Variable Overrides

`VPS_USER` and `VPS_HOST` override config values at runtime:

```bash
VPS_HOST=staging.example.com mix deploy
```

### Default Excludes

```
.expert _build deps docs .git .hex .mix .env
erl_crash.dump scripts .DS_Store
priv/static/files priv/static/uploads priv/uploads
AGENTS.md
.deploy.lock .releases .vps_deploy
```

Setting `excludes` still replaces the default list. `.env`, `.deploy.lock`,
`.releases` and `.vps_deploy` are always protected. Prefer `extra_excludes: ["node_modules"]`
to retain protection for `_build` and uploaded files. Review custom exclusions
carefully: unprotected files on the server can be replaced or deleted.

## Managing deployment exclusions

Run these commands from your project root. They work locally without SSH or rsync.

```bash
mix deploy.exclude                         # same as mix deploy.exclude list
mix deploy.exclude add secrets.json
mix deploy.exclude add backups/ priv/data/ "*.sqlite3"
mix deploy.exclude add "private documents/" "/root-only.txt"
mix deploy.exclude remove secrets.json "*.sqlite3"
mix deploy.exclude remove docs             # disable a default after confirmation
mix deploy.exclude add docs                # restore that default
```

`list` groups default, custom, disabled and protected patterns. The total counts
unique active patterns. Additions and removals skip duplicates and missing
entries. Removing a default or an entry in a custom `excludes` base asks once
for confirmation. Enter cancels the whole batch.

### Files, directories and wildcards

- `backups/` matches directories named `backups` anywhere. `backups` also matches files.
- `/backups/` matches only the directory at the project root.
- Quote wildcards such as `"*.log"` so the shell passes the pattern intact.
- Use `--` before a name starting with a dash, e.g. `mix deploy.exclude add -- -local`.
- Paths can exist only on the server. Use the exact listed pattern to remove it,
  including any leading or trailing slash. Other matching patterns still apply.

### Configuration and safety

The task edits the exclusion options in `config/config.exs`. For example:

```elixir
config :vps_deploy,
  app_name: "my_app",
  vps_host: "example.com",
  extra_excludes: ["backups/", "priv/data/", "*.sqlite3"],
  disabled_default_excludes: ["docs"]
```

New patterns go into `extra_excludes`. Disabling a default keeps the rest of
the defaults, including future additions. An existing custom `excludes` list
continues to replace defaults, even when you remove its last entry.

For automatic edits, use one top-level `config :vps_deploy` block with literal
lists of strings. For computed lists, multiple blocks or conflicting environment
overrides, edit the configuration manually. `list` still shows the effective
settings for the current Mix environment.

`.env`, `.deploy.lock`, `.releases` and `.vps_deploy` are always protected.
A batch that tries to remove one fails without writing. A standalone `!`
is rejected because it clears rsync's filter list.

**Removing a pattern can expose server files to replacement or deletion.**
Review the preview carefully, especially for uploads, data and `_build`:

```bash
mix deploy.exclude add priv/data/ backups/ "*.sqlite3"
mix deploy.exclude list
mix deploy --dry-run
mix deploy
```

## Server Setup (first time)

Before your first deploy, configure passwordless sudo for systemctl commands:

```bash
mix deploy.setup
```

This SSHs into your server and creates a sudoers rule for the service. Run setup
from a terminal. SSH gives sudo control of authentication if needed. The library
does not read or store the password. With `--ssh-user root`, setup runs directly.

It will also ask whether to install a systemd unit (**default: no**, so existing servers are left alone). Force it with:

```bash
mix deploy.setup --unit
mix deploy.setup --unit --enable
mix deploy.setup --ssh-user root
```

`--enable` runs `systemctl enable` only (no start/restart).

Setup validates staged files with `visudo` and, for units, `systemd-analyze verify`.
Before the first build it substitutes `/bin/true` in the verification copy only.
If files differ, review the diff. Re-run with `--force` to back up and replace
them. This applies to both sudoers and the requested unit. Never overwrite a
custom unit without checking its settings. Each file is replaced atomically.
Generated units for `use_database: false` load `.env` if present unless you set
`require_env: true`.

### First-time server (systemd unit)

If you prefer to write the unit yourself:

```ini
# /etc/systemd/system/my-app.service
[Unit]
Description=my_app
After=network.target

[Service]
Type=simple
User=deploy
WorkingDirectory=/home/deploy/www/my_app
EnvironmentFile=/home/deploy/www/my_app/.env
ExecStart=/home/deploy/www/my_app/_build/prod/rel/my_app/bin/my_app start
ExecStop=/home/deploy/www/my_app/_build/prod/rel/my_app/bin/my_app stop
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
```

```bash
sudo systemctl daemon-reload
sudo systemctl enable my-app
```

### Existing projects

If passwordless sudo is already working, skip setup. Otherwise:

```bash
mix deps.update vps_deploy
mix deploy.setup
```

Or configure sudoers manually on the server:

```bash
sudo visudo -f /etc/sudoers.d/YOUR-SERVICE-NAME
```

Add these lines (replace `deploy` with your user and `my-app` with your service name):

```
deploy ALL=(root) NOPASSWD: /usr/bin/systemctl stop my-app
deploy ALL=(root) NOPASSWD: /usr/bin/systemctl start my-app
deploy ALL=(root) NOPASSWD: /usr/bin/systemctl restart my-app
deploy ALL=(root) NOPASSWD: /usr/bin/systemctl status my-app
deploy ALL=(root) NOPASSWD: /usr/bin/systemctl status my-app --no-pager
deploy ALL=(root) NOPASSWD: /usr/bin/systemctl is-active my-app
deploy ALL=(root) NOPASSWD: /usr/bin/systemctl is-active --quiet my-app
```

## Deploying

```bash
mix deploy
```

Review the destination and the new, modified and deleted entries. Counts include
directories and metadata changes. Deletions are highlighted. Enter `y` or `yes`
to deploy. Enter, `n` or end of input cancels. A failed preview stops the command.

For the first deployment, SSH validates the destination. If the directory is
missing, rsync previews the source against an absent local directory. The real
deployment creates the remote directory after confirmation. For existing
destinations, rsync compares the source with the server.

The preview is a snapshot. Files can change before deployment acquires the lock.
Use `mix deploy --dry-run` for a detailed preview including the remote script.
`mix deploy --force` skips preview and confirmation but retains normal destination
validation, locking, build, migration and readiness checks.

After confirmation or with `--force`, the default deployment will:

1. Open an SSH session, verify the destination and acquire the deployment lock when enabled and available.
2. Sync your source code with rsync, excluding configured paths.
3. Run the default build pipeline in the original SSH session:
   - Check passwordless sudo and, when `use_database` or `require_env` is on, that `.env` is readable
   - `rm -f mix.lock`
   - `mix deps.get --only prod`
   - `MIX_ENV=prod mix esbuild.install`
   - `MIX_ENV=prod mix tailwind.install`
   - `MIX_ENV=prod mix compile`
   - `MIX_ENV=prod mix assets.deploy`
   - `MIX_ENV=prod mix release --overwrite`
   - Stop the systemd service
   - Run migrations (skipped if `use_database: false`)
   - Start the systemd service
   - Health check (deploy **fails** if the service does not become active within about 60 seconds)

## Custom Build Script

If your project has a different build pipeline, override `remote_script`:

```elixir
config :vps_deploy,
  app_name: "my_app",
  vps_host: "1.2.3.4",
  remote_script: """
  set -e
  cd /home/deploy/www/my_app
  rm -f mix.lock
  mix deps.get --only prod
  MIX_ENV=prod mix compile
  MIX_ENV=prod mix release --overwrite
  sudo systemctl restart my-app
  """
```

## Environment Variables

Each app reads its runtime configuration from a `.env` file at its deploy
directory (e.g. `/home/deploy/www/my_app/.env`). This file is **never synced** —
it lives only on the server (`.env` is in the default rsync excludes), so secrets
stay server-side.

During deploy, the migration step loads `.env` for the duration of that single
command:

```bash
set -a; . /home/deploy/www/my_app/.env; set +a
```

This is scoped — it does not leak into your shell or other apps.

### Running multiple apps on one server

Do **not** source every app's `.env` from `~/.bashrc`. `.bashrc` runs once per
login shell, so all the files merge into one environment and any shared key
(`PHX_SERVER`, `PORT`, `SECRET_KEY_BASE`, `DATABASE_URL`, …) is overwritten by
whichever `.env` was sourced last — commands then run with the wrong app's
config.

Instead:

- **The running services** get their env from systemd. Each unit file
  (`/etc/systemd/system/<service>.service`) should have, under `[Service]`:

  ```ini
  EnvironmentFile=/home/deploy/www/my_app/.env
  ```

  This is per-service and fully isolated. Reload after edits with
  `sudo systemctl daemon-reload && sudo systemctl restart <service>`.

- **Interactive commands** should load `.env` only for one command, in a
  subshell. Add this helper to `~/.bashrc` (the function sets nothing until
  called):

  ```bash
  # usage: with-env /home/deploy/www/my_app mix ecto.migrate
  with-env() {
    local dir="$1"; shift
    ( set -a; . "$dir/.env"; set +a; cd "$dir" && "$@" )
  }
  ```

  The `( … )` subshell keeps each app's variables from clobbering another's.

## Server Prerequisites

- Elixir and Erlang installed on the server
- A systemd service configured for your app
- SSH key-based authentication
- rsync locally and remotely; `flock` (util-linux) recommended on the server
- curl for optional HTTP checks; Bash, visudo and systemd tools for setup
- Passwordless sudo for systemctl commands (run `mix deploy.setup`)
- A `.env` file when required by migrations, your service or runtime configuration

## License

Created and maintained by **Rafael Egli**. Copyright (c) 2026 **e9li GmbH**,
Switzerland. Released under the [MIT License](LICENSE.md) (stated 2026-08-23):
use it freely; it comes **as is**, without warranty. Rafael Egli and e9li GmbH
are not responsible for problems caused by using this software. Tagged
releases keep the license file they shipped with.

## Contributing

### Testing

Run `mix test --cover` locally. The suite uses temporary directories and local
stand-ins for SSH, rsync and systemd. Install ShellCheck to lint the generated
scripts during tests. Forgejo runs `.forgejo/workflows/verify.yml` on the
`elixir-node` container for pushes and pull requests. It checks real `flock`
contention, builds the docs and builds the Hex package locally. No tag or
publishing credentials are required.

Forgejo runs ShellCheck on `test/support/linux_smoke.sh`. The full deployment
smoke test is disabled because it requires a disposable VM with systemd.

### Issues

Please **open an issue** on the GitHub mirror:
<https://github.com/e9li/vps_deploy/issues>.

Pull requests are not accepted. The GitHub repo is for issues and browsing;
the canonical source is <https://git.e9li.com/e9li/vps_deploy>. See
[CONTRIBUTING.md](CONTRIBUTING.md).
