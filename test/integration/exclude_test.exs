defmodule VpsDeploy.ExcludeTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Mix.Tasks.Deploy.{Exclude, Init}

  @moduletag :tmp_dir
  @path "config/config.exs"

  setup %{tmp_dir: dir} do
    original = File.cwd!()
    previous = Application.get_all_env(:vps_deploy)
    path = System.get_env("PATH")
    File.mkdir!(Path.join(dir, "config"))
    File.cd!(dir)
    File.write!(@path, "import Config\n")
    with_io("demo\n\n\nfixture.invalid\n\nn\n\ny\n", fn -> Init.run([]) end)
    # The task should work even on a machine without SSH or rsync.
    System.put_env("PATH", dir)

    on_exit(fn ->
      System.put_env("PATH", path)
      File.cd!(original)
      load(previous)
    end)

    reload()
  end

  defp load(opts) do
    for {key, _} <- Application.get_all_env(:vps_deploy),
        do: Application.delete_env(:vps_deploy, key)

    for {key, value} <- opts, do: Application.put_env(:vps_deploy, key, value)
    :ok
  end

  # Simulate a new Mix invocation using the generated fixture.
  defp reload, do: load(Config.Reader.read!(@path)[:vps_deploy])

  defp run_task(args, input \\ "") do
    {_, out} = with_io(input, fn -> Exclude.run(args) end)
    reload()
    out
  end

  test "init, add, list, remove and deploy share one effective list" do
    patterns = [
      "backups/",
      "priv/data/",
      "secrets.json",
      "*.log",
      "private documents/",
      "/root.txt"
    ]

    assert run_task(["add" | patterns ++ ["backups/"]]) =~ "Added 6 exclusions"
    out = run_task([])
    assert out == run_task(["list"])
    assert out =~ "Default exclusions (14)"
    assert out =~ "Custom exclusions (6)"
    assert out =~ "Protected exclusions (4)"
    assert out =~ "Total: 24 active exclusions"
    for pattern <- patterns, do: assert(pattern in VpsDeploy.config().excludes)
    original = File.read!(@path)
    assert run_task(["add", "*.log"]) =~ "Already excluded"
    assert run_task(["remove", "backups"]) =~ "not found"
    assert File.read!(@path) == original
    assert run_task(["remove" | patterns]) =~ "mix deploy --dry-run"
    assert VpsDeploy.config().excludes == VpsDeploy.merge_excludes(nil)
  end

  test "one confirmation covers the entire batch; adding defaults restores them" do
    original = File.read!(@path)
    assert run_task(~w(remove _build docs), "\n") =~ "downtime"
    assert File.read!(@path) == original
    assert run_task(~w(remove _build docs), "y\n") =~ "Disabled 2 default exclusions"
    assert run_task([]) =~ "Disabled default exclusions (2)"
    refute "_build" in VpsDeploy.config().excludes
    assert VpsDeploy.Config.unknown_options() == []
    assert run_task(~w(add _build docs), "") =~ "Restored 2 default exclusions"
    assert VpsDeploy.config().excludes == VpsDeploy.merge_excludes(nil)
    refute File.read!(@path) =~ "extra_excludes"
  end

  test "custom base remains explicitly empty after confirmed removal" do
    File.write!(@path, "import Config\nconfig :vps_deploy, excludes: [\"cache/\"]")
    reload()
    assert run_task([]) =~ "replace the default list"
    assert run_task(~w(remove cache/), "yes\n") =~ "custom base"
    assert File.read!(@path) =~ "excludes: []"
    assert run_task(~w(add -- -dash)) =~ "Added 1 exclusion"
    assert run_task([]) =~ "  -dash"
  end

  test "invalid and protected requests never write, even for mixed batches" do
    original = File.read!(@path)

    for args <- [
          ~w(add),
          ~w(remove),
          ~w(bad),
          ~w(add --oops),
          ~w(list foo),
          ~w(remove docs .env),
          ~w(add ok ../unsafe)
        ] do
      assert_raise Mix.Error, fn -> run_task(args, "y\n") end
      assert File.read!(@path) == original
    end
  end
end
