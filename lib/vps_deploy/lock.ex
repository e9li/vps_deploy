defmodule VpsDeploy.Lock do
  @moduledoc false
  alias VpsDeploy.Remote
  import VpsDeploy.Shell, only: [shell_quote: 1]

  # Keep the build inside the lock holder's SSH session. A dropped connection
  # during rsync cannot authorize a build in a separate, now unlocked session.
  def command(dir, mode, script) do
    lock = shell_quote(Path.join(dir, ".deploy.lock"))

    worker = """
    echo "$1"
    IFS= read -r action && [ "$action" = RUN ] || exit 1
    echo VPS_DEPLOY_RUNNING
    exec "${SHELL:-/bin/sh}" -c "$2" </dev/null
    """

    unlocked = "exec sh -c #{shell_quote(worker)} sh NOFLOCK \"$script\""

    acquire =
      case mode do
        false ->
          unlocked

        _ ->
          fallback =
            if mode == :required, do: "echo 'flock required but missing'; exit 69", else: unlocked

          """
          if command -v flock >/dev/null 2>&1; then
            exec flock -n -E 75 -o #{lock} sh -c #{shell_quote(worker)} sh LOCKED "$script"
          else
            #{fallback}
          fi
          """
      end

    VpsDeploy.Validation.destination_probe(dir) <>
      "mkdir -p #{shell_quote(dir)} || exit 1\nscript=#{shell_quote(script)}\n" <> acquire
  end

  def run(config, script, before_run) do
    mode = Map.get(config, :lock, :auto)
    args = ["-T" | Remote.ssh_args(config, command(config.deploy_dir, mode, script))]

    port =
      Port.open(
        {:spawn_executable, Remote.find_executable!("ssh")},
        [:binary, :exit_status, :hide, :stderr_to_stdout, args: args]
      )

    timeout = Map.get(config, :lock_timeout, 30) * 1000
    ref = Port.monitor(port)

    try do
      deadline = System.monotonic_time(:millisecond) + timeout

      case await_lock(port, "", deadline) do
        "NOFLOCK" when mode == :required ->
          Mix.raise("Deployment lock required")

        "NOFLOCK" when mode == :auto ->
          Mix.shell().info("Warning: flock unavailable; proceeding without a deployment lock")

        _ ->
          :ok
      end

      result = before_run.()
      authorize(port)
      confirm_start(port, ref, "", timeout)
      result
    after
      send(port, {self(), :close})
      Port.demonitor(ref, [:flush])
    end
  end

  defp await_lock(port, acc, deadline) do
    timeout = max(0, deadline - System.monotonic_time(:millisecond))

    receive do
      {^port, {:data, data}} ->
        output = acc <> data

        case Regex.run(~r/^(LOCKED|NOFLOCK)\r?\n/m, output) do
          [_, marker] -> marker
          nil -> await_lock(port, output, deadline)
        end

      {^port, {:exit_status, 75}} ->
        Mix.raise("Another deploy is in progress")

      {^port, {:exit_status, code}} ->
        Mix.raise("Could not acquire deploy lock (exit #{code}): #{String.trim(acc)}")
    after
      timeout -> Mix.raise("Timed out waiting for deploy lock")
    end
  end

  defp authorize(port) do
    # A broken pipe can signal :epipe asynchronously, even after command/2
    # returns. Monitor the port instead of letting that exit kill the caller.
    Process.unlink(port)
    Port.command(port, "RUN\n")
  rescue
    ArgumentError -> Mix.raise("Lost deploy lock during preparation; remote script not started")
  end

  defp confirm_start(port, ref, buffer, timeout) do
    receive do
      {^port, {:data, data}} ->
        case String.split(buffer <> data, "VPS_DEPLOY_RUNNING\n", parts: 2) do
          [pending] ->
            confirm_start(port, ref, pending, timeout)

          [_, rest] ->
            IO.binwrite(:stdio, rest)
            stream(port, ref)
        end

      {^port, {:exit_status, code}} ->
        Mix.raise("Lost deploy lock (exit #{code}); verify service state before retrying")

      {:DOWN, ^ref, :port, ^port, reason} ->
        Mix.raise("Lost deploy lock (#{inspect(reason)}); verify service state before retrying")
    after
      timeout ->
        Mix.raise("No response from the lock holder; verify service state before retrying")
    end
  end

  defp stream(port, ref) do
    receive do
      {^port, {:data, data}} ->
        IO.binwrite(:stdio, data)
        stream(port, ref)

      {:DOWN, ^ref, :port, ^port, reason} ->
        Mix.raise(
          "SSH connection lost (#{inspect(reason)}). Check service state before retrying."
        )

      {^port, {:exit_status, 0}} ->
        :ok

      {^port, {:exit_status, 255}} ->
        Mix.raise("SSH connection lost. Check service state before retrying.")

      {^port, {:exit_status, code}} ->
        Mix.raise(
          "Remote command failed (exit #{code}). Check mix deploy.status and mix deploy.logs"
        )
    end
  end
end
