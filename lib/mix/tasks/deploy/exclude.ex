defmodule Mix.Tasks.Deploy.Exclude do
  @shortdoc "Lists, adds or removes deployment exclusions locally"
  @moduledoc """
  Manage rsync patterns in `config/config.exs` without connecting to the VPS.

      mix deploy.exclude
      mix deploy.exclude list
      mix deploy.exclude add backups/ secrets.json "*.log"
      mix deploy.exclude remove backups/ secrets.json "*.log"
      mix deploy.exclude remove docs
      mix deploy.exclude add docs

  Quote wildcards and paths with spaces. A trailing slash matches directories only;
  a leading slash anchors the pattern to the project root. Removal uses the exact
  listed pattern. Use `--` before names beginning with a dash.

  Removing a default or custom base pattern asks for confirmation. Adding a
  disabled default restores it. Protected patterns cannot be removed. Review
  pending transfers and deletions with `mix deploy --dry-run`.
  """
  use Mix.Task
  alias Mix.Tasks.Deploy.CLI
  alias VpsDeploy.{ConfigEditor, Exclusions}

  @impl Mix.Task
  def run([]), do: run(["list"])

  def run(["list"]) do
    opts = settings()

    if opts == %{},
      do: Mix.raise("No :vps_deploy configuration found. Run mix deploy.init first.")

    groups = Exclusions.resolve(opts)
    CLI.log_step("Deployment exclusions")
    if groups.replaced?, do: CLI.log_warn("Custom excludes replace the default list.")
    section("Default exclusions", groups.defaults)
    section("Custom exclusions", groups.custom)
    section("Disabled default exclusions", groups.disabled)
    section("Protected exclusions", groups.protected)

    Mix.shell().info(
      "\nTotal: #{length(groups.active)} active exclusions\nConfiguration: config/config.exs"
    )
  end

  def run([command | args]) when command in ["add", "remove"] do
    {_, patterns, invalid} = OptionParser.parse(args, strict: [])
    if invalid != [], do: Mix.raise("Invalid option: #{elem(hd(invalid), 0)}")

    if patterns == [],
      do:
        Mix.raise(
          "Please specify at least one exclusion.\nUsage: mix deploy.exclude #{command} <pattern> [patterns...]"
        )

    action = if command == "add", do: :add, else: :remove
    editor = ConfigEditor.read!(settings())
    plan = Exclusions.plan(editor.opts, action, patterns)
    CLI.log_step("Updating deployment exclusions")

    for name <- plan.skipped do
      CLI.log_warn(
        if action == :add, do: "Already excluded: #{name}", else: "Exclusion not found: #{name}"
      )
    end

    cond do
      plan.changes == [] ->
        CLI.log_success("No changes required")

      plan.confirm != [] and not confirm?(plan.confirm, editor.opts) ->
        Mix.shell().info("Cancelled. Nothing was changed.")

      true ->
        ConfigEditor.write!(editor, plan.updated)
        report(action, plan, editor.opts)
    end
  end

  def run(args),
    do:
      Mix.raise(
        "Invalid arguments: #{Enum.join(args, " ")}\nUsage: mix deploy.exclude [list | add <patterns...> | remove <patterns...>]"
      )

  defp settings, do: Map.new(Application.get_all_env(:vps_deploy))

  defp section(title, patterns) do
    Mix.shell().info("\n#{title} (#{length(patterns)})")
    if patterns == [], do: Mix.shell().info("  None")
    Enum.each(patterns, &Mix.shell().info("  #{&1}"))
  end

  defp confirm?(patterns, opts) do
    origin = if opts[:excludes], do: "custom base", else: "default"

    for pattern <- patterns do
      CLI.log_warn("Removing #{origin} exclusion: #{pattern}")

      case String.trim(pattern, "/") do
        "_build" ->
          CLI.log_warn("The live release may be deleted, causing downtime.")

        "deps" ->
          CLI.log_warn("Server dependencies may be replaced.")

        ".git" ->
          CLI.log_warn("Repository history and metadata may be uploaded.")

        path when path in ["priv/uploads", "priv/static/uploads", "priv/static/files"] ->
          CLI.log_warn("Server files or user uploads may be deleted.")

        _ ->
          :ok
      end
    end

    CLI.log_warn("rsync --delete may overwrite or delete matching files on the VPS.")
    CLI.confirm?("Continue?")
  end

  defp report(action, plan, opts) do
    sign = if action == :add, do: "+", else: "-"
    Enum.each(plan.changes, &Mix.shell().info("  #{sign} #{&1}"))
    disabled = if opts[:excludes], do: [], else: plan.confirm
    count("Restored", plan.restored, "default exclusion")
    count("Disabled", disabled, "default exclusion")

    count(
      if(action == :add, do: "Added", else: "Removed"),
      plan.changes -- (disabled ++ plan.restored),
      "exclusion"
    )

    count("Skipped", plan.skipped, "exclusion")
    CLI.log_success("Updated config/config.exs")

    if action == :remove do
      CLI.log_warn(
        "Previously excluded files may be overwritten or deleted on the VPS.\n  Preview changes with: mix deploy --dry-run"
      )
    end
  end

  defp count(_, [], _), do: :ok

  defp count(verb, items, noun),
    do:
      CLI.log_success(
        "#{verb} #{length(items)} #{noun}#{if length(items) != 1, do: "s", else: ""}"
      )
end
