defmodule Mix.Tasks.Deploy do
  @shortdoc "Deploys the application to the VPS via rsync + SSH"

  @moduledoc """
  Deploys the application to the configured VPS.

  Syncs source code via rsync, then builds and releases on the server via SSH.

  ## Usage

      mix deploy

  ## Configuration

  Run `mix deploy.init` to generate configuration, or add manually to `config/config.exs`:

      config :vps_deploy,
        app_name: "my_app",
        vps_host: "1.2.3.4"

  Environment variables `VPS_USER` and `VPS_HOST` override config values at runtime.
  """

  use Mix.Task

  @impl Mix.Task
  def run(_args) do
    config = VpsDeploy.config()
    project_root = File.cwd!()

    log_success("Deploying #{config.app_name} to #{config.vps_user}@#{config.vps_host}")

    log_step("Syncing source code to server...")
    rsync(project_root, config)
    log_success("Source synced")

    log_step("Building on server...")
    remote_build(config)

    log_success("Deployment complete!")

    Mix.shell().info([
      "\n",
      IO.ANSI.yellow(),
      "Useful commands:\n",
      IO.ANSI.reset(),
      "  Check status:  ssh #{config.vps_user}@#{config.vps_host} 'sudo systemctl status #{config.service_name}'\n",
      "  View logs:     ssh #{config.vps_user}@#{config.vps_host} 'sudo journalctl -u #{config.service_name} -f'\n",
      "  Restart:       ssh #{config.vps_user}@#{config.vps_host} 'sudo systemctl restart #{config.service_name}'"
    ])
  end

  defp rsync(project_root, config) do
    exclude_args = Enum.flat_map(config.excludes, &["--exclude", &1])

    args =
      ["-avz", "--delete"] ++
        exclude_args ++
        ["#{project_root}/", "#{config.vps_user}@#{config.vps_host}:#{config.deploy_dir}/"]

    run_cmd("rsync", args)
  end

  defp remote_build(config) do
    run_cmd("ssh", [
      "#{config.vps_user}@#{config.vps_host}",
      config.remote_script
    ])
  end

  defp run_cmd(cmd, args) do
    case System.cmd(cmd, args, into: IO.stream(:stdio, :line), stderr_to_stdout: true) do
      {_, 0} ->
        :ok

      {_, exit_code} ->
        if cmd == "ssh" do
          Mix.shell().info([
            IO.ANSI.red(),
            "\nRemote build failed. Common causes:\n",
            IO.ANSI.reset(),
            "  - Sudo password required: run 'mix deploy.setup' to fix\n",
            "  - Missing dependencies on the server\n",
            "  - Systemd service not created yet\n"
          ])
        end

        Mix.raise("Command `#{cmd}` failed with exit code #{exit_code}")
    end
  end

  defp log_step(msg) do
    Mix.shell().info([IO.ANSI.blue(), "==> ", IO.ANSI.reset(), msg])
  end

  defp log_success(msg) do
    Mix.shell().info([IO.ANSI.green(), "✓ ", msg, IO.ANSI.reset()])
  end
end
