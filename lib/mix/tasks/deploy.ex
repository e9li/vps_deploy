defmodule Mix.Tasks.Deploy do
  @shortdoc "Previews changes and asks before deploying to the VPS"

  @moduledoc """
  Deploys the application to the configured VPS.

  Syncs source code via rsync, then builds and releases on the server via SSH.

  ## Usage

      mix deploy
      mix deploy --dry-run
      mix deploy --force

  By default, review the file changes and confirm with `y` or `yes`. Enter
  cancels. A terminal is required. Use `--force` for unattended deployments:
  it skips the preview and prompt, keeping the normal deployment checks and lock.
  A preview is a snapshot; files may change before the lock is acquired.

  `--dry-run` performs a preflight without changing anything: it prints the deploy
  plan and the exact rsync command, verifies SSH connectivity, lists the files
  rsync would transfer or delete (`rsync --dry-run`), and previews the remote
  script it would run. It takes no deploy lock. Only `mix deploy` accepts this
  flag; the other deploy tasks reject it.

  ## Lost deployment lock

  The build starts in the SSH session that acquired the lock before rsync.
  If Mix reports `Lost deploy lock`, it will not start another session to
  retry the build. Check `mix deploy.status` and `mix deploy.logs` before
  retrying, since the server may have received the start command.

  ## Configuration

  Run `mix deploy.init` to generate configuration, or add manually to `config/config.exs`:

      config :vps_deploy,
        app_name: "my_app",
        vps_host: "1.2.3.4"

  Environment variables `VPS_USER` and `VPS_HOST` override config values at runtime.
  """

  use Mix.Task

  alias Mix.Tasks.Deploy.CLI
  alias VpsDeploy.{Preview, Remote}

  @impl Mix.Task
  def run(args) do
    opts = CLI.parse_deploy_args!(args, dry_run: :boolean, force: :boolean)

    if opts[:dry_run] && opts[:force],
      do: Mix.raise("--dry-run and --force cannot be used together")

    unless opts[:force] || opts[:dry_run] || interactive?() do
      Mix.raise(
        "Interactive confirmation is required. Use mix deploy --force for automation or mix deploy --dry-run to preview changes."
      )
    end

    config = VpsDeploy.config()
    project_root = File.cwd!()

    unless "_build" in config.excludes do
      CLI.log_warn(
        "Exclusions omit _build. rsync --delete may replace the live release. Run mix deploy.exclude add _build."
      )
    end

    cond do
      opts[:force] -> deploy(project_root, config)
      opts[:dry_run] -> preview(project_root, config, true)
      true -> preview_and_confirm(project_root, config)
    end
  end

  defp interactive? do
    case :io.getopts() do
      opts when is_list(opts) ->
        # Older OTP releases only report terminal geometry.
        Keyword.get_lazy(opts, :stdin, fn -> match?({:ok, _}, :io.columns()) end)

      _ ->
        false
    end
  end

  @doc false
  def preview_and_confirm(project_root, config) do
    preview(project_root, config, false)

    if CLI.confirm?("Proceed with deployment?") do
      deploy(project_root, config)
    else
      Mix.shell().info("Deployment cancelled. Nothing was changed.")
    end
  end

  defp deploy(project_root, config) do
    CLI.log_success("Deploying #{config.app_name} to #{config.vps_user}@#{config.vps_host}")

    VpsDeploy.Lock.run(config, config.remote_script, fn ->
      CLI.log_step("Syncing source code to server...")
      Remote.rsync!(project_root, config)
      CLI.log_success("Source synced")

      CLI.log_step("Building on server...")
    end)

    CLI.log_success("Deployment complete!")

    Mix.shell().info(
      IO.ANSI.format([
        "\n",
        :yellow,
        "Useful commands:\n",
        :reset,
        "  mix deploy.status\n",
        "  mix deploy.logs\n",
        "  mix deploy.restart\n"
      ])
    )
  end

  defp preview(project_root, config, detailed?) do
    if detailed?, do: CLI.log_warn("Dry run — nothing will be changed.")
    print_plan(project_root, config, detailed?)
    if detailed?, do: print_rsync_command(Remote.rsync_args(project_root, config))

    CLI.log_step("Checking SSH connectivity and destination...")

    destination = Preview.destination!(config)
    CLI.log_success("SSH login works (#{config.vps_user}@#{config.vps_host})")

    if destination == :missing do
      CLI.log_step("First deployment detected")

      Mix.shell().info(
        "  The deployment directory will be created during deployment. Previewing against an empty directory."
      )
    end

    CLI.log_step("Files that would be transferred/deleted (rsync --dry-run)...")

    changes = Preview.scan!(project_root, config, destination)
    print_changes(changes)

    if detailed? do
      print_script_preview(config)
      CLI.log_success("Dry run complete — nothing was changed.")
    end
  end

  defp print_changes(changes) do
    Enum.each(Map.get(changes, :details, []), &Mix.shell().info(&1))
    groups = [new: {"New", "+"}, modified: {"Modified", "~"}, deleted: {"Deleted", "-"}]

    for {key, {label, sign}} <- groups, paths = Map.get(changes, key, []), paths != [] do
      Mix.shell().info("\n  #{label} (#{length(paths)})")

      for path <- paths do
        color = if key == :deleted, do: :red, else: :default_color
        Mix.shell().info(IO.ANSI.format([color, "    #{sign} #{path}", :reset]))
      end
    end

    CLI.log_step("Deployment summary")

    for {key, {label, _}} <- groups do
      Mix.shell().info("  #{label}: #{length(Map.get(changes, key, []))}")
    end

    if deleted = changes[:deleted] do
      count = if length(deleted) == 1, do: "1 entry", else: "#{length(deleted)} entries"

      Mix.shell().info(
        IO.ANSI.format([
          :red,
          "! WARNING: #{count} would be deleted on the VPS.",
          :reset
        ])
      )
    end
  end

  defp print_plan(project_root, config, detailed?) do
    database =
      if config.use_database do
        "yes — migrations via #{config.migrate_module}.migrate"
      else
        "no (migrations skipped)"
      end

    script_source =
      if Application.get_env(:vps_deploy, :remote_script) do
        "custom (from config)"
      else
        "default"
      end

    CLI.log_step(if detailed?, do: "Deploy plan", else: "Deployment preview")

    steps =
      if script_source == "default" do
        [
          {"Database", database},
          {"Assets", assets_label(config)},
          {"Health check", config.health_path || "(none)"}
        ]
      else
        []
      end

    ([
       {"App", config.app_name},
       {"Service", config.service_name},
       {"Source", "#{project_root}/"},
       {"Dest", "#{config.vps_user}@#{config.vps_host}:#{config.deploy_dir}/"},
       {"Excludes",
        if(detailed?, do: Enum.join(config.excludes, " "), else: length(config.excludes))},
       {"Remote script", script_source}
     ] ++ steps)
    |> Enum.each(fn {label, value} ->
      Mix.shell().info("  #{String.pad_trailing(label <> ":", 15)}#{value}")
    end)
  end

  defp assets_label(%{assets: false}), do: "skipped"
  defp assets_label(%{assets: :detect}), do: "auto-detect (esbuild/tailwind if in deps)"

  defp assets_label(%{assets: true, install_assets: false}),
    do: "assets.deploy (no esbuild/tailwind install)"

  defp assets_label(_config), do: "esbuild/tailwind install + assets.deploy"

  defp print_rsync_command(args) do
    command =
      ["rsync" | args]
      |> Enum.map_join(" ", &VpsDeploy.Shell.display_arg/1)

    CLI.log_step("Rsync command")
    Mix.shell().info("  #{command}")
  end

  defp print_script_preview(config) do
    rule = String.duplicate("─", 62)

    CLI.log_step("Remote script preview (not executed)")
    Mix.shell().info(rule)

    Mix.shell().info(
      IO.ANSI.format([
        :light_black,
        String.trim_trailing(config.remote_script),
        :reset
      ])
    )

    Mix.shell().info(rule)
  end
end
