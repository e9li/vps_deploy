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
    dir = VpsDeploy.Validation.dir!(config.deploy_dir)

    host =
      if String.contains?(config.vps_host, ":"), do: "[#{config.vps_host}]", else: config.vps_host

    exclude_args = Enum.flat_map(config.excludes, &["--exclude", &1])
    ssh_e = "ssh -o ConnectTimeout=10 -o ServerAliveInterval=5"
    dry = if opts[:dry_run], do: ["--dry-run", "--itemize-changes"], else: []

    ["-avz", "--delete"] ++
      dry ++
      ["-e", ssh_e] ++
      exclude_args ++
      ["#{project_root}/", "#{config.vps_user}@#{host}:#{dir}/"]
  end

  def rsync!(project_root, config) do
    run!("rsync", rsync_args(project_root, config))
  end

  def with_lock(config, fun) do
    VpsDeploy.Lock.run(config, ":", fun)
  end
end
