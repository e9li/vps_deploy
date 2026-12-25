defmodule VpsDeploy.Remote do
  @moduledoc false
  alias VpsDeploy.{Rsync, Validation}

  def ssh_options, do: ["-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=5"]

  def ssh_connect_args(user, host) do
    user = Validation.name!(user, :vps_user)
    host = Validation.name!(host, :vps_host)
    ssh_options() ++ ["#{user}@#{host}"]
  end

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
    ssh_connect_args(config.vps_user, config.vps_host) ++ [remote_command]
  end

  def ssh!(config, remote_command, opts \\ []) do
    run!("ssh", ssh_args(config, remote_command), opts)
  end

  def ssh_capture(config, remote_command) do
    run("ssh", ssh_args(config, remote_command), into: "")
  end

  defdelegate rsync_args(project_root, config, opts \\ []), to: Rsync, as: :args
  defdelegate rsync!(project_root, config), to: Rsync, as: :sync!

  def with_lock(config, fun) do
    VpsDeploy.Lock.run(config, ":", fun)
  end
end
