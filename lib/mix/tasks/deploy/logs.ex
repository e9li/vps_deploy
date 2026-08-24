defmodule Mix.Tasks.Deploy.Logs do
  @shortdoc "Shows recent journalctl logs for the deployed service"

  @moduledoc """
  Prints recent logs for the configured systemd service.

      mix deploy.logs
  """

  use Mix.Task

  alias Mix.Tasks.Deploy.CLI
  alias VpsDeploy.Remote

  @impl Mix.Task
  def run(args) do
    CLI.parse_deploy_args!(args)
    config = VpsDeploy.config()
    svc = VpsDeploy.shell_quote(config.service_name)
    Remote.ssh!(config, "journalctl -u #{svc} -n 100 --no-pager")
  end
end
