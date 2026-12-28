defmodule VpsDeploy.PreviewTest do
  use ExUnit.Case, async: true
  alias VpsDeploy.{Preview, Rsync}

  test "classifies GNU rsync and openrsync output including directories and symlinks" do
    output = """
    sending incremental file list
    .d..t...... ./
    *deleting   one
    *deleting two/
    deleting three.txt
    >f+++++++++ new file
    cd+++++++ dir/
    cL+++++++++ link -> target
    <f.st...... changed
    .d..t.... old/
    sent 10 bytes
    total size is 100
    diagnostic
    """

    assert Preview.parse(output, :existing) == %{
             deleted: ["one", "two/", "three.txt"],
             new: ["new file", "dir/", "link -> target"],
             modified: ["changed", "old/"],
             details: ["diagnostic"]
           }

    assert Preview.parse(">f....... hello", :missing) == %{new: ["hello"]}
  end

  unless System.find_executable("rsync") do
    @tag skip: "requires local rsync"
  end

  @tag :tmp_dir
  test "real rsync protects server files from deletion and respects directory-only patterns", %{
    tmp_dir: dir
  } do
    src = "#{dir}/src"
    dest = "#{dir}/dest"
    File.mkdir_p!("#{src}/nested")
    File.mkdir_p!("#{dest}/backups")
    File.write!("#{src}/nested/backups", "ordinary file")
    File.write!("#{src}/debug.log", "skip")
    File.write!("#{dest}/.env", "protected")
    File.write!("#{dest}/backups/db", "keep")
    File.write!("#{dest}/old", "delete")

    config = %{
      deploy_dir: dest,
      vps_host: "fixture.invalid",
      vps_user: "demo",
      excludes: Rsync.excludes(%{extra_excludes: ["backups/", "*.log"]})
    }

    assert "nested/backups" in Preview.scan!(src, config, :missing).new
    local = fn opts -> List.replace_at(Rsync.args(src, config, opts), -1, dest <> "/") end
    assert {output, 0} = System.cmd("rsync", local.(dry_run: true))
    changes = Preview.parse(output, :existing)
    assert changes.deleted == ["old"]
    assert File.exists?("#{dest}/old")
    assert {_, 0} = System.cmd("rsync", local.([]))
    assert File.read!("#{dest}/.env") == "protected"
    assert File.read!("#{dest}/backups/db") == "keep"
    assert File.read!("#{dest}/nested/backups") == "ordinary file"
    refute File.exists?("#{dest}/old")
    refute File.exists?("#{dest}/debug.log")
  end
end
