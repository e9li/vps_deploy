defmodule Mix.Tasks.Deploy.Setup do
  @shortdoc "Configures passwordless sudo on the VPS for deployment"

  @moduledoc """
  One-time server setup to allow passwordless sudo for systemctl commands.

  This creates a sudoers rule on the remote server so that the deploy user
  can stop, start, and restart the application service without a password prompt.

  ## Usage

      mix deploy.setup

  The setup script is uploaded to the server, then you are given an SSH command
  to run in your terminal. Sudo will prompt for the password securely.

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
      remote_tmp = "/tmp/vps_deploy_setup.sh"

      # Upload the setup script to the server
      Mix.shell().info([
        IO.ANSI.blue(), "==> ", IO.ANSI.reset(),
        "Uploading setup script to #{config.vps_host}..."
      ])

      tmp = Path.join(System.tmp_dir!(), "vps_deploy_setup_#{System.unique_integer([:positive])}.sh")
      File.write!(tmp, setup_script)
      scp_exit = Mix.shell().cmd("scp #{tmp} #{ssh_user}@#{vps_host(config)}:#{remote_tmp}")
      File.rm!(tmp)

      if scp_exit != 0 do
        Mix.raise("Failed to upload setup script. Check your SSH connection.")
      end

      # Ask the user to run the command themselves — sudo handles password securely
      ssh_cmd = "ssh -t #{ssh_user}@#{vps_host(config)} 'sudo bash #{remote_tmp} && rm -f #{remote_tmp}'"

      Mix.shell().info([
        "\n",
        IO.ANSI.yellow(),
        "Run this command in your terminal:\n\n",
        IO.ANSI.reset(),
        "  #{ssh_cmd}\n\n"
      ])

      Mix.shell().prompt("Press Enter when done:")

      Mix.shell().info([
        IO.ANSI.green(),
        "✓ Setup complete! You can now run: mix deploy",
        IO.ANSI.reset()
      ])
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

  defp vps_host(config), do: config.vps_host
end
