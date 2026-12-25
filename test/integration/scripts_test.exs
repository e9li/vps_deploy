defmodule VpsDeploy.ScriptsTest do
  use ExUnit.Case, async: true
  alias VpsDeploy.Scripts.{Deploy, Restart, Setup}
  @moduletag :tmp_dir

  @config %{
    app_name: "demo",
    vps_host: "fixture.invalid",
    vps_user: "demo",
    service_name: "demo-app",
    deploy_dir: "/srv/demo",
    use_database: true,
    require_env: true,
    health_path: "/ready",
    lock: :auto
  }

  test "generated server commands parse and pass ShellCheck when available", %{tmp_dir: dir} do
    scripts = [
      deploy: Deploy.script(@config),
      minimal:
        VpsDeploy.default_remote_script("demo", "demo-app", "/srv/demo", false, assets: :detect),
      setup: Setup.script(@config, unit: true, enable: true),
      unit: VpsDeploy.systemd_install_script(@config),
      restart: Restart.script(@config),
      lock: VpsDeploy.lock_command(@config.deploy_dir),
      check: Mix.Tasks.Deploy.Check.probe(@config)
    ]

    for {name, script} <- scripts do
      path = "#{dir}/#{name}.sh"
      File.write!(path, script)
      shell = if name in [:setup, :unit], do: "bash", else: "sh"
      assert {_, 0} = System.cmd(shell, ["-n", path])

      if check = System.find_executable("shellcheck") do
        {out, code} = System.cmd(check, ["--severity=warning", "--shell=#{shell}", path])
        assert code == 0, out
      end
    end
  end

  test "failed migration restarts stopped service and returns the migration error", %{
    tmp_dir: dir
  } do
    bin = "#{dir}/_build/prod/rel/demo/bin"
    File.mkdir_p!(bin)
    File.write!("#{bin}/demo", "#!/bin/sh\necho \"migration: $DB_NAME $*\"\nexit 23\n")
    File.chmod!("#{bin}/demo", 0o700)
    File.write!("#{dir}/.env", "DB_NAME=fixture\n")

    mocks = """
    unset DB_NAME
    mix() { :; }
    sudo() { echo "sudo $* env=${DB_NAME:-clean}"; }
    """

    script = VpsDeploy.default_remote_script("demo", "demo-app", dir)
    {out, 23} = System.cmd("sh", ["-c", mocks <> script], stderr_to_stdout: true)

    assert out =~
             ~r/systemctl stop demo-app.*migration: fixture eval Demo.Release.migrate.*systemctl start demo-app env=clean/s
  end

  test "missing environment and asset failures happen before service stop", %{tmp_dir: dir} do
    mocks = """
    mix() { [ "$1" != assets.deploy ]; }
    sudo() { echo "sudo $*"; }
    """

    for database <- [true, false] do
      script = VpsDeploy.default_remote_script("demo", "demo-app", dir, database)
      {out, 1} = System.cmd("sh", ["-c", mocks <> script])
      assert out =~ if(database, do: ".env missing", else: "Building assets")
      refute out =~ "systemctl stop"
    end
  end

  unless System.find_executable("flock") do
    @tag skip: "requires util-linux flock (tested on Linux CI)"
  end

  test "real flock blocks the same app only, then releases on exit", %{tmp_dir: dir} do
    cmd = VpsDeploy.Lock.command(dir, :required, "echo done")
    other = VpsDeploy.Lock.command("#{dir}/other", :required, "echo other")
    lock = "#{dir}/.deploy.lock"
    assert {_, 75} = System.cmd("flock", [lock, "sh", "-c", cmd])

    assert {out, 0} =
             System.cmd("flock", [
               lock,
               "sh",
               "-c",
               "echo RUN | sh -c " <> VpsDeploy.shell_quote(other)
             ])

    assert out =~ "other"

    assert {out, 0} =
             System.cmd("sh", ["-c", "echo RUN | sh -c " <> VpsDeploy.shell_quote(cmd)])

    assert out =~ "done"
  end
end
