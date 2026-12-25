defmodule VpsDeploy.Scripts.Deploy do
  @moduledoc false
  import VpsDeploy.Shell, only: [shell_quote: 1]
  alias VpsDeploy.{HealthCheck, Validation}

  @spec script(map()) :: String.t()
  def script(config) do
    render(config.app_name, config.service_name, config.deploy_dir, config.use_database, config)
  end

  def render(app, service, dir, database, opts) do
    app = Validation.name!(app, :app_name)
    service = Validation.name!(service, :service_name)
    dir = Validation.text!(dir, :deploy_dir)
    svc = shell_quote(service)
    env = shell_quote(Path.join(dir, ".env"))
    {install, assets} = asset_steps(opts[:assets], opts[:install_assets])
    module = opts[:migrate_module] || "#{Macro.camelize(app)}.Release"
    release = shell_quote("_build/prod/rel/#{app}/bin/#{app}")

    """
    set -e
    cd #{shell_quote(dir)}

    echo "Checking sudo access..."
    sudo_rc=0
    sudo -n systemctl is-active --quiet #{svc} 2>/dev/null || sudo_rc=$?
    case "$sudo_rc" in
      0|3|4) ;;
      *)
        echo "ERROR: Passwordless sudo is not configured for this user."
        echo "Run 'mix deploy.setup' to configure it."
        exit 1
        ;;
    esac

    #{if database || opts[:require_env], do: check_env(env)}
    #{if opts[:delete_mix_lock] != false, do: "echo 'Delete mix.lock...'\nrm -f mix.lock"}
    echo "Fetching dependencies..."
    mix deps.get --only prod
    #{install}
    echo "Compiling..."
    MIX_ENV=prod mix compile
    #{assets}
    echo "Creating release..."
    MIX_ENV=prod mix release --overwrite

    stopped=0
    started=0
    recover() {
      if [ "$stopped" -eq 1 ] && [ "$started" -eq 0 ]; then sudo -n systemctl start #{svc} || true; fi
    }
    trap recover EXIT

    echo "Stopping service..."
    if sudo -n systemctl is-active --quiet #{svc}; then
        sudo -n systemctl stop #{svc}
        stopped=1
    else
        case $? in 3|4) ;; *) echo "ERROR: Cannot query service state"; exit 1 ;; esac
    fi
    #{if database, do: migrate(env, release, module)}
    echo "Starting service..."
    sudo -n systemctl start #{svc}
    started=1

    #{HealthCheck.script(service, dir, opts)}
    """
  end

  defp check_env(env) do
    """
    if [ ! -f #{env} ] || [ ! -r #{env} ]; then
        echo "ERROR: .env missing or unreadable. Create it on the server before deploying."
        exit 1
    fi
    """
  end

  defp migrate(env, release, module) do
    """
    echo "Running migrations..."
    ( set -a; . #{env}; set +a; #{release} eval #{shell_quote("#{module}.migrate")} )
    """
  end

  defp asset_steps(mode, install?) do
    tools =
      case mode do
        false ->
          []

        :detect ->
          deps = Mix.Project.config()[:deps] || []

          names =
            Enum.map(deps, fn
              {name, _} -> name
              {name, _, _} -> name
              name -> name
            end)

          for tool <- [:esbuild, :tailwind], tool in names, do: tool

        _ ->
          [:esbuild, :tailwind]
      end

    install =
      for tool <- tools, install? != false, into: "" do
        """
        echo "Installing/Updating #{tool}..."
        MIX_ENV=prod mix #{tool}.install
        """
      end

    assets = if tools != [], do: "echo 'Building assets...'\nMIX_ENV=prod mix assets.deploy"
    {install, assets}
  end
end
