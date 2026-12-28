defmodule VpsDeploy.TasksTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Mix.Tasks.Deploy

  # Run the real port/command code with private, local executables. SSH only
  # accepts the fixture host. Never run a setup command or invoke real sudo.
  setup do
    dir = Path.join(System.tmp_dir!(), "vps_deploy_test_#{System.system_time(:nanosecond)}")
    File.mkdir!(dir)
    previous = Application.get_all_env(:vps_deploy)
    path = System.get_env("PATH")

    on_exit(fn ->
      System.put_env("PATH", path)
      System.delete_env("VPS_HOST")
      System.delete_env("VPS_USER")

      for {key, _} <- Application.get_all_env(:vps_deploy),
          do: Application.delete_env(:vps_deploy, key)

      for {key, value} <- previous, do: Application.put_env(:vps_deploy, key, value)
      File.rm_rf!(dir)
    end)

    command(dir, "ssh", """
    if [ "$1" = -t ]; then echo setup >> "$log"; exit 0; fi
    while [ "$#" -gt 2 ]; do shift; done
    [ "$1" = 'demo@fixture.invalid' ] || exit 255
    echo ssh >> "$log"
    SHELL=/bin/sh exec /bin/sh -c "$2"
    """)

    command(dir, "rsync", "echo \"rsync $*\" >> \"$log\"")

    for tool <- ~w(mix elixir erl sudo systemctl journalctl curl) do
      command(dir, tool, "echo \"#{tool} $*\" >> \"$log\"")
    end

    System.put_env("PATH", dir <> ":" <> path)

    for {key, value} <- [
          app_name: "demo",
          vps_host: "fixture.invalid",
          deploy_dir: "#{dir}/app",
          use_database: false,
          assets: false,
          lock: false
        ] do
      Application.put_env(:vps_deploy, key, value)
    end

    %{dir: dir, log: "#{dir}/log"}
  end

  defp command(dir, name, body) do
    path = Path.join(dir, name)
    File.write!(path, "#!/bin/sh\nlog=#{VpsDeploy.shell_quote(dir <> "/log")}\n" <> body <> "\n")
    File.chmod!(path, 0o700)
  end

  test "first deployment syncs before building and restarts only its own service", %{log: log} do
    {_, out} = with_io(fn -> Deploy.run(["--force"]) end)
    assert out =~ "Deployment complete!"
    refute out =~ "Deployment preview"
    refute File.read!(log) =~ "--dry-run"

    assert File.read!(log) =~
             ~r/ssh\nrsync .*--delete.*mix compile.*mix release --overwrite.*systemctl stop demo-app.*systemctl start demo-app/s
  end

  test "restart shares readiness, status and logs stay read-only", %{dir: dir, log: log} do
    File.mkdir!("#{dir}/app")
    File.write!("#{dir}/app/.env", "PORT=4010\n")
    Application.put_env(:vps_deploy, :health_path, "/ready")

    with_io(fn ->
      Deploy.Restart.run([])
      Deploy.Status.run([])
      Deploy.Logs.run([])
    end)

    commands = File.read!(log)
    assert commands =~ "systemctl restart demo-app"
    assert commands =~ "http://127.0.0.1:4010/ready"
    assert commands =~ "systemctl status demo-app --no-pager"
    assert commands =~ "journalctl -u demo-app -n 100"
    refute commands =~ "rsync"
  end

  test "dry run lists changes without creating deployment storage", %{dir: dir, log: log} do
    {_, out} = with_io(fn -> Deploy.run(["--dry-run"]) end)
    assert out =~ "Remote script preview"
    assert out =~ "First deployment detected"
    refute out =~ "Proceed with deployment?"
    assert File.read!(log) =~ "--dry-run --itemize-changes"
    refute File.exists?("#{dir}/app")
    refute File.read!(log) =~ "mix compile"
  end

  test "interactive preview highlights deletions and cancels by default", %{dir: dir, log: log} do
    File.mkdir!("#{dir}/app")

    command(dir, "rsync", """
    echo "rsync $*" >> "$log"
    echo '<f+++++++++ new file.txt'
    echo '<f.st...... modified.txt'
    echo '*deleting   old.txt'
    """)

    for answer <- ["", "\n", "n\n", "no\n", "other\n"] do
      {_, out} = with_io(answer, fn -> Deploy.preview_and_confirm(dir, VpsDeploy.config()) end)
      assert out =~ "Deployment preview"
      assert out =~ "+ new file.txt"
      assert out =~ "~ modified.txt"
      assert out =~ "- old.txt"
      assert out =~ "Deleted: 1"
      assert out =~ "WARNING: 1 entry would be deleted"
      assert out =~ "Deployment cancelled"
      refute out =~ "Remote script preview"
      refute out =~ "First deployment"
    end

    assert File.read!(log) =~ "demo@fixture.invalid:#{dir}/app/"
    refute File.read!(log) =~ "mix compile"
    refute File.exists?("#{dir}/app/.deploy.lock")
  end

  test "confirmation starts a separate locked deployment after preview", %{dir: dir, log: log} do
    {_, out} = with_io("YES\n", fn -> Deploy.preview_and_confirm(dir, VpsDeploy.config()) end)
    assert out =~ "First deployment detected"
    assert out =~ "Deployment complete!"

    assert File.read!(log) =~
             ~r/ssh\nrsync .*--dry-run.*\nssh\nrsync .*demo@fixture.invalid:.*mix compile/s
  end

  test "non-interactive and conflicting requests fail before SSH", %{log: log} do
    with_io("y\n", fn ->
      assert_raise Mix.Error, ~r/Interactive confirmation/, fn -> Deploy.run([]) end

      assert_raise Mix.Error, ~r/cannot be used together/, fn ->
        Deploy.run(~w(--force --dry-run))
      end
    end)

    refute File.exists?(log)
  end

  test "unusable destinations and incomplete scans cannot authorize deployment", %{
    dir: dir,
    log: log
  } do
    File.write!("#{dir}/app", "not a directory")

    with_io("y\n", fn ->
      assert_raise Mix.Error, ~r/Invalid deployment directory/, fn ->
        Deploy.preview_and_confirm(dir, VpsDeploy.config())
      end
    end)

    refute File.read!(log) =~ "rsync"
    File.rm!("#{dir}/app")
    command(dir, "rsync", "exit 24")

    with_io("y\n", fn ->
      assert_raise Mix.Error, ~r/exit 24/, fn ->
        Deploy.preview_and_confirm(dir, VpsDeploy.config())
      end
    end)

    refute File.exists?("#{dir}/app")
  end

  test "custom script is preserved including quotes and newlines", %{dir: dir} do
    custom = "set -e\nprintf '%s' \"it's ready\" > '#{dir}/result'\n"
    Application.put_env(:vps_deploy, :remote_script, custom)
    assert VpsDeploy.config().remote_script == custom
    {_, out} = with_io(fn -> Deploy.run(["--dry-run"]) end)
    refute out =~ "Database:"
    refute File.exists?("#{dir}/result")
    with_io(fn -> Deploy.run(["--force"]) end)
    assert File.read!("#{dir}/result") == "it's ready"
  end

  test "failed rsync prevents both build and success report", %{dir: dir, log: log} do
    command(dir, "rsync", "exit 23")

    {_, out} =
      with_io(fn ->
        assert_raise Mix.Error, ~r/exit code 23/, fn -> Deploy.run(["--force"]) end
        assert_raise Mix.Error, ~r/found problems/, fn -> Deploy.run(["--dry-run"]) end
      end)

    refute out =~ "Deployment complete!"
    refute File.read!(log) =~ "mix compile"
  end

  test "preflight uses one session and handles missing sudo", %{dir: dir, log: log} do
    {_, out} = with_io(fn -> Deploy.Check.run([]) end)
    assert out =~ "0 error(s)"
    assert File.read!(log) =~ "ssh\nelixir -v\nsudo"
    refute File.exists?("#{dir}/app")
    command(dir, "sudo", "exit 127")

    {_, out} =
      with_io(fn ->
        assert_raise Mix.Error, ~r/deploy.check failed/, fn -> Deploy.Check.run([]) end
      end)

    assert out =~ "passwordless sudo"
  end

  test "unreachable server stops preflight and preview", %{dir: dir, log: log} do
    command(dir, "ssh", "echo ssh >> \"$log\"; exit 255")

    with_io(fn ->
      assert_raise Mix.Error, ~r/SSH failed/, fn -> Deploy.Check.run([]) end
      assert_raise Mix.Error, ~r/aborted/, fn -> Deploy.run(["--dry-run"]) end
    end)

    assert File.read!(log) == "ssh\nssh\n"
  end

  test "busy lock prevents deploy and restart", %{dir: dir, log: log} do
    Application.put_env(:vps_deploy, :lock, :required)
    command(dir, "flock", "exit 75")

    with_io(fn ->
      for {task, args} <- [{Deploy, ["--force"]}, {Deploy.Restart, []}] do
        assert_raise Mix.Error, ~r/Another deploy/, fn -> task.run(args) end
      end
    end)

    assert File.read!(log) == "ssh\nssh\n"
  end

  test "unexpected lock loss cannot authorize a second session", %{dir: dir} do
    command(dir, "ssh", "echo LOCKED; exit 255")

    assert_raise Mix.Error, ~r/Lost deploy lock/, fn ->
      VpsDeploy.Remote.with_lock(VpsDeploy.config(), fn -> :ok end)
    end
  end

  test "closed SSH input during authorization reports lock loss without exiting Mix", %{
    dir: dir,
    log: log
  } do
    # Close the read end before announcing the lock, but keep stdout open so
    # RUN hits a broken pipe before the SSH exit status is available.
    command(dir, "ssh", """
    exec 0<&-
    echo ssh >> "$log"
    echo LOCKED
    exec sleep 1
    """)

    assert_raise Mix.Error, ~r/Lost deploy lock/, fn ->
      VpsDeploy.Remote.with_lock(VpsDeploy.config(), fn -> :ok end)
    end

    assert File.read!(log) == "ssh\n"
  end

  test "SSH banner substrings do not authorize a sync", %{dir: dir} do
    command(dir, "ssh", "echo UNLOCKED; exit 1")

    assert_raise Mix.Error, ~r/Could not acquire/, fn ->
      VpsDeploy.Remote.with_lock(VpsDeploy.config(), fn -> flunk("no lock") end)
    end
  end

  test "auto warns without flock, required stops", %{dir: dir} do
    command(dir, "ssh", ~S"""
    echo NOFLOCK
    read -r action && [ "$action" = RUN ] || exit 1
    echo VPS_DEPLOY_RUNNING
    """)

    config = VpsDeploy.config()

    {:done, out} =
      with_io(fn -> VpsDeploy.Remote.with_lock(%{config | lock: :auto}, fn -> :done end) end)

    assert out =~ "flock unavailable"

    assert_raise Mix.Error, ~r/lock required/, fn ->
      VpsDeploy.Remote.with_lock(%{config | lock: :required}, fn -> flunk("no lock") end)
    end
  end

  test "remote failure is propagated" do
    Application.put_env(:vps_deploy, :remote_script, "exit 27")
    with_io(fn -> assert_raise Mix.Error, ~r/exit 27/, fn -> Deploy.run(["--force"]) end end)
  end

  test "init writes additive config once and skips a second initialization", %{dir: dir} do
    File.mkdir!("#{dir}/config")
    file = "#{dir}/config/config.exs"
    File.write!(file, "import Config\n")

    File.cd!(dir, fn ->
      input = "demo\n\n\nfixture.invalid\n\nn\nnode_modules\ny\n"
      with_io(input, fn -> Deploy.Init.run([]) end)
      written = File.read!(file)
      assert written =~ "extra_excludes: [\"node_modules\"]"
      {_, out} = with_io(input, fn -> Deploy.Init.run([]) end)
      assert out =~ "already contains"
      assert File.read!(file) == written
    end)
  end

  test "setup uses the interactive transport only with confirmation", %{log: log} do
    with_io("\nn\nn\n", fn -> Deploy.Setup.run([]) end)
    refute File.exists?(log)

    {_, out} =
      with_io("y\n", fn -> Deploy.Setup.run(~w(--ssh-user root --unit --enable --force)) end)

    assert out =~ "Passwordless sudo configured!"
    assert File.read!(log) == "setup\n"
  end

  test "non-deploy tasks reject dry-run before any effects", %{log: log} do
    for task <- [
          Deploy.Init,
          Deploy.Exclude,
          Deploy.Setup,
          Deploy.Check,
          Deploy.Logs,
          Deploy.Status,
          Deploy.Restart
        ] do
      assert_raise Mix.Error, ~r/--dry-run/, fn -> task.run(["--dry-run"]) end
    end

    refute File.exists?(log)
  end

  test "environment overrides remain app-specific" do
    System.put_env("VPS_USER", "other")
    System.put_env("VPS_HOST", "2001:db8::1")
    config = VpsDeploy.config()
    assert config.vps_user == "other"
    assert List.last(VpsDeploy.Remote.rsync_args("/src", config)) =~ "other@[2001:db8::1]:"
  end
end
