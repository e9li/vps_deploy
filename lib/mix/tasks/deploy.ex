defmodule Mix.Tasks.Deploy do
  @shortdoc "Deploys the application to the VPS via rsync + SSH"

  @moduledoc """
  Deploys the application to the configured VPS.

  Syncs source code via rsync, then builds and releases on the server via SSH.

  ## Usage

      mix deploy
      mix deploy --dry-run

  `--dry-run` performs a preflight without changing anything: it prints the deploy
  plan and the exact rsync command, verifies SSH connectivity, lists the files
  rsync would transfer or delete (`rsync --dry-run`), and previews the remote
  script it would run. It takes no deploy lock. Only `mix deploy` accepts this
  flag; the other deploy tasks reject it.

  ## Configuration

  Run `mix deploy.init` to generate configuration, or add manually to `config/config.exs`:

      config :vps_deploy,
        app_name: "my_app",
        vps_host: "1.2.3.4"

  Environment variables `VPS_USER` and `VPS_HOST` override config values at runtime.
  """

  use Mix.Task

  alias Mix.Tasks.Deploy.CLI
  alias VpsDeploy.Remote

  @impl Mix.Task
  def run(args) do
    opts = CLI.parse_deploy_args!(args, dry_run: :boolean)
    config = VpsDeploy.config()
    project_root = File.cwd!()

    if opts[:dry_run] do
      dry_run(project_root, config)
    else
      deploy(project_root, config)
    end
  end

  defp deploy(project_root, config) do
    CLI.log_success("Deploying #{config.app_name} to #{config.vps_user}@#{config.vps_host}")

    Remote.with_lock(config, fn ->
      CLI.log_step("Syncing source code to server...")
      Remote.rsync!(project_root, config)
      CLI.log_success("Source synced")

      CLI.log_step("Building on server...")

      Remote.ssh!(config, config.remote_script,
        on_error: fn ->
          Mix.shell().info([
            IO.ANSI.red(),
            "\nRemote build failed. Common causes:\n",
            IO.ANSI.reset(),
            "  - Sudo password required: run 'mix deploy.setup' to fix\n",
            "  - Missing dependencies on the server\n",
            "  - Systemd service not created yet\n",
            "  - Service failed to become active after start\n"
          ])
        end
      )
    end)

    CLI.log_success("Deployment complete!")

    Mix.shell().info([
      "\n",
      IO.ANSI.yellow(),
      "Useful commands:\n",
      IO.ANSI.reset(),
      "  mix deploy.status\n",
      "  mix deploy.logs\n",
      "  mix deploy.restart\n"
    ])
  end

  defp dry_run(project_root, config) do
    Mix.shell().info([IO.ANSI.yellow(), "Dry run — nothing will be changed.\n", IO.ANSI.reset()])

    print_plan(project_root, config)
    print_rsync_command(Remote.rsync_args(project_root, config))

    Remote.find_executable!("ssh")
    Remote.find_executable!("rsync")

    CLI.log_step("Checking SSH connectivity...")

    case Remote.ssh_capture(config, "true") do
      {:ok, _} ->
        CLI.log_success("SSH login works (#{config.vps_user}@#{config.vps_host})")

      {:error, code, out} ->
        CLI.log_error(
          "Cannot reach #{config.vps_user}@#{config.vps_host} (ssh exit #{code}): #{CLI.short(out)}"
        )

        Mix.raise("mix deploy --dry-run aborted: SSH connection failed")
    end

    CLI.log_step("Files that would be transferred/deleted (rsync --dry-run)...")

    rsync_ok? =
      case Remote.run("rsync", Remote.rsync_args(project_root, config, dry_run: true)) do
        {:ok, _} ->
          CLI.log_success("rsync dry-run complete")
          true

        {:error, 24, _} ->
          CLI.log_warn("Some files vanished during the scan (rsync exit 24)")
          true

        {:error, code, _} ->
          CLI.log_error(
            "rsync dry-run failed (exit #{code}). The deploy directory is created on the " <>
              "first real deploy, so this can fail on a fresh server. " <>
              "Run mix deploy.check for details."
          )

          false
      end

    print_script_preview(config)

    if rsync_ok? do
      CLI.log_success("Dry run complete — nothing was changed.")
    else
      Mix.raise("mix deploy --dry-run found problems (see above)")
    end
  end

  defp print_plan(project_root, config) do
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

    CLI.log_step("Deploy plan")

    [
      {"App", config.app_name},
      {"Service", config.service_name},
      {"Source", "#{project_root}/"},
      {"Dest", "#{config.vps_user}@#{config.vps_host}:#{config.deploy_dir}/"},
      {"Excludes", Enum.join(config.excludes, " ")},
      {"Database", database},
      {"Assets", assets_label(config)},
      {"Health check", config.health_path || "(none)"},
      {"Remote script", script_source}
    ]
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
      |> Enum.map_join(" ", fn arg ->
        if arg =~ ~r/[\s'"]/, do: VpsDeploy.shell_quote(arg), else: arg
      end)

    CLI.log_step("Rsync command")
    Mix.shell().info("  #{command}")
  end

  defp print_script_preview(config) do
    rule = String.duplicate("─", 62)

    CLI.log_step("Remote script preview (not executed)")
    Mix.shell().info(rule)

    Mix.shell().info([
      IO.ANSI.light_black(),
      String.trim_trailing(config.remote_script),
      IO.ANSI.reset()
    ])

    Mix.shell().info(rule)
  end
end
