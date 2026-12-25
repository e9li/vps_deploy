defmodule VpsDeploy.Systemd do
  @moduledoc false
  alias VpsDeploy.Validation

  def unit(config) do
    app = Validation.name!(config.app_name, :app_name)
    user = Validation.name!(config.vps_user, :vps_user)
    dir = Validation.dir!(config.deploy_dir)
    bin = "#{dir}/_build/prod/rel/#{app}/bin/#{app}"

    optional =
      if Map.get(config, :require_env, Map.get(config, :use_database, true)), do: "", else: "-"

    """
    [Unit]
    Description=#{app}
    After=network.target

    [Service]
    Type=simple
    User=#{user}
    WorkingDirectory=#{dir}
    EnvironmentFile=#{optional}#{dir}/.env
    ExecStart=#{bin} start
    ExecStop=#{bin} stop
    Restart=on-failure
    RestartSec=5

    [Install]
    WantedBy=multi-user.target
    """
  end

  def install(config, opts) do
    service = Validation.name!(config.service_name, :service_name)
    filename = if String.ends_with?(service, ".service"), do: service, else: service <> ".service"

    prepare = """
    cat > "$candidate" <<'VPS_DEPLOY_UNIT'
    #{String.trim_trailing(unit(config))}
    VPS_DEPLOY_UNIT
    chmod 0644 "$candidate"
    # On first install the executable is built by the subsequent deploy.
    verify="$stage/#{filename}"
    if [ -x #{VpsDeploy.Shell.shell_quote("#{config.deploy_dir}/_build/prod/rel/#{config.app_name}/bin/#{config.app_name}")} ]; then
      cp "$candidate" "$verify"
    else
      sed -E 's#^(Exec(Start|Stop)=).*#\\1/bin/true#' "$candidate" > "$verify"
    fi
    systemd-analyze verify "$verify"
    """

    after_install =
      "systemctl daemon-reload\n" <>
        if(opts[:enable], do: "systemctl enable #{filename}\n", else: "")

    {"/etc/systemd/system/#{filename}", prepare, after_install}
  end
end
