defmodule VpsDeploy.ConfigEditorTest do
  use ExUnit.Case, async: false
  alias VpsDeploy.ConfigEditor
  @moduletag :tmp_dir
  @path "config/config.exs"

  setup %{tmp_dir: dir} do
    original = File.cwd!()
    File.mkdir!(Path.join(dir, "config"))
    File.cd!(dir)
    on_exit(fn -> File.cd!(original) end)
    :ok
  end

  test "updates only literal lists and preserves custom code, imports and comments" do
    source = ~S'''
    import Config
    # config :vps_deploy, extra_excludes: ["ignore"]
    config :demo, title: "Grüezi"
    config :vps_deploy,
      app_name: "demo", # keep
      remote_script: """
      echo "custom"
      """,
      extra_excludes: [
        "cache"
      ] # outside
    import_config "#{config_env()}.exs"
    '''

    File.write!(@path, source)
    File.chmod!(@path, 0o640)
    editor = ConfigEditor.read!(%{extra_excludes: ["cache"]})

    opts = %{
      extra_excludes: ["cache", ~S(quo"te), ~S(#{hello}), "🎉", "a\\b"],
      disabled_default_excludes: ["docs"]
    }

    ConfigEditor.write!(editor, opts)
    updated = File.read!(@path)
    assert updated =~ ~S|import_config "#{config_env()}.exs"|
    assert updated =~ ~S(echo "custom")
    assert updated =~ ~S(# config :vps_deploy, extra_excludes: ["ignore"])
    assert updated =~ "# outside"
    assert updated =~ "# keep"
    assert ConfigEditor.read!(opts).opts == opts
    assert Bitwise.band(File.stat!(@path).mode, 0o777) == 0o640
  end

  test "comments inside a list survive adding and removing patterns" do
    File.write!(@path, """
    config :vps_deploy,
      extra_excludes: [
        # keep this note
        "one", # more detail
        "two"
      ]
    """)

    before = %{extra_excludes: ["one", "two"]}
    after_add = %{extra_excludes: ["one", "two", "three"]}
    ConfigEditor.write!(ConfigEditor.read!(before), after_add)
    ConfigEditor.write!(ConfigEditor.read!(after_add), %{extra_excludes: ["two", "three"]})
    assert File.read!(@path) =~ "# keep this note"
    assert File.read!(@path) =~ "# more detail"
    refute File.read!(@path) =~ "one"
  end

  test "single line and empty lists, Unicode and CRLF" do
    source = "config :vps_deploy, app_name: \"é\", excludes: [\"x\"], extra_excludes: []\r\n"
    File.write!(@path, source)
    editor = ConfigEditor.read!(%{excludes: ["x"], extra_excludes: []})
    ConfigEditor.write!(editor, %{excludes: [], extra_excludes: ["dir/"]})

    assert File.read!(@path) ==
             "config :vps_deploy, app_name: \"é\", excludes: [], extra_excludes: [\"dir/\"]\r\n"
  end

  test "rejects missing, dynamic, ambiguous and overridden configurations" do
    assert_raise Mix.Error, ~r/deploy.init/, fn -> ConfigEditor.read!(%{}) end

    for source <- [
          "import Config\n",
          "config :vps_deploy, extra_excludes: raise(\"do not evaluate\")",
          "config :vps_deploy, extra_excludes: [name]",
          "config :vps_deploy, extra_excludes: [",
          "config :vps_deploy, extra_excludes: []\nconfig :vps_deploy, excludes: []",
          "config :vps_deploy, excludes: [], excludes: []",
          "if true, do: config(:vps_deploy, excludes: [])",
          "config :vps_deploy, extra_excludes: [\"different\"]"
        ] do
      File.write!(@path, source)
      assert_raise Mix.Error, fn -> ConfigEditor.read!(%{}) end
      assert File.read!(@path) == source
    end
  end

  test "concurrent changes leave no temporary files and preserve the newer version" do
    File.write!(@path, "config :vps_deploy, app_name: \"test\"")
    editor = ConfigEditor.read!(%{})
    File.write!(@path, "config :vps_deploy, app_name: \"demo\"")

    assert_raise Mix.Error, ~r/changed during editing/, fn ->
      ConfigEditor.write!(editor, %{extra_excludes: ["cache"]})
    end

    assert File.read!(@path) =~ "demo"
    assert File.ls!("config") == ["config.exs"]
  end
end
