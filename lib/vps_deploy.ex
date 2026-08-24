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

  @default_excludes ~w(
    .expert _build deps docs .git .hex .mix .env
    erl_crash.dump scripts .DS_Store
    priv/static/files priv/static/uploads priv/uploads
    AGENTS.md
    .deploy.lock
  )

  # Always kept even when `excludes` is overridden, so rsync --delete cannot
  # wipe the server .env or the deploy lock file.
  @safety_excludes ~w(.env .deploy.lock)

  def config do
    app_name =
      get(:app_name) || raise "vps_deploy: :app_name is required. Run `mix deploy.init`."

    app_name = refute_control_chars!(app_name, :app_name)
    service_name = refute_control_chars!(get(:service_name) || "#{app_name}-app", :service_name)

    vps_user =
      (System.get_env("VPS_USER") || get(:vps_user) || app_name)
      |> refute_control_chars!(:vps_user)
      |> refute_leading_dash!(:vps_user)

    vps_host =
      case System.get_env("VPS_HOST") || get(:vps_host) do
        nil ->
          raise "vps_deploy: :vps_host is required. Run `mix deploy.init`."

        host ->
          host
          |> refute_control_chars!(:vps_host)
          |> refute_leading_dash!(:vps_host)
      end

    deploy_dir =
      refute_control_chars!(get(:deploy_dir) || "/home/#{vps_user}/www/#{app_name}", :deploy_dir)

    excludes = merge_excludes(get(:excludes) || @default_excludes)
    use_database = get(:use_database) != false
    delete_mix_lock = get(:delete_mix_lock) != false
    assets = assets_setting()
    install_assets = get(:install_assets) != false
    migrate_module = get(:migrate_module) || "#{Macro.camelize(app_name)}.Release"
    health_path = health_path_setting()
    release_strategy = get(:release_strategy) || :overwrite

    script_opts = [
      delete_mix_lock: delete_mix_lock,
      assets: assets,
      install_assets: install_assets,
      migrate_module: migrate_module,
      health_path: health_path
    ]

    remote_script =
      get(:remote_script) ||
        default_remote_script(app_name, service_name, deploy_dir, use_database, script_opts)

    %{
      app_name: app_name,
      service_name: service_name,
      vps_user: vps_user,
      vps_host: vps_host,
      deploy_dir: deploy_dir,
      excludes: excludes,
      use_database: use_database,
      delete_mix_lock: delete_mix_lock,
      assets: assets,
      install_assets: install_assets,
      migrate_module: migrate_module,
      health_path: health_path,
      release_strategy: release_strategy,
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
    user = refute_control_chars!(user, :vps_user)
    host = refute_control_chars!(host, :vps_host)
    refute_leading_dash!(user, :vps_user)
    refute_leading_dash!(host, :vps_host)

    [
      "-o",
      "ConnectTimeout=10",
      "-o",
      "ServerAliveInterval=5",
      "#{user}@#{host}"
    ]
  end

  def lock_command(deploy_dir) do
    dir = shell_quote(refute_control_chars!(deploy_dir, :deploy_dir))
    lock = shell_quote(Path.join(deploy_dir, ".deploy.lock"))

    """
    mkdir -p #{dir} || exit 1
    if command -v flock >/dev/null 2>&1; then
      flock -n #{lock} sh -c 'echo LOCKED; exec cat >/dev/null'
    else
      echo NOFLOCK
      exec cat >/dev/null
    fi
    """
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
    app_name = refute_control_chars!(app_name, :app_name)
    service_name = refute_control_chars!(service_name, :service_name)
    deploy_dir = refute_control_chars!(deploy_dir, :deploy_dir)

    delete_mix_lock = Keyword.get(opts, :delete_mix_lock, true)
    assets = Keyword.get(opts, :assets, true)
    install_assets = Keyword.get(opts, :install_assets, true)

    migrate_module =
      Keyword.get(opts, :migrate_module) || "#{Macro.camelize(app_name)}.Release"

    health_path = Keyword.get(opts, :health_path)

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
      if use_database do
        """
        if [ ! -f #{q_env} ]; then
            echo "ERROR: #{q_env} not found. Create it on the server before deploying."
            exit 1
        fi
        """
      else
        ""
      end

    http_health = http_health_block(health_path, q_env)

    """
    set -e
    set -o pipefail 2>/dev/null || true
    cd #{q_dir}

    echo "Checking sudo access..."
    set +e
    sudo -n systemctl is-active --quiet #{q_svc} 2>/dev/null
    sudo_rc=$?
    set -e
    if [ "$sudo_rc" -eq 1 ]; then
        echo "ERROR: Passwordless sudo is not configured for this user."
        echo "Run 'mix deploy.setup' to configure it."
        exit 1
    fi

    #{env_check}#{mix_lock_block}echo "Fetching dependencies..."
    mix deps.get --only prod

    #{assets_block}echo "Compiling..."
    MIX_ENV=prod mix compile
    #{assets_deploy_block(assets)}
    echo "Creating release..."
    MIX_ENV=prod mix release --overwrite

    stopped=0
    started=0
    trap 'if [ "$stopped" -eq 1 ] && [ "$started" -eq 0 ]; then sudo -n systemctl start #{q_svc} || true; fi' EXIT

    echo "Stopping service..."
    if sudo -n systemctl is-active --quiet #{q_svc}; then
        sudo -n systemctl stop #{q_svc}
        stopped=1
    fi
    #{migrate_block}
    echo "Starting service..."
    sudo -n systemctl start #{q_svc}
    started=1

    echo "Checking service..."
    n=0
    while [ "$n" -lt 30 ]; do
        if sudo -n systemctl is-active --quiet #{q_svc}; then
            echo "Service is running!"
            #{http_health}exit 0
        fi
        n=$((n + 1))
        sleep 2
    done

    echo "ERROR: Service failed to start"
    sudo -n systemctl status #{q_svc} --no-pager || true
    exit 1
    """
  end

  def systemd_unit(config) when is_map(config) do
    app = config.app_name
    user = config.vps_user
    dir = config.deploy_dir
    bin = "#{dir}/_build/prod/rel/#{app}/bin/#{app}"

    """
    [Unit]
    Description=#{app}
    After=network.target

    [Service]
    Type=simple
    User=#{user}
    WorkingDirectory=#{dir}
    EnvironmentFile=#{dir}/.env
    ExecStart=#{bin} start
    ExecStop=#{bin} stop
    Restart=on-failure
    RestartSec=5

    [Install]
    WantedBy=multi-user.target
    """
  end

  def systemd_install_script(config, opts \\ []) do
    unit_path = "/etc/systemd/system/#{config.service_name}.service"
    q_path = shell_quote(unit_path)
    enable? = Keyword.get(opts, :enable, false)

    enable_block =
      if enable? do
        """
        echo "Enabling #{config.service_name}..."
        systemctl enable #{shell_quote(config.service_name)}
        """
      else
        """
        echo "Unit installed. Enable later with: systemctl enable #{config.service_name}"
        """
      end

    unit_body = String.trim_trailing(systemd_unit(config))

    """
    echo "Installing systemd unit at #{unit_path}..."
    TEMP_UNIT=$(mktemp)
    cat > "$TEMP_UNIT" << 'VPS_DEPLOY_UNIT'
    """ <>
      unit_body <>
      "\nVPS_DEPLOY_UNIT\n" <>
      """
      cp "$TEMP_UNIT" #{q_path}
      chmod 0644 #{q_path}
      rm -f "$TEMP_UNIT"
      systemctl daemon-reload
      #{enable_block}
      """
  end

  def sudoers_setup_script(deploy_user, service_name, sudoers_file \\ nil) do
    deploy_user = refute_control_chars!(deploy_user, :vps_user)
    service_name = refute_sudoers_glob!(refute_control_chars!(service_name, :service_name))
    sudoers_file = sudoers_file || "/etc/sudoers.d/#{service_name}"
    sudoers_file = refute_control_chars!(sudoers_file, :sudoers_file)

    q_sudoers = shell_quote(sudoers_file)
    q_user = shell_quote(deploy_user)

    rules =
      [
        "stop",
        "start",
        "restart",
        "status",
        "status #{service_name} --no-pager",
        "is-active",
        "is-active --quiet"
      ]
      |> Enum.map(fn cmd ->
        if String.contains?(cmd, service_name) do
          "#{deploy_user} ALL=(root) NOPASSWD: SYSTEMCTL_PATH #{cmd}"
        else
          "#{deploy_user} ALL=(root) NOPASSWD: SYSTEMCTL_PATH #{cmd} #{service_name}"
        end
      end)

    quoted_rules = Enum.map_join(rules, " ", &shell_quote/1)

    """
    #!/bin/bash
    set -e

    SYSTEMCTL_PATH=$(command -v systemctl || which systemctl)
    echo "Found systemctl at: $SYSTEMCTL_PATH"

    TEMP_FILE=$(mktemp)
    trap 'rm -f "$TEMP_FILE"' EXIT
    printf '%s\\n' #{quoted_rules} | sed "s|SYSTEMCTL_PATH|$SYSTEMCTL_PATH|g" > "$TEMP_FILE"

    echo "Generated sudoers rules:"
    cat "$TEMP_FILE"
    echo ""

    echo "Validating sudoers syntax..."
    if visudo -cf "$TEMP_FILE"; then
        cp "$TEMP_FILE" #{q_sudoers}
        chmod 0440 #{q_sudoers}
        echo "Sudoers file installed at #{q_sudoers}"
    else
        echo "ERROR: Invalid sudoers syntax, aborting"
        exit 1
    fi

    echo "Done! Passwordless sudo configured for #{q_user}."
    """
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
        refute_control_chars!(path, :health_path)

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

  defp http_health_block(path, q_env) when is_binary(path) and path != "" do
    path = if String.starts_with?(path, "/"), do: path, else: "/" <> path

    """
            echo "HTTP health check (#{path})..."
            if [ ! -f #{q_env} ]; then
                echo "Warning: .env not found, skipping HTTP health check"
            else
                PORT=$(set -a; . #{q_env}; set +a; printf '%s' "$PORT")
                if [ -z "$PORT" ]; then
                    echo "Warning: PORT not set in .env, skipping HTTP health check"
                else
                    curl -fsS --max-time 5 "http://127.0.0.1:${PORT}#{path}" >/dev/null
                fi
            fi
    """
  end

  defp http_health_block(_, _), do: ""

  defp refute_control_chars!(value, field) do
    value = to_string(value)

    if value == "" or String.contains?(value, ["\n", "\r", "\0"]) do
      raise "vps_deploy: :#{field} is invalid"
    end

    value
  end

  defp refute_leading_dash!(value, field) do
    if String.starts_with?(value, "-") do
      raise "vps_deploy: :#{field} must not start with '-'"
    end

    value
  end

  defp refute_sudoers_glob!(service_name) do
    if String.contains?(service_name, ["*", "?", "[", "]"]) do
      raise "vps_deploy: :service_name cannot contain sudoers glob characters: #{inspect(service_name)}"
    end

    service_name
  end
end
