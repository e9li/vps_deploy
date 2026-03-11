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
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    config = VpsDeploy.config()
    {opts, _, _} = OptionParser.parse(args, strict: [ssh_user: :string])
    ssh_user = opts[:ssh_user] || prompt_ssh_user(config.vps_user)

    Mix.shell().info([
      "\n",
      IO.ANSI.yellow(),
      "This will configure passwordless sudo on #{config.vps_host}\n",
      IO.ANSI.reset(),
      "  Deploy user:    #{config.vps_user}\n",
      "  Service name:   #{config.service_name}\n",
      "  SSH user:       #{ssh_user}\n",
      "  Sudoers file:   /etc/sudoers.d/#{config.service_name}\n",
      "\n",
      "The following sudo rules will be added:\n",
      "  #{config.vps_user} can run systemctl stop/start/restart/status/is-active\n",
      "  for the #{config.service_name} service without a password.\n"
    ])

    if Mix.shell().yes?("Proceed?") do
      setup_script = VpsDeploy.sudoers_setup_script(config.vps_user, config.service_name)

      Mix.shell().info([
        IO.ANSI.blue(),
        "==> ",
        IO.ANSI.reset(),
        "Uploading setup script..."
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

  defp prompt_ssh_user(default_user) do
    input =
      Mix.shell().prompt("SSH user with sudo access [#{default_user}]:")
      |> String.trim()

    if input == "", do: default_user, else: input
  end

  defp prompt_password(prompt) do
    pid = spawn_link(fn -> password_loop(prompt) end)
    ref = make_ref()
    password = IO.gets("#{prompt} ")
    send(pid, {:done, self(), ref})
    receive do: ({:done, ^pid, ^ref} -> :ok)
    String.trim(password)
  end

  defp password_loop(prompt) do
    receive do
      {:done, parent, ref} ->
        send(parent, {:done, self(), ref})
        IO.write(:standard_error, "\e[2K\r")
    after
      1 ->
        IO.write(:standard_error, "\e[2K\r#{prompt} ")
        password_loop(prompt)
    end
  end

  defp run_ssh_setup(ssh_user, vps_host, script) do
    # SCP the setup script to the server
    tmp =
      Path.join(System.tmp_dir!(), "vps_deploy_setup_#{System.unique_integer([:positive])}.sh")

    remote_tmp = "/tmp/vps_deploy_setup.sh"
    File.write!(tmp, script)

    scp_exit = Mix.shell().cmd("scp #{tmp} #{ssh_user}@#{vps_host}:#{remote_tmp}")
    File.rm!(tmp)

    if scp_exit != 0 do
      {:error, scp_exit}
    else
      # Prompt for sudo password (hidden input), then pipe it via sudo -S
      password = prompt_password("[sudo] password for #{ssh_user}@#{vps_host}:")

      # Write password to a temp file (keeps it out of command line args / ps output)
      pass_file =
        Path.join(System.tmp_dir!(), ".vps_deploy_pass_#{System.unique_integer([:positive])}")

      File.write!(pass_file, password <> "\n")
      File.chmod!(pass_file, 0o600)

      ssh_exit =
        Mix.shell().cmd(
          "cat #{pass_file} | ssh #{ssh_user}@#{vps_host} " <>
            "'sudo -S bash #{remote_tmp} 2>&1; EXIT=$?; rm -f #{remote_tmp}; exit $EXIT'"
        )

      File.rm!(pass_file)

      if ssh_exit == 0, do: :ok, else: {:error, ssh_exit}
    end
  end
end
