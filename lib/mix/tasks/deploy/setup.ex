defmodule Mix.Tasks.Deploy.Setup do
  @shortdoc "Configures passwordless sudo on the VPS for deployment"

  @moduledoc """
  One-time server setup to allow passwordless sudo for systemctl commands.

  This creates a sudoers rule on the remote server so that the deploy user
  can stop, start, and restart the application service without a password prompt.

  ## Usage

      mix deploy.setup

  You will be prompted for the sudo password on the server once during setup.
  After that, `mix deploy` will work without password prompts.

  ## Options

  If the deploy user does not yet have sudo access, you can specify a different
  SSH user (e.g., root) to perform the setup:

      mix deploy.setup --ssh-user root
      mix deploy.setup --unit
      mix deploy.setup --unit --enable
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    config = VpsDeploy.config()

    {opts, _, invalid} =
      OptionParser.parse(args, strict: [ssh_user: :string, unit: :boolean, enable: :boolean])

    if invalid != [] do
      Mix.raise("Invalid option: #{inspect(invalid)}")
    end

    ssh_user = opts[:ssh_user] || prompt_ssh_user(config.vps_user)
    sudoers_file = "/etc/sudoers.d/#{config.service_name}"
    install_unit? = opts[:unit] || opts[:enable] || false
    enable? = opts[:enable] || false

    Mix.shell().info([
      "\n",
      IO.ANSI.yellow(),
      "This will configure passwordless sudo on #{config.vps_host}\n",
      IO.ANSI.reset(),
      "  Deploy user:    #{config.vps_user}\n",
      "  Service name:   #{config.service_name}\n",
      "  SSH user:       #{ssh_user}\n",
      "  Sudoers file:   #{sudoers_file}\n",
      "\n",
      "The following sudo rules will be added:\n",
      "  #{config.vps_user} can run systemctl stop/start/restart/status/is-active\n",
      "  for the #{config.service_name} service without a password.\n"
    ])

    install_unit? =
      if install_unit? do
        true
      else
        yes_default_no?(
          "Install systemd unit for #{config.service_name}? (overwrites if it exists)"
        )
      end

    enable? =
      cond do
        not install_unit? -> false
        enable? -> true
        true -> yes_default_no?("Enable the unit now (systemctl enable, will not start/restart)?")
      end

    if Mix.shell().yes?("Proceed?") do
      setup_script =
        VpsDeploy.sudoers_setup_script(config.vps_user, config.service_name, sudoers_file)

      setup_script =
        if install_unit? do
          setup_script <> "\n" <> VpsDeploy.systemd_install_script(config, enable: enable?)
        else
          setup_script
        end

      Mix.shell().info([
        IO.ANSI.blue(),
        "==> ",
        IO.ANSI.reset(),
        "Configuring sudoers on the server..."
      ])

      case run_ssh_setup(ssh_user, config.vps_host, setup_script) do
        :ok ->
          Mix.shell().info([
            IO.ANSI.green(),
            "\n✓ Passwordless sudo configured! You can now run: mix deploy",
            IO.ANSI.reset()
          ])

        {:error, exit_code} ->
          Mix.raise(
            "Setup failed (exit code #{exit_code}). " <>
              "Make sure #{ssh_user} has sudo access on #{config.vps_host}."
          )
      end
    else
      Mix.shell().info("Aborted.")
    end
  end

  defp yes_default_no?(message) do
    answer =
      Mix.shell().prompt("  #{message} [y/N]:")
      |> String.trim()
      |> String.downcase()

    answer in ["y", "yes"]
  end

  defp prompt_ssh_user(default_user) do
    input =
      Mix.shell().prompt("SSH user with sudo access [#{default_user}]:")
      |> String.trim()

    if input == "", do: default_user, else: input
  end

  defp prompt_password(prompt) do
    echo_off? = stty(["-echo"])

    try do
      IO.write(:stderr, prompt <> " ")

      case IO.gets("") do
        :eof ->
          Mix.raise("No password provided")

        line ->
          line |> to_string() |> String.trim_trailing()
      end
    after
      if echo_off?, do: stty(["echo"])
      IO.write(:stderr, "\n")
    end
  end

  defp stty(args) do
    case System.cmd("stty", args, stderr_to_stdout: true) do
      {_, 0} -> true
      _ -> false
    end
  end

  defp run_ssh_setup(ssh_user, vps_host, script) do
    password = prompt_password("[sudo] password for #{ssh_user}@#{vps_host}:")
    ssh = System.find_executable("ssh") || Mix.raise("ssh executable not found in PATH")
    sh = System.find_executable("sh") || Mix.raise("sh executable not found in PATH")
    ssh_args = VpsDeploy.ssh_connect_args(ssh_user, vps_host) ++ ["sudo -S bash -s"]

    with_secret_file(password <> "\n" <> script, fn path ->
      # stdin redirect via sh positional args so the password never hits the command line
      case System.cmd(
             sh,
             [
               "-c",
               "ssh_bin=$1; file=$2; shift 2; exec \"$ssh_bin\" \"$@\" < \"$file\"",
               "sh",
               ssh,
               path
             ] ++ ssh_args,
             into: IO.stream(:stdio, :line),
             stderr_to_stdout: true
           ) do
        {_, 0} -> :ok
        {_, status} -> {:error, status}
      end
    end)
  end

  defp with_secret_file(content, fun) do
    path =
      Path.join(
        System.tmp_dir!(),
        "vps_deploy_#{System.system_time(:nanosecond)}_#{:erlang.unique_integer([:positive])}"
      )

    {:ok, fd} = :file.open(path, [:write, :exclusive, :raw, {:mode, 0o600}])

    try do
      :ok = :file.write(fd, content)
      :ok = :file.close(fd)
      fun.(path)
    after
      :file.close(fd)
      File.rm(path)
    end
  end
end
