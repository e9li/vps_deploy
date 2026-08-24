defmodule Mix.Tasks.Deploy.Restart do
  @shortdoc "Restarts the deployed systemd service"

  @moduledoc """
  Restarts the configured systemd service and waits until it is active.

      mix deploy.restart
  """

  use Mix.Task

  alias Mix.Tasks.Deploy.CLI
  alias VpsDeploy.Remote

  @impl Mix.Task
  def run(args) do
    CLI.parse_deploy_args!(args)
    config = VpsDeploy.config()
    svc = VpsDeploy.shell_quote(config.service_name)

    CLI.log_step("Restarting #{config.service_name}...")

    Remote.ssh!(config, """
    set -e
    sudo -n systemctl restart #{svc}
    n=0
    while [ "$n" -lt 30 ]; do
      if sudo -n systemctl is-active --quiet #{svc}; then
        echo "Service is running!"
        exit 0
      fi
      n=$((n + 1))
      sleep 2
    done
    echo "ERROR: Service failed to become active"
    sudo -n systemctl status #{svc} --no-pager || true
    exit 1
    """)

    CLI.log_success("Restarted #{config.service_name}")
  end
end
