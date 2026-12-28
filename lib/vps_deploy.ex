defmodule VpsDeploy do
  @moduledoc """
  Deploy Phoenix applications using rsync, SSH and systemd.

  Configure the application in `config/config.exs` or use `mix deploy.init`:

      config :vps_deploy,
        app_name: "my_app",
        service_name: "my-app",
        vps_user: "deploy",
        vps_host: "1.2.3.4",
        deploy_dir: "/home/deploy/www/my_app"

  `VPS_USER` and `VPS_HOST` override the corresponding options at runtime.
  Manage exclusions locally with `mix deploy.exclude`, `mix deploy.exclude add`
  and `mix deploy.exclude remove`. `mix deploy` previews changes and asks for
  confirmation. Use `mix deploy --dry-run` for a detailed preview only or
  `mix deploy --force` for unattended deployments.
  """
  alias VpsDeploy.{Config, Lock, Remote, Rsync, Shell, Sudoers, Systemd, Validation}
  alias VpsDeploy.Scripts.{Deploy, Setup}

  @doc "Resolve and validate application configuration, including the remote script."
  @spec config() :: map()
  def config do
    settings = Config.load()
    Map.put(settings, :remote_script, settings.remote_script || Deploy.script(settings))
  end

  @doc "Default rsync patterns before custom exclusions."
  @spec default_excludes() :: [String.t()]
  defdelegate default_excludes(), to: Rsync

  @doc "Patterns retained even when a project replaces the default list."
  @spec safety_excludes() :: [String.t()]
  defdelegate safety_excludes(), to: Rsync

  @doc "Add mandatory protections and remove duplicate patterns."
  @spec merge_excludes(list() | nil) :: [String.t()]
  defdelegate merge_excludes(list), to: Rsync

  @doc "Quote one literal argument for a POSIX shell."
  @spec shell_quote(String.t()) :: String.t()
  defdelegate shell_quote(value), to: Shell

  @doc "Build SSH options and destination without invoking a local shell."
  @spec ssh_connect_args(String.t(), String.t()) :: [String.t()]
  defdelegate ssh_connect_args(user, host), to: Remote

  @doc "Render a lock holder for the specified application directory."
  @spec lock_command(String.t()) :: String.t()
  def lock_command(dir), do: Lock.command(Validation.dir!(dir), :auto, ":")

  @doc "Append the initializer's config block unless configuration already exists."
  @spec overlay_config_source(String.t(), String.t()) :: :skipped | {:ok, String.t()}
  defdelegate overlay_config_source(existing, block), to: Config

  @doc "Render the classic build, migration and service restart script."
  @spec default_remote_script(String.t(), String.t(), String.t(), boolean(), keyword()) ::
          String.t()
  def default_remote_script(app, service, dir, database \\ true, opts \\ []) do
    Deploy.render(app, service, dir, database, opts)
  end

  @doc "Generate the systemd unit for an application."
  @spec systemd_unit(map()) :: String.t()
  defdelegate systemd_unit(config), to: Systemd, as: :unit

  @doc "Render the validated unit installation, optionally enabling the service."
  @spec systemd_install_script(map(), keyword()) :: String.t()
  def systemd_install_script(config, opts \\ []) do
    Setup.render([Systemd.install(config, opts)], opts)
  end

  @doc "Render a sudoers installation scoped to one service."
  @spec sudoers_setup_script(String.t(), String.t(), String.t() | nil) :: String.t()
  def sudoers_setup_script(user, service, file \\ nil) do
    Setup.render([Sudoers.install(user, service, file)], [])
  end
end
