defmodule VpsDeploy.Scripts.Restart do
  @moduledoc false

  @spec script(map()) :: String.t()
  def script(config) do
    """
    set -e
    sudo -n systemctl restart #{VpsDeploy.Shell.shell_quote(config.service_name)}
    #{VpsDeploy.HealthCheck.script(config.service_name, config.deploy_dir, config)}
    """
  end
end
