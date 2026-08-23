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

    with_remote_lock(config, fn ->
      log_step("Syncing source code to server...")
      rsync(project_root, config)
      log_success("Source synced")

      log_step("Building on server...")
      remote_build(config)
    end)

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

    ssh_e =
      "ssh -o ConnectTimeout=10 -o ServerAliveInterval=5"

    args =
      ["-avz", "--delete", "-e", ssh_e] ++
        exclude_args ++
        ["#{project_root}/", "#{config.vps_user}@#{config.vps_host}:#{config.deploy_dir}/"]

    run_cmd("rsync", args)
  end

  defp remote_build(config) do
    run_cmd(
      "ssh",
      VpsDeploy.ssh_connect_args(config.vps_user, config.vps_host) ++ [config.remote_script]
    )
  end

  defp with_remote_lock(config, fun) do
    ssh = System.find_executable("ssh") || Mix.raise("ssh executable not found in PATH")

    args =
      VpsDeploy.ssh_connect_args(config.vps_user, config.vps_host) ++
        [VpsDeploy.lock_command(config.deploy_dir)]

    port =
      Port.open({:spawn_executable, ssh}, [
        :binary,
        :exit_status,
        :hide,
        :stderr_to_stdout,
        args: args
      ])

    case await_lock(port, "") do
      :ok ->
        try do
          fun.()
        after
          send(port, {self(), :close})
          drain_port(port)
        end

      {:error, :busy} ->
        Mix.raise("Another deploy is in progress on #{config.vps_host} (#{config.deploy_dir})")

      {:error, {:exit, status, output}} ->
        Mix.raise("Could not acquire deploy lock (exit #{status}): #{String.trim(output)}")

      {:error, :timeout} ->
        Mix.raise("Timed out waiting for deploy lock on #{config.vps_host}")
    end
  end

  defp await_lock(port, acc) do
    receive do
      {^port, {:data, data}} ->
        acc = acc <> data

        cond do
          String.contains?(acc, "LOCKED") -> :ok
          String.contains?(acc, "NOFLOCK") -> :ok
          true -> await_lock(port, acc)
        end

      {^port, {:exit_status, status}} ->
        cond do
          String.contains?(acc, "LOCKED") or String.contains?(acc, "NOFLOCK") ->
            :ok

          status == 1 ->
            {:error, :busy}

          true ->
            {:error, {:exit, status, acc}}
        end
    after
      30_000 ->
        send(port, {self(), :close})
        {:error, :timeout}
    end
  end

  defp drain_port(port) do
    receive do
      {^port, {:exit_status, _}} -> :ok
      {^port, {:data, _}} -> drain_port(port)
    after
      5_000 -> :ok
    end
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
            "  - Systemd service not created yet\n",
            "  - Service failed to become active after start\n"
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
