defmodule VpsDeploy.ExclusionsTest do
  use ExUnit.Case, async: true
  alias VpsDeploy.{Exclusions, Rsync}

  test "defaults keep their original order and safety rules" do
    assert Rsync.excludes(%{}) == VpsDeploy.merge_excludes(nil)
    assert Rsync.excludes(%{excludes: []}) == Rsync.safety_excludes()

    assert_raise RuntimeError, ~r/disabled_default_excludes/, fn ->
      Rsync.excludes(%{disabled_default_excludes: "docs"})
    end

    for protected <- Rsync.safety_excludes() do
      assert protected in Rsync.excludes(%{disabled_default_excludes: [protected]})

      assert_raise Mix.Error, ~r/protected exclusion/, fn ->
        Exclusions.plan(%{}, :remove, ["docs", protected])
      end
    end
  end

  test "disable and restore defaults without freezing the list or keeping duplicates" do
    opts = %{extra_excludes: ["docs", "docs", "*.log"]}
    plan = Exclusions.plan(opts, :remove, ["docs", "docs", "missing"])
    assert plan.updated == %{extra_excludes: ["*.log"], disabled_default_excludes: ["docs"]}
    assert plan.confirm == ["docs"]
    assert plan.skipped == ["missing"]
    assert "docs" not in Rsync.excludes(plan.updated)
    assert "priv/uploads" in Rsync.excludes(plan.updated)
    assert Exclusions.resolve(plan.updated).disabled == ["docs"]
    restore = Exclusions.plan(plan.updated, :add, ["docs", "test.log", "*.log"])
    assert restore.restored == ["docs"]
    assert restore.updated.extra_excludes == ["*.log", "test.log"]
    assert "docs" in Rsync.excludes(restore.updated)
  end

  test "custom base can become empty and remains a replacement" do
    opts = %{excludes: ["cache"], extra_excludes: ["cache", "data"]}
    plan = Exclusions.plan(opts, :remove, ["cache"])
    assert plan.confirm == ["cache"]
    assert plan.updated == %{excludes: [], extra_excludes: ["data"]}
    assert Rsync.excludes(plan.updated) == Rsync.safety_excludes() ++ ["data"]

    assert Exclusions.plan(plan.updated, :add, ["docs"]).updated.extra_excludes == [
             "data",
             "docs"
           ]
  end

  test "batch validation and exact names" do
    assert_raise RuntimeError, ~r/clears rsync protections/, fn ->
      Rsync.excludes(%{extra_excludes: ["!"]})
    end

    for value <- ["", " \t", "foo\n", "../outside", "priv/../outside", <<0>>, "!"] do
      assert_raise Mix.Error, ~r/Invalid exclusion/, fn ->
        Exclusions.plan(%{}, :add, ["ok", value])
      end
    end

    names = ["data", "data/", "Data/", "/data/", "one two", "priv/cache/*.json"]
    assert Exclusions.plan(%{}, :add, names ++ names).updated.extra_excludes == names
  end
end
