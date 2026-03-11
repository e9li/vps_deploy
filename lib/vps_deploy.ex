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
  )

  def config do
    app_name = get(:app_name) || raise "vps_deploy: :app_name is required. Run `mix deploy.init`."
    service_name = get(:service_name) || "#{app_name}-app"
    vps_user = System.get_env("VPS_USER") || get(:vps_user) || app_name

    vps_host =
      System.get_env("VPS_HOST") || get(:vps_host) ||
        raise "vps_deploy: :vps_host is required. Run `mix deploy.init`."

    deploy_dir = get(:deploy_dir) || "/home/#{vps_user}/www/#{app_name}"
    excludes = get(:excludes) || @default_excludes
    use_database = get(:use_database) != false

    remote_script =
      get(:remote_script) || default_remote_script(app_name, service_name, deploy_dir, use_database)

    %{
      app_name: app_name,
      service_name: service_name,
      vps_user: vps_user,
      vps_host: vps_host,
      deploy_dir: deploy_dir,
      excludes: excludes,
      use_database: use_database,
      remote_script: remote_script
    }
  end

  def default_excludes, do: @default_excludes

  def default_remote_script(app_name, service_name, deploy_dir, use_database \\ true) do
    migrate_block =
      if use_database do
        """

        echo "Running migrations..."
        export $(grep -v '^#' #{deploy_dir}/.env | xargs)
        _build/prod/rel/#{app_name}/bin/#{app_name} eval "#{Macro.camelize(app_name)}.Release.migrate"
        """
      else
        ""
      end

    """
    set -e
    cd #{deploy_dir}

    echo "Checking sudo access..."
    if ! sudo -n true 2>/dev/null; then
        echo "ERROR: Passwordless sudo is not configured for this user."
        echo "Run 'mix deploy.setup' to configure it."
        exit 1
    fi

    echo "Delete mix.lock..."
    rm -f mix.lock

    echo "Fetching dependencies..."
    mix deps.get --only prod

    echo "Installing/Updating Tailwind CLI..."
    MIX_ENV=prod mix tailwind.install

    echo "Compiling..."
    MIX_ENV=prod mix compile

    echo "Building assets..."
    MIX_ENV=prod mix assets.deploy

    echo "Creating release..."
    MIX_ENV=prod mix release --overwrite

    echo "Stopping service..."
    sudo systemctl stop #{service_name} || true
    #{migrate_block}echo "Starting service..."
    sudo systemctl start #{service_name}

    echo "Checking service..."
    sleep 2
    if sudo systemctl is-active --quiet #{service_name}; then
        echo "Service is running!"
    else
        echo "Warning: Service may not have started correctly"
        sudo systemctl status #{service_name} --no-pager || true
    fi
    """
  end

  def sudoers_setup_script(deploy_user, service_name, sudoers_file \\ nil) do
    sudoers_file = sudoers_file || "/etc/sudoers.d/#{service_name}"

    "set -e\n" <>
      "SYSTEMCTL=$(which systemctl)\n" <>
      "TEMP_FILE=$(mktemp)\n" <>
      "cat > \"$TEMP_FILE\" << SUDOERS\n" <>
      "#{deploy_user} ALL=(root) NOPASSWD: $SYSTEMCTL stop #{service_name}\n" <>
      "#{deploy_user} ALL=(root) NOPASSWD: $SYSTEMCTL start #{service_name}\n" <>
      "#{deploy_user} ALL=(root) NOPASSWD: $SYSTEMCTL restart #{service_name}\n" <>
      "#{deploy_user} ALL=(root) NOPASSWD: $SYSTEMCTL status #{service_name}\n" <>
      "#{deploy_user} ALL=(root) NOPASSWD: $SYSTEMCTL status #{service_name} --no-pager\n" <>
      "#{deploy_user} ALL=(root) NOPASSWD: $SYSTEMCTL is-active #{service_name}\n" <>
      "#{deploy_user} ALL=(root) NOPASSWD: $SYSTEMCTL is-active --quiet #{service_name}\n" <>
      "SUDOERS\n" <>
      "\n" <>
      "if sudo visudo -cf \"$TEMP_FILE\"; then\n" <>
      " sudo cp \"$TEMP_FILE\" #{sudoers_file}\n" <>
      " sudo chmod 0440 #{sudoers_file}\n" <>
      " echo \"Sudoers file installed at #{sudoers_file}\"\n" <>
      "else\n" <>
      " echo \"ERROR: Invalid sudoers syntax, aborting\"\n" <>
      " rm -f \"$TEMP_FILE\"\n" <>
      " exit 1\n" <>
      "fi\n" <>
      "\n" <>
      "rm -f \"$TEMP_FILE\"\n" <>
      "\n" <>
      "echo \"Verifying passwordless sudo...\"\n" <>
      "if sudo -n $SYSTEMCTL is-active #{service_name} 2>/dev/null || sudo -n true 2>/dev/null; then\n" <>
      " echo \"Passwordless sudo is working!\"\n" <>
      "else\n" <>
      " echo \"WARNING: Verification failed. Check sudoers configuration.\"\n" <>
      "fi\n"
  end

  defp get(key) do
    Application.get_env(:vps_deploy, key)
  end
end
