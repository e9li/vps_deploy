defmodule Mix.Tasks.Deploy.Status do
  @shortdoc "Shows systemd status for the deployed service"

  @moduledoc """
  Prints `systemctl status` for the configured service.

      mix deploy.status
  """

  use Mix.Task

  alias Mix.Tasks.Deploy.CLI
  alias VpsDeploy.Remote

  @impl Mix.Task
  def run(args) do
    CLI.parse_deploy_args!(args)
    config = VpsDeploy.config()
    svc = VpsDeploy.shell_quote(config.service_name)
    Remote.ssh!(config, "sudo -n systemctl status #{svc} --no-pager")
  end
end
