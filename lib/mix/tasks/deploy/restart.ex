defmodule Mix.Tasks.Deploy.Restart do
  @shortdoc "Restarts the deployed systemd service"

  @moduledoc """
  Restarts the configured systemd service and waits until it is active.

      mix deploy.restart
  """

  use Mix.Task

  alias Mix.Tasks.Deploy.CLI

  @impl Mix.Task
  def run(args) do
    CLI.parse_deploy_args!(args)
    config = VpsDeploy.config()

    CLI.log_step("Restarting #{config.service_name}...")

    script = VpsDeploy.Scripts.Restart.script(config)
    VpsDeploy.Lock.run(config, script, fn -> :ok end)

    CLI.log_success("Restarted #{config.service_name}")
  end
end
