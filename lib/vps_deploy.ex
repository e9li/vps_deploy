defmodule VpsDeploy do
  @moduledoc """
  Simple VPS deployment for Phoenix applications via rsync + SSH.

  ## Configuration

  Add to your `config/config.exs`:

      config :vps_deploy,
        app_name: "my_app",
        service_name: "my-app",
        vps_user: "deploy",
        vps_host: "1.2.3.4",
        deploy_dir: "/home/deploy/www/my_app",
        excludes: ~w(.git _build deps .env),
        use_database: true, # set to false to skip Ecto migrations
        remote_script: "..." # optional, overrides the default Phoenix build script

  Environment variables `VPS_USER` and `VPS_HOST` override config values at runtime.
  """

  alias VpsDeploy.Validation
  @default_excludes ~w(
    .expert _build deps docs .git .hex .mix .env
    erl_crash.dump scripts .DS_Store
    priv/static/files priv/static/uploads priv/uploads
    AGENTS.md
    .deploy.lock .releases .vps_deploy
  )

  # Always kept even when `excludes` is overridden, so rsync --delete cannot
  # wipe the server .env or the deploy lock file.
  @safety_excludes ~w(.env .deploy.lock .releases .vps_deploy)

  def config do
    app_name =
      get(:app_name) || raise "vps_deploy: :app_name is required. Run `mix deploy.init`."

    app_name = Validation.name!(app_name, :app_name)
    service_name = Validation.name!(get(:service_name) || "#{app_name}-app", :service_name)

    vps_user =
      (System.get_env("VPS_USER") || get(:vps_user) || app_name)
      |> Validation.name!(:vps_user)

    vps_host =
      case System.get_env("VPS_HOST") || get(:vps_host) do
        nil ->
          raise "vps_deploy: :vps_host is required. Run `mix deploy.init`."

        host ->
          Validation.name!(host, :vps_host)
      end

    deploy_dir =
      Validation.dir!(get(:deploy_dir) || "/home/#{vps_user}/www/#{app_name}")

    excludes =
      Validation.patterns!(
        Application.get_env(:vps_deploy, :excludes, @default_excludes),
        :excludes
      )

    extra =
      Validation.patterns!(Application.get_env(:vps_deploy, :extra_excludes, []), :extra_excludes)

    excludes = merge_excludes(excludes ++ extra)
    use_database = Validation.boolean!(get(:use_database), :use_database, true)

    require_env =
      Validation.boolean!(get(:require_env), :require_env, use_database) or use_database

    delete_mix_lock = Validation.boolean!(get(:delete_mix_lock), :delete_mix_lock, true)
    assets = assets_setting()
    install_assets = Validation.boolean!(get(:install_assets), :install_assets, true)
    migrate_module = get(:migrate_module) || "#{Macro.camelize(app_name)}.Release"
    if get(:migrate_module), do: Validation.name!(migrate_module, :migrate_module)
    health_path = health_path_setting()
    health_timeout = seconds(:health_timeout, 60)
    health_interval = seconds(:health_interval, 2)
    health_request_timeout = seconds(:health_request_timeout, 5)
    lock_timeout = seconds(:lock_timeout, 30)

    lock =
      case get(:lock) do
        nil -> :auto
        mode when mode in [:auto, :required, false] -> mode
        _ -> raise "vps_deploy: :lock must be :auto, :required or false"
      end

    script_opts = [
      require_env: require_env,
      delete_mix_lock: delete_mix_lock,
      assets: assets,
      install_assets: install_assets,
      migrate_module: migrate_module,
      health_path: health_path,
      health_timeout: health_timeout,
      health_interval: health_interval,
      health_request_timeout: health_request_timeout
    ]

    remote_script =
      Validation.script!(get(:remote_script)) ||
        default_remote_script(app_name, service_name, deploy_dir, use_database, script_opts)

    %{
      app_name: app_name,
      service_name: service_name,
      vps_user: vps_user,
      vps_host: vps_host,
      deploy_dir: deploy_dir,
      excludes: excludes,
      use_database: use_database,
      require_env: require_env,
      delete_mix_lock: delete_mix_lock,
      assets: assets,
      install_assets: install_assets,
      migrate_module: migrate_module,
      health_path: health_path,
      health_timeout: health_timeout,
      health_interval: health_interval,
      health_request_timeout: health_request_timeout,
      lock: lock,
      lock_timeout: lock_timeout,
      remote_script: remote_script
    }
  end

  def default_excludes, do: @default_excludes

  def safety_excludes, do: @safety_excludes

  def merge_excludes(nil), do: merge_excludes(@default_excludes)

  def merge_excludes(list) when is_list(list) do
    Enum.uniq(@safety_excludes ++ Enum.map(list, &to_string/1))
  end

  def shell_quote(value) when is_binary(value) do
    "'" <> String.replace(value, "'", "'\"'\"'") <> "'"
  end

  def ssh_connect_args(user, host) do
    user = Validation.name!(user, :vps_user)
    host = Validation.name!(host, :vps_host)

    [
      "-o",
      "ConnectTimeout=10",
      "-o",
      "ServerAliveInterval=5",
      "#{user}@#{host}"
    ]
  end

  def lock_command(deploy_dir) do
    VpsDeploy.Lock.command(Validation.dir!(deploy_dir), :auto, ":")
  end

  def overlay_config_source(existing, block) when is_binary(existing) and is_binary(block) do
    if String.contains?(existing, "config :vps_deploy") do
      :skipped
    else
      {:ok, String.trim_trailing(existing) <> "\n\n" <> block <> "\n"}
    end
  end

  def default_remote_script(app_name, service_name, deploy_dir, use_database \\ true) do
    default_remote_script(app_name, service_name, deploy_dir, use_database, [])
  end

  def default_remote_script(app_name, service_name, deploy_dir, use_database, opts)
      when is_list(opts) do
    app_name = Validation.name!(app_name, :app_name)
    service_name = Validation.name!(service_name, :service_name)
    deploy_dir = Validation.text!(deploy_dir, :deploy_dir)

    delete_mix_lock = Keyword.get(opts, :delete_mix_lock, true)
    assets = Keyword.get(opts, :assets, true)
    install_assets = Keyword.get(opts, :install_assets, true)

    migrate_module =
      Keyword.get(opts, :migrate_module) || "#{Macro.camelize(app_name)}.Release"

    q_dir = shell_quote(deploy_dir)
    q_svc = shell_quote(service_name)
    q_env = shell_quote(Path.join(deploy_dir, ".env"))
    q_release = shell_quote("_build/prod/rel/#{app_name}/bin/#{app_name}")
    q_migrate = shell_quote("#{migrate_module}.migrate")

    mix_lock_block =
      if delete_mix_lock do
        """
        echo "Delete mix.lock..."
        rm -f mix.lock

        """
      else
        ""
      end

    assets_block = assets_script_block(assets, install_assets)

    migrate_block =
      if use_database do
        """

        echo "Running migrations..."
        ( set -a; . #{q_env}; set +a; #{q_release} eval #{q_migrate} )
        """
      else
        ""
      end

    env_check =
      if use_database || opts[:require_env] do
        """
        if [ ! -f #{q_env} ] || [ ! -r #{q_env} ]; then
            echo "ERROR: .env missing or unreadable. Create it on the server before deploying."
            exit 1
        fi
        """
      else
        ""
      end

    """
    set -e
    cd #{q_dir}

    echo "Checking sudo access..."
    set +e
    sudo -n systemctl is-active --quiet #{q_svc} 2>/dev/null
    sudo_rc=$?
    set -e
    case "$sudo_rc" in
      0|3|4) ;;
      *)
        echo "ERROR: Passwordless sudo is not configured for this user."
        echo "Run 'mix deploy.setup' to configure it."
        exit 1
        ;;
    esac

    #{env_check}#{mix_lock_block}echo "Fetching dependencies..."
    mix deps.get --only prod

    #{assets_block}echo "Compiling..."
    MIX_ENV=prod mix compile
    #{assets_deploy_block(assets)}
    echo "Creating release..."
    MIX_ENV=prod mix release --overwrite

    stopped=0
    started=0
    recover() {
      if [ "$stopped" -eq 1 ] && [ "$started" -eq 0 ]; then sudo -n systemctl start #{q_svc} || true; fi
    }
    trap recover EXIT

    echo "Stopping service..."
    if sudo -n systemctl is-active --quiet #{q_svc}; then
        sudo -n systemctl stop #{q_svc}
        stopped=1
    else
        case $? in 3|4) ;; *) echo "ERROR: Cannot query service state"; exit 1 ;; esac
    fi
    #{migrate_block}
    echo "Starting service..."
    sudo -n systemctl start #{q_svc}
    started=1

    #{VpsDeploy.HealthCheck.script(service_name, deploy_dir, opts)}
    """
  end

  defdelegate systemd_unit(config), to: VpsDeploy.Systemd, as: :unit

  def systemd_install_script(config, opts \\ []) do
    VpsDeploy.Scripts.Setup.render([VpsDeploy.Systemd.install(config, opts)], opts)
  end

  def sudoers_setup_script(deploy_user, service_name, sudoers_file \\ nil) do
    VpsDeploy.Scripts.Setup.render(
      [VpsDeploy.Sudoers.install(deploy_user, service_name, sudoers_file)],
      []
    )
  end

  defp get(key) do
    Application.get_env(:vps_deploy, key)
  end

  defp assets_setting do
    case get(:assets) do
      nil -> true
      true -> true
      false -> false
      :detect -> :detect
      other -> raise "vps_deploy: :assets must be true, false, or :detect, got: #{inspect(other)}"
    end
  end

  defp health_path_setting do
    case get(:health_path) do
      nil ->
        nil

      path when is_binary(path) ->
        if path =~ ~r/\s|:\/\//, do: raise("vps_deploy: :health_path must be a local HTTP path")
        Validation.text!(path, :health_path)

      other ->
        raise "vps_deploy: :health_path must be a string or nil, got: #{inspect(other)}"
    end
  end

  defp assets_script_block(false, _), do: ""
  defp assets_script_block(_, false), do: ""

  defp assets_script_block(true, true) do
    """
    echo "Installing/Updating esbuild..."
    MIX_ENV=prod mix esbuild.install

    echo "Installing/Updating Tailwind CLI..."
    MIX_ENV=prod mix tailwind.install

    """
  end

  defp assets_script_block(:detect, true) do
    names = local_dep_names()

    esbuild =
      if :esbuild in names do
        """
        echo "Installing/Updating esbuild..."
        MIX_ENV=prod mix esbuild.install

        """
      else
        ""
      end

    tailwind =
      if :tailwind in names do
        """
        echo "Installing/Updating Tailwind CLI..."
        MIX_ENV=prod mix tailwind.install

        """
      else
        ""
      end

    esbuild <> tailwind
  end

  defp assets_deploy_block(false), do: ""

  defp assets_deploy_block(true) do
    """

    echo "Building assets..."
    MIX_ENV=prod mix assets.deploy

    """
  end

  defp assets_deploy_block(:detect) do
    names = local_dep_names()

    if :esbuild in names or :tailwind in names do
      assets_deploy_block(true)
    else
      ""
    end
  end

  defp local_dep_names do
    (Mix.Project.config()[:deps] || [])
    |> Enum.map(fn
      dep when is_atom(dep) -> dep
      {name, _} -> name
      {name, _, _} -> name
      _ -> nil
    end)
    |> Enum.reject(&is_nil/1)
  end

  defp seconds(key, default) do
    case get(key) do
      nil -> default
      n when is_integer(n) and n > 0 and n <= 86_400 -> n
      _ -> raise "vps_deploy: :#{key} must be an integer from 1 to 86400 seconds"
    end
  end
end
