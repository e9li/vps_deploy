defmodule VpsDeployTest do
  use ExUnit.Case, async: false

  alias Mix.Tasks.Deploy.CLI
  alias VpsDeploy.Remote

  setup do
    old = Application.get_all_env(:vps_deploy)

    on_exit(fn ->
      for {key, _} <- Application.get_all_env(:vps_deploy) do
        Application.delete_env(:vps_deploy, key)
      end

      for {key, value} <- old do
        Application.put_env(:vps_deploy, key, value)
      end
    end)

    :ok
  end

  describe "shell_quote/1" do
    test "wraps values in single quotes" do
      assert VpsDeploy.shell_quote("/home/deploy/www/my_app") == "'/home/deploy/www/my_app'"
    end

    test "escapes embedded single quotes" do
      assert VpsDeploy.shell_quote("it's") == "'it'\"'\"'s'"
    end
  end

  describe "default_excludes/0 and safety_excludes/0" do
    test "safety excludes are part of the defaults" do
      assert VpsDeploy.safety_excludes() == [".env", ".deploy.lock", ".releases", ".vps_deploy"]

      for safety <- VpsDeploy.safety_excludes() do
        assert safety in VpsDeploy.default_excludes()
      end
    end
  end

  describe "merge_excludes/1" do
    test "keeps defaults and always includes safety excludes" do
      merged = VpsDeploy.merge_excludes(nil)
      assert ".env" in merged
      assert ".deploy.lock" in merged
      assert "_build" in merged
    end

    test "does not drop .env when excludes are overridden" do
      merged = VpsDeploy.merge_excludes([".git", "_build"])
      assert ".env" in merged
      assert ".deploy.lock" in merged
      assert ".git" in merged
      assert "_build" in merged
    end
  end

  describe "overlay_config_source/2" do
    test "appends when no vps_deploy config exists" do
      assert {:ok, updated} =
               VpsDeploy.overlay_config_source(
                 "import Config\n",
                 "config :vps_deploy,\n  app_name: \"x\""
               )

      assert updated =~ "import Config"
      assert updated =~ "config :vps_deploy"
    end

    test "skips when config :vps_deploy is already present" do
      existing = "import Config\n\nconfig :vps_deploy,\n  app_name: \"old\"\n"

      assert :skipped =
               VpsDeploy.overlay_config_source(
                 existing,
                 "config :vps_deploy,\n  app_name: \"new\""
               )
    end
  end

  describe "ssh_connect_args/2" do
    test "passes user@host after SSH options" do
      args = VpsDeploy.ssh_connect_args("deploy", "vps.example.com")
      refute "--" in args
      assert List.last(args) == "deploy@vps.example.com"
      assert "ConnectTimeout=10" in args
    end

    test "rejects newlines and leading dashes in user or host" do
      assert_raise RuntimeError, fn -> VpsDeploy.ssh_connect_args("deploy\n", "host") end
      assert_raise RuntimeError, fn -> VpsDeploy.ssh_connect_args("deploy", "host\n") end
      assert_raise RuntimeError, fn -> VpsDeploy.ssh_connect_args("-oProxyCommand=x", "host") end
      assert_raise RuntimeError, fn -> VpsDeploy.ssh_connect_args("deploy", "-evil") end
    end
  end

  describe "default_remote_script/4" do
    setup do
      script =
        VpsDeploy.default_remote_script("my_app", "my-app", "/home/deploy/www/my_app", true)

      %{script: script}
    end

    test "quotes paths and service names", %{script: script} do
      assert script =~ "cd '/home/deploy/www/my_app'"
      assert script =~ "systemctl is-active --quiet 'my-app'"
      refute script =~ "cd /home/deploy/www/my_app\n"
    end

    test "does not grep sudo output for the word password", %{script: script} do
      refute script =~ ~r/grep.*password/
    end

    test "still deletes mix.lock for existing project compatibility", %{script: script} do
      assert script =~ "rm -f mix.lock"
      assert script =~ "mix esbuild.install"
      assert script =~ "mix tailwind.install"
      assert script =~ "mix release --overwrite"
    end

    test "builds the release before stopping the service", %{script: script} do
      release_at = :binary.match(script, "mix release --overwrite") |> elem(0)
      stop_at = :binary.match(script, "systemctl stop") |> elem(0)
      assert release_at < stop_at
    end

    test "fails the deploy if the service never becomes active", %{script: script} do
      assert script =~ "ERROR: Service failed to start"
      assert script =~ "exit 1"
    end

    test "sources .env in a subshell around migrate", %{script: script} do
      assert script =~ "( set -a; . '/home/deploy/www/my_app/.env'; set +a;"
      assert script =~ "eval 'MyApp.Release.migrate'"
    end

    test "skips migrate and .env when use_database is false" do
      script =
        VpsDeploy.default_remote_script("my_app", "my-app", "/home/deploy/www/my_app", false)

      refute script =~ "Running migrations"
      refute script =~ ".env"
    end

    test "omits mix.lock deletion when delete_mix_lock is false" do
      script =
        VpsDeploy.default_remote_script("my_app", "my-app", "/home/deploy/www/my_app", true,
          delete_mix_lock: false
        )

      refute script =~ "rm -f mix.lock"
      assert script =~ "mix deps.get --only prod"
    end

    test "skips esbuild/tailwind install but still deploys assets when install_assets is false" do
      script =
        VpsDeploy.default_remote_script("my_app", "my-app", "/home/deploy/www/my_app", true,
          install_assets: false
        )

      refute script =~ "esbuild.install"
      refute script =~ "tailwind.install"
      assert script =~ "mix assets.deploy"
    end

    test "omits asset install when assets is false" do
      script =
        VpsDeploy.default_remote_script("my_app", "my-app", "/home/deploy/www/my_app", true,
          assets: false
        )

      refute script =~ "esbuild.install"
      refute script =~ "tailwind.install"
      refute script =~ "mix assets.deploy"
      assert script =~ "mix release --overwrite"
    end

    test "uses a custom migrate module" do
      script =
        VpsDeploy.default_remote_script("my_app", "my-app", "/home/deploy/www/my_app", true,
          migrate_module: "MyApp.CustomRelease"
        )

      assert script =~ "eval 'MyApp.CustomRelease.migrate'"
      refute script =~ "MyApp.Release.migrate"
    end

    test "adds an HTTP health check when health_path is set" do
      script =
        VpsDeploy.default_remote_script("my_app", "my-app", "/home/deploy/www/my_app", true,
          health_path: "/health"
        )

      assert script =~ "curl -fsS --max-time \"$limit\""
      assert script =~ "limit=5"
      assert script =~ "/health"
    end
  end

  describe "systemd_unit/1" do
    test "points ExecStart at the Mix release binary" do
      unit =
        VpsDeploy.systemd_unit(%{
          app_name: "my_app",
          vps_user: "deploy",
          deploy_dir: "/home/deploy/www/my_app",
          service_name: "my-app"
        })

      assert unit =~ "User=deploy"
      assert unit =~ "EnvironmentFile=/home/deploy/www/my_app/.env"
      assert unit =~ "ExecStart=/home/deploy/www/my_app/_build/prod/rel/my_app/bin/my_app start"
      refute unit =~ "VPS_DEPLOY_UNIT"
    end
  end

  describe "sudoers_setup_script/3" do
    test "quotes the destination path and cleans up the temp file" do
      script = VpsDeploy.sudoers_setup_script("deploy", "my-app")
      assert script =~ "target='/etc/sudoers.d/my-app'"
      assert script =~ "mv -f \"$candidate\" \"$target\""
      assert script =~ "trap 'for stage"
      assert script =~ "visudo -cf"
    end

    test "rejects sudoers glob characters in the service name" do
      assert_raise RuntimeError, fn -> VpsDeploy.sudoers_setup_script("deploy", "*") end
    end
  end

  describe "lock_command/1" do
    test "falls back when flock is not installed" do
      cmd = VpsDeploy.lock_command("/home/deploy/www/my_app")
      assert cmd =~ "NOFLOCK"
      assert cmd =~ "flock -n -E 75 -o '/home/deploy/www/my_app/.deploy.lock'"
    end
  end

  describe "Remote.rsync_args/3" do
    @rsync_config %{
      vps_user: "deploy",
      vps_host: "1.2.3.4",
      deploy_dir: "/home/deploy/www/my_app",
      excludes: [".env", "_build"]
    }

    test "builds the real rsync invocation" do
      args = Remote.rsync_args("/tmp/my_app", @rsync_config)

      assert List.starts_with?(args, ["-avz", "--delete", "-e"])
      assert Enum.at(args, 3) =~ "ConnectTimeout=10"

      assert Enum.slice(args, -2, 2) == [
               "/tmp/my_app/",
               "deploy@1.2.3.4:/home/deploy/www/my_app/"
             ]

      refute "--dry-run" in args

      pairs = Enum.chunk_every(args, 2, 1, :discard)
      assert ["--exclude", ".env"] in pairs
      assert ["--exclude", "_build"] in pairs
    end

    test "dry_run: true adds only --dry-run and --itemize-changes" do
      real = Remote.rsync_args("/tmp/my_app", @rsync_config)
      dry = Remote.rsync_args("/tmp/my_app", @rsync_config, dry_run: true)

      assert dry -- real == ["--dry-run", "--itemize-changes"]
      assert real -- dry == []
    end
  end

  describe "CLI.parse_deploy_args!/2" do
    test "accepts --dry-run only when the task declares it" do
      assert CLI.parse_deploy_args!(["--dry-run"], dry_run: :boolean) == [dry_run: true]
      assert CLI.parse_deploy_args!([], dry_run: :boolean) == []
    end

    test "rejects --dry-run when the task does not declare it" do
      assert_raise Mix.Error, ~r/--dry-run/, fn ->
        CLI.parse_deploy_args!(["--dry-run"])
      end
    end

    test "rejects positional arguments" do
      assert_raise Mix.Error, ~r/Unknown arguments/, fn ->
        CLI.parse_deploy_args!(["extra"])
      end
    end
  end

  describe "config/0" do
    test "extra_excludes extends defaults without dropping uploads" do
      Application.put_env(:vps_deploy, :app_name, "demo")
      Application.put_env(:vps_deploy, :vps_host, "demo.example")
      Application.put_env(:vps_deploy, :extra_excludes, ["cache", "priv/uploads"])
      config = VpsDeploy.config()
      assert "cache" in config.excludes
      assert "_build" in config.excludes
      assert "priv/uploads" in config.excludes
      assert config.excludes == Enum.uniq(config.excludes)
    end

    test "invalid configuration fails before any remote command" do
      Application.put_env(:vps_deploy, :app_name, "demo")
      Application.put_env(:vps_deploy, :vps_host, "demo.example")

      for {key, value} <- [
            use_database: "false",
            health_path: "https://example.com",
            health_timeout: -1,
            lock: true,
            service_name: "../foo",
            migrate_module: "a.b()",
            extra_excludes: "cache",
            remote_script: "  ",
            deploy_dir: "/"
          ] do
        Application.put_env(:vps_deploy, key, value)
        assert_raise RuntimeError, ~r/#{key}/, &VpsDeploy.config/0
        Application.delete_env(:vps_deploy, key)
      end
    end

    test "database-free apps can still require runtime environment" do
      Application.put_env(:vps_deploy, :app_name, "demo")
      Application.put_env(:vps_deploy, :vps_host, "demo.example")
      Application.put_env(:vps_deploy, :use_database, false)
      assert VpsDeploy.systemd_unit(VpsDeploy.config()) =~ "EnvironmentFile=-/"
      Application.put_env(:vps_deploy, :require_env, true)
      assert VpsDeploy.systemd_unit(VpsDeploy.config()) =~ "EnvironmentFile=/"
      assert VpsDeploy.config().remote_script =~ ".env missing"
      refute VpsDeploy.config().remote_script =~ "Running migrations"
    end

    test "requires app_name and vps_host" do
      Application.put_env(:vps_deploy, :app_name, "my_app")

      assert_raise RuntimeError, ~r/vps_host/, fn ->
        VpsDeploy.config()
      end
    end

    test "returns expected defaults and merges safety excludes" do
      Application.put_env(:vps_deploy, :app_name, "my_app")
      Application.put_env(:vps_deploy, :vps_host, "1.2.3.4")
      Application.put_env(:vps_deploy, :excludes, [".git"])

      config = VpsDeploy.config()
      assert config.app_name == "my_app"
      assert config.service_name == "my_app-app"
      assert config.vps_user == "my_app"
      assert config.deploy_dir == "/home/my_app/www/my_app"
      assert config.use_database == true
      assert config.delete_mix_lock == true
      assert config.assets == true
      assert config.install_assets == true
      assert config.migrate_module == "MyApp.Release"
      assert config.health_path == nil
      assert ".env" in config.excludes
      assert ".git" in config.excludes
      assert config.remote_script =~ "rm -f mix.lock"
      assert config.remote_script =~ "mix esbuild.install"
    end
  end
end
