defmodule Mix.Tasks.Deploy do
  @shortdoc "Deploys the application to the VPS via rsync + SSH"

  @moduledoc """
  Deploys the application to the configured VPS.

  Syncs source code via rsync, then builds and releases on the server via SSH.

  ## Usage

      mix deploy
      mix deploy --dry-run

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
    opts = CLI.parse_deploy_args!(args)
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
    dest = "#{config.vps_user}@#{config.vps_host}:#{config.deploy_dir}/"

    Mix.shell().info([IO.ANSI.yellow(), "Dry run — nothing will be changed.\n", IO.ANSI.reset()])
    Mix.shell().info("App:       #{config.app_name}")
    Mix.shell().info("Service:   #{config.service_name}")
    Mix.shell().info("Source:    #{project_root}/")
    Mix.shell().info("Dest:      #{dest}")
    Mix.shell().info("Excludes:  #{Enum.join(config.excludes, " ")}")
    Mix.shell().info("")
    Mix.shell().info("Remote script:")
    Mix.shell().info(config.remote_script)
  end
end
