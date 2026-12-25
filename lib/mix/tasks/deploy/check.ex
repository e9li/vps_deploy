defmodule Mix.Tasks.Deploy.Check do
  @shortdoc "Preflight checks for VPS deploy (no rsync or build)"
  @moduledoc """
  Checks deployment prerequisites in one read-only SSH session.
  Missing first-install directories and units are reported separately.
  """
  use Mix.Task
  alias Mix.Tasks.Deploy.CLI
  alias VpsDeploy.Remote

  @impl Mix.Task
  def run(args) do
    CLI.parse_deploy_args!(args)
    config = VpsDeploy.config()
    CLI.log_step("Checking #{config.vps_user}@#{config.vps_host}...")

    for key <- VpsDeploy.Config.unknown_options() do
      CLI.log_warn("Unrecognized :vps_deploy option #{inspect(key)} (ignored)")
    end

    for name <- ["ssh", "rsync"] do
      Remote.find_executable!(name)
      CLI.log_success("Local #{name} found")
    end

    case Remote.ssh_capture(config, probe(config)) do
      {:ok, out} ->
        Mix.shell().info(String.trim(out))

      {:error, 255, out} ->
        Mix.raise("SSH failed: #{CLI.short(out)}")

      {:error, code, out} ->
        Mix.shell().info(String.trim(out))
        Mix.raise("mix deploy.check failed (exit #{code})")
    end
  end

  @doc false
  def probe(config) do
    dir = VpsDeploy.shell_quote(config.deploy_dir)
    svc = VpsDeploy.shell_quote(config.service_name)
    tools = if config.health_path, do: "rsync erl elixir mix curl", else: "rsync erl elixir mix"

    """
    errors=0
    warnings=0
    problem() { echo "ERROR: $*"; errors=$((errors+1)); }
    warn() { echo "Warning: $*"; warnings=$((warnings+1)); }
    echo "SSH login works"
    #{VpsDeploy.Validation.destination_probe(config.deploy_dir)}
    for tool in #{tools}; do
      if command -v "$tool" >/dev/null 2>&1; then echo "$tool found"; else problem "$tool not found in PATH"; fi
    done
    if command -v elixir >/dev/null 2>&1; then elixir -v || problem "Cannot run elixir"; fi
    if ! command -v flock >/dev/null 2>&1; then
      #{case config.lock do
      :auto -> "warn 'flock missing; deployments will be unlocked'"
      :required -> "problem 'flock required but missing'"
      false -> ":"
    end}
    fi
    dir=#{dir}
    if [ -d "$dir" ]; then
      [ -w "$dir" ] && [ -x "$dir" ] || problem "Cannot write to $dir"
    elif [ -e "$dir" ]; then
      problem "$dir is not a directory"
    else
      warn "Directory will be created on first deploy: $dir"
    fi
    parent=$dir
    while [ ! -d "$parent" ] && [ "$parent" != / ]; do parent=$(dirname "$parent") || exit 1; done
    [ -w "$parent" ] && [ -x "$parent" ] || problem "Cannot deploy under $parent"
    free=$(df -Pk "$parent" | awk 'NR==2 {print $4}')
    if [ -n "$free" ]; then
      echo "Disk space: $free KiB free"
      [ "$free" -ge 524288 ] || warn "Less than 512 MiB free"
    fi
    bin="$dir"/#{VpsDeploy.shell_quote("_build/prod/rel/#{config.app_name}/bin/#{config.app_name}")}
    if [ -x "$bin" ]; then echo "Installed release: $bin"; fi
    #{if config.require_env, do: "[ -f \"$dir/.env\" ] && [ -r \"$dir/.env\" ] || problem 'Missing or unreadable .env'"}
    sudo -n systemctl is-active --quiet #{svc} 2>/dev/null
    case $? in
      0) echo "Service active" ;;
      3) state=$(systemctl is-active #{svc} 2>/dev/null)
         load=$(systemctl show -p LoadState --value #{svc} 2>/dev/null)
         if [ "$load" = not-found ]; then
           warn "Service not installed; run mix deploy.setup --unit"
         else
           warn "Service state: ${state:-inactive}"
         fi ;;
      4) warn "Service not installed; run mix deploy.setup --unit" ;;
      *) problem "Cannot query service via passwordless sudo; check mix deploy.setup" ;;
    esac
    echo "Checks complete: $warnings warning(s), $errors error(s)"
    [ "$errors" -eq 0 ]
    """
  end
end
