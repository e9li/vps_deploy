defmodule VpsDeploy.Remote do
  @moduledoc false

  def find_executable!(name) do
    System.find_executable(name) || Mix.raise("#{name} executable not found in PATH")
  end

  def run(cmd, args, opts \\ []) do
    into = Keyword.get(opts, :into, IO.stream(:stdio, :line))

    case System.cmd(cmd, args, into: into, stderr_to_stdout: true) do
      {out, 0} -> {:ok, out}
      {out, code} -> {:error, code, out}
    end
  end

  def run!(cmd, args, opts \\ []) do
    case run(cmd, args, opts) do
      {:ok, _} ->
        :ok

      {:error, code, _} ->
        if hint = Keyword.get(opts, :on_error), do: hint.()
        Mix.raise("Command `#{cmd}` failed with exit code #{code}")
    end
  end

  def ssh_args(config, remote_command) do
    VpsDeploy.ssh_connect_args(config.vps_user, config.vps_host) ++ [remote_command]
  end

  def ssh!(config, remote_command, opts \\ []) do
    run!("ssh", ssh_args(config, remote_command), opts)
  end

  def ssh_capture(config, remote_command) do
    run("ssh", ssh_args(config, remote_command), into: "")
  end

  def rsync_args(project_root, config, opts \\ []) do
    exclude_args = Enum.flat_map(config.excludes, &["--exclude", &1])
    ssh_e = "ssh -o ConnectTimeout=10 -o ServerAliveInterval=5"
    dry = if opts[:dry_run], do: ["--dry-run", "--itemize-changes"], else: []

    ["-avz", "--delete"] ++
      dry ++
      ["-e", ssh_e] ++
      exclude_args ++
      ["#{project_root}/", "#{config.vps_user}@#{config.vps_host}:#{config.deploy_dir}/"]
  end

  def rsync!(project_root, config) do
    run!("rsync", rsync_args(project_root, config))
  end

  def with_lock(config, fun) do
    ssh = find_executable!("ssh")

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
end
