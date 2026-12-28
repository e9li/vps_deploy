defmodule VpsDeploy.Exclusions do
  @moduledoc false
  alias VpsDeploy.{Rsync, Validation}

  @keys [:excludes, :extra_excludes, :disabled_default_excludes]
  def keys, do: @keys

  # Listing and deployment must use precisely the same ordering and protections.
  def resolve(opts) do
    protected = Rsync.safety_excludes()
    defaults = Rsync.default_excludes() -- protected
    replaced? = not is_nil(opts[:excludes])
    disabled = patterns(opts, :disabled_default_excludes)
    extra = patterns(opts, :extra_excludes)
    base = if replaced?, do: patterns(opts, :excludes), else: defaults -- Enum.uniq(disabled)
    active = Rsync.merge_excludes(base ++ extra)
    inherited = if replaced?, do: [], else: base

    %{
      active: active,
      protected: protected,
      defaults: inherited,
      custom: (active -- protected) -- inherited,
      disabled:
        if(replaced?, do: [], else: Enum.filter(defaults, &(&1 in disabled and &1 not in active))),
      replaced?: replaced?
    }
  end

  defp patterns(opts, key), do: Validation.patterns!(Map.get(opts, key, []), key)

  def plan(opts, action, patterns) do
    patterns = Enum.uniq(patterns)

    Enum.each(patterns, &validate_pattern!/1)

    current = resolve(opts)

    if action == :remove do
      if protected = Enum.find(patterns, &(&1 in current.protected)) do
        Mix.raise("Cannot remove protected exclusion: #{protected}")
      end
    end

    {present, absent} = Enum.split_with(patterns, &(&1 in current.active))
    {changes, skipped} = if action == :add, do: {absent, present}, else: {present, absent}

    base = if current.replaced?, do: opts.excludes, else: current.defaults
    confirm = if action == :remove, do: Enum.filter(changes, &(&1 in base)), else: []
    restored = Enum.filter(changes, &(&1 in current.disabled))

    updated =
      case action do
        :add ->
          opts
          |> remove(:disabled_default_excludes, restored)
          |> append(:extra_excludes, changes -- restored)

        :remove ->
          opts
          |> remove(:extra_excludes, changes)
          |> remove(:excludes, changes)
          |> append(:disabled_default_excludes, if(current.replaced?, do: [], else: confirm))
      end

    %{updated: updated, changes: changes, skipped: skipped, confirm: confirm, restored: restored}
  end

  defp validate_pattern!(pattern) do
    if String.trim(pattern) == "" or pattern =~ ~r/[\x00-\x1f\x7f]/ or pattern == "!" or
         ".." in String.split(pattern, "/") do
      Mix.raise("Invalid exclusion: #{inspect(pattern)}")
    end
  end

  defp remove(opts, key, patterns) do
    if Map.has_key?(opts, key) do
      Map.update!(opts, key, &Enum.reject(&1, fn item -> item in patterns end))
    else
      opts
    end
  end

  defp append(opts, _, []), do: opts
  defp append(opts, key, patterns), do: Map.update(opts, key, patterns, &(&1 ++ patterns))
end
