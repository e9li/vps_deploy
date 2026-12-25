defmodule VpsDeploy.SetupTest do
  use ExUnit.Case, async: true
  alias VpsDeploy.Scripts.Setup
  alias VpsDeploy.Validation
  @moduletag :tmp_dir
  @config %{app_name: "demo", vps_user: "deploy", service_name: "stat", deploy_dir: "/srv/demo"}

  test "rejects unsafe deployment paths" do
    for dir <- [
          "/",
          "/root",
          "/home",
          "/home/deploy/",
          "/srv",
          "/srv/../etc",
          "../app",
          "/srv/./foo",
          "//"
        ] do
      assert_raise RuntimeError, ~r/deploy_dir/, fn -> Validation.dir!(dir) end
    end

    assert "/srv/app" == Validation.dir!("/srv/app/")
  end

  test "read-only destination probe handles symlinks and missing directories", %{tmp_dir: dir} do
    File.ln_s!("/", "#{dir}/root")
    File.ln_s!(dir, "#{dir}/home")

    for target <- ["#{dir}/root", "#{dir}/home"] do
      assert {_, 1} =
               System.cmd("sh", ["-c", Validation.destination_probe(target)],
                 env: [{"HOME", dir}]
               )
    end

    assert {_, 0} = System.cmd("sh", ["-c", Validation.destination_probe("#{dir}/new/app")])
    refute File.exists?("#{dir}/new")
  end

  test "authentication stays on the SSH terminal" do
    args = Setup.ssh_args("admin", "host", "echo 'test'")
    assert hd(args) == "-t"
    assert List.last(args) =~ "sudo bash -c"
    refute List.last(args) =~ "sudo -S"
    refute List.last(Setup.ssh_args("root", "host", "true")) =~ "sudo"
  end

  test "sudoers always includes the exact service, even for command substrings" do
    script = VpsDeploy.sudoers_setup_script("deploy", "stat")
    assert script =~ "$systemctl_path status stat\n"
    assert VpsDeploy.Sudoers.path("demo.service") == "/etc/sudoers.d/demo+service"
  end

  defp install(dir, opts, verify_status \\ 0) do
    script =
      Setup.script(@config, [unit: true, enable: true] ++ opts)
      |> String.replace("/etc/sudoers.d/", "#{dir}/")
      |> String.replace("/etc/systemd/system/", "#{dir}/")

    mocks = """
    systemctl() { echo "$*"; }
    visudo() { test -s "$2"; }
    systemd-analyze() { grep -q '^ExecStart=/bin/true' "$2" || exit 31; return #{verify_status}; }
    """

    System.cmd("bash", ["-c", mocks <> script], stderr_to_stdout: true)
  end

  test "unit verification failure preserves original files", %{tmp_dir: dir} do
    File.write!("#{dir}/stat.service", "custom")
    assert {_, 32} = install(dir, [force: true], 32)
    assert File.read!("#{dir}/stat.service") == "custom"
    refute File.exists?("#{dir}/stat")
  end

  test "setup checks changes, backs up overwritten files and is repeatable", %{tmp_dir: dir} do
    unit = "#{dir}/stat.service"
    File.write!(unit, "custom")
    assert {out, 1} = install(dir, [])
    assert out =~ "--force"
    assert File.read!(unit) == "custom"
    refute File.exists?("#{dir}/stat")
    assert {out, 0} = install(dir, force: true)
    assert out =~ "enable stat.service"
    assert out =~ "Backup:"
    assert File.read!(unit) == VpsDeploy.systemd_unit(@config)
    assert File.read!("#{dir}/stat") =~ "systemctl status stat --no-pager"
    assert {out, 0} = install(dir, [])
    refute out =~ "Backup:"
  end
end
