defmodule VpsDeploy.Config do
  @moduledoc false
  alias VpsDeploy.{Rsync, Validation}

  @options ~w(app_name service_name vps_user vps_host deploy_dir excludes extra_excludes disabled_default_excludes
    use_database require_env delete_mix_lock assets install_assets migrate_module
    health_path health_timeout health_interval health_request_timeout lock lock_timeout remote_script)a

  def unknown_options do
    for {key, _} <- Application.get_all_env(:vps_deploy), key not in @options, do: key
  end

  @spec load() :: map()
  def load do
    opts = Map.new(Application.get_all_env(:vps_deploy))
    app = Validation.name!(opts[:app_name] || missing!(:app_name), :app_name)
    user = Validation.name!(System.get_env("VPS_USER") || opts[:vps_user] || app, :vps_user)
    host = System.get_env("VPS_HOST") || opts[:vps_host] || missing!(:vps_host)
    database = Validation.boolean!(opts[:use_database], :use_database, true)
    require_env = Validation.boolean!(opts[:require_env], :require_env, database)
    if opts[:migrate_module], do: Validation.name!(opts.migrate_module, :migrate_module)

    %{
      app_name: app,
      service_name: Validation.name!(opts[:service_name] || "#{app}-app", :service_name),
      vps_user: user,
      vps_host: Validation.name!(host, :vps_host),
      deploy_dir: Validation.dir!(opts[:deploy_dir] || "/home/#{user}/www/#{app}"),
      excludes: Rsync.excludes(opts),
      use_database: database,
      require_env: require_env or database,
      delete_mix_lock: Validation.boolean!(opts[:delete_mix_lock], :delete_mix_lock, true),
      assets: Validation.choice!(opts[:assets], :assets, [true, false, :detect]),
      install_assets: Validation.boolean!(opts[:install_assets], :install_assets, true),
      migrate_module: opts[:migrate_module] || "#{Macro.camelize(app)}.Release",
      health_path: Validation.health_path!(opts[:health_path]),
      health_timeout: Validation.seconds!(opts[:health_timeout], :health_timeout, 60),
      health_interval: Validation.seconds!(opts[:health_interval], :health_interval, 2),
      health_request_timeout:
        Validation.seconds!(opts[:health_request_timeout], :health_request_timeout, 5),
      lock: Validation.choice!(opts[:lock], :lock, [:auto, :required, false]),
      lock_timeout: Validation.seconds!(opts[:lock_timeout], :lock_timeout, 30),
      remote_script: Validation.script!(opts[:remote_script])
    }
  end

  defp missing!(field), do: raise("vps_deploy: :#{field} is required. Run `mix deploy.init`.")

  def overlay_config_source(existing, block) when is_binary(existing) and is_binary(block) do
    if String.contains?(existing, "config :vps_deploy") do
      :skipped
    else
      {:ok, String.trim_trailing(existing) <> "\n\n" <> block <> "\n"}
    end
  end
end
