defmodule Mix.Tasks.Deploy.Setup do
  @shortdoc "Configures passwordless sudo on the VPS for deployment"

  @moduledoc """
  One-time server setup to allow passwordless sudo for systemctl commands.

  This creates a sudoers rule on the remote server so that the deploy user
  can stop, start, and restart the application service without a password prompt.

  ## Usage

      mix deploy.setup

  SSH provides a terminal for sudo to prompt directly if authentication is required.
  After that, `mix deploy` will work without password prompts.

  ## Options

  If the deploy user does not yet have sudo access, you can specify a different
  SSH user (e.g., root) to perform the setup:

      mix deploy.setup --ssh-user root
      mix deploy.setup --unit
      mix deploy.setup --unit --enable
      mix deploy.setup --unit --force
  """

  use Mix.Task
  alias Mix.Tasks.Deploy.CLI

  @impl Mix.Task
  def run(args) do
    opts =
      CLI.parse_deploy_args!(args,
        ssh_user: :string,
        unit: :boolean,
        enable: :boolean,
        force: :boolean
      )

    config = VpsDeploy.config()
    ssh_user = opts[:ssh_user] || prompt_ssh_user(config.vps_user)
    sudoers_file = VpsDeploy.Sudoers.path(config.service_name)
    install_unit? = opts[:unit] || opts[:enable] || false
    enable? = opts[:enable] || false

    Mix.shell().info([
      "\n",
      "This will configure passwordless sudo on #{config.vps_host}\n",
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
        yes_default_no?("Install systemd unit for #{config.service_name}?")
      end

    enable? =
      cond do
        not install_unit? -> false
        enable? -> true
        true -> yes_default_no?("Enable the unit now (systemctl enable, will not start/restart)?")
      end

    if opts[:force],
      do: CLI.log_warn("Existing files will be backed up and replaced if different.")

    if Mix.shell().yes?("Proceed?") do
      setup_script =
        VpsDeploy.Scripts.Setup.script(config,
          unit: install_unit?,
          enable: enable?,
          force: opts[:force]
        )

      CLI.log_step("Configuring sudoers on the server...")

      case run_ssh_setup(ssh_user, config.vps_host, setup_script) do
        :ok ->
          CLI.log_success("Passwordless sudo configured! You can now run: mix deploy")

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

  defp run_ssh_setup(ssh_user, vps_host, script) do
    ssh = VpsDeploy.Remote.find_executable!("ssh")
    args = VpsDeploy.Scripts.Setup.ssh_args(ssh_user, vps_host, script)
    # Keep the terminal's standard descriptors attached directly to OpenSSH.
    port = Port.open({:spawn_executable, ssh}, [:nouse_stdio, :exit_status, args: args])

    receive do
      {^port, {:exit_status, 0}} -> :ok
      {^port, {:exit_status, status}} -> {:error, status}
    end
  end
end
