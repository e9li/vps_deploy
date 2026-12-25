defmodule VpsDeploy.DeploymentTest do
  use ExUnit.Case, async: true
  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    File.write!(Path.join(dir, ".env"), "PORT=4000\n")
    :ok
  end

  defp run_script(dir, mocks, opts) do
    script =
      VpsDeploy.default_remote_script("demo", "demo-app", dir, false, [assets: false] ++ opts)

    shell = """
    sudo() { echo "sudo $*"; }
    mix() { echo "mix $*"; }
    curl() { echo "unexpected HTTP" >&2; return 7; }
    #{mocks}
    #{script}
    """

    System.cmd("sh", ["-c", shell], stderr_to_stdout: true)
  end

  test "failed builds leave the service running", %{tmp_dir: dir} do
    for step <- ["deps.get", "compile", "release"] do
      {out, 17} = run_script(dir, "mix() { if [ \"$1\" = #{step} ]; then return 17; fi; }", [])
      refute out =~ "systemctl stop"
      refute out =~ "systemctl start"
    end
  end

  test "missing sudo fails before compilation", %{tmp_dir: dir} do
    {out, 1} = run_script(dir, "sudo() { return 127; }", [])
    refute out =~ "mix compile"
  end

  test "default deployment succeeds without curl or waiting", %{tmp_dir: dir} do
    {out, 0} = run_script(dir, "sleep() { exit 9; }", [])
    assert out =~ "systemctl start demo-app"
    refute out =~ "unexpected HTTP"
  end

  test "HTTP startup retries and succeeds", %{tmp_dir: dir} do
    mocks = """
    n=0
    sleep() { :; }
    curl() { n=$((n+1)); echo "attempt $n $*" >&2; [ "$n" -gt 1 ]; }
    """

    {out, 0} = run_script(dir, mocks, health_path: "ready")
    assert out =~ "attempt 2 -fsS --max-time 5 http://127.0.0.1:4000/ready"
  end

  test "HTTP deadline caps requests and reports failure", %{tmp_dir: dir} do
    mocks = """
    now=0
    date() { echo "$now"; }
    sleep() { now=$((now+$1)); }
    curl() { echo "failed $*" >&2; return 7; }
    """

    {out, 1} = run_script(dir, mocks, health_path: "/ready", health_timeout: 3)
    assert out =~ "failed -fsS --max-time 1"
    assert out =~ "systemctl status"
  end

  test "lock worker only starts a command with explicit authorization", %{tmp_dir: dir} do
    command = VpsDeploy.Lock.command(dir, false, "echo 'custom script'")
    assert {"NOFLOCK\n", 1} = System.cmd("sh", ["-c", command <> " </dev/null"])

    assert {"NOFLOCK\nVPS_DEPLOY_RUNNING\ncustom script\n", 0} =
             System.cmd("sh", ["-c", "echo RUN | sh -c " <> VpsDeploy.shell_quote(command)])
  end
end
