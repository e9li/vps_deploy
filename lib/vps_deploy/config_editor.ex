defmodule VpsDeploy.ConfigEditor do
  @moduledoc false
  alias VpsDeploy.Exclusions

  @path "config/config.exs"
  @unsafe "Cannot safely update deployment exclusions. Use a single top-level config :vps_deploy block with literal string lists, or edit config/config.exs manually."

  def read!(effective) do
    unless File.exists?(@path), do: missing!()
    stat = File.lstat!(@path)
    if stat.type != :regular, do: Mix.raise(@unsafe)
    source = File.read!(@path)
    parsed = parse!(source)

    if Map.take(effective, Exclusions.keys()) != parsed.opts do
      Mix.raise(
        "Exclusions differ from config/config.exs. Check environment overrides and edit manually."
      )
    end

    Map.merge(parsed, %{source: source, stat: stat})
  end

  def write!(editor, updated) do
    candidate = edit(editor, updated)
    verified = parse!(candidate)

    unless verified.opts == updated and verified.other == editor.other do
      Mix.raise(@unsafe)
    end

    if candidate != editor.source, do: replace!(editor, candidate)
  end

  defp missing!, do: Mix.raise("No :vps_deploy configuration found. Run mix deploy.init first.")

  # Keep source positions for list literals and keyword keys. Never evaluate the file.
  defp parse!(source) do
    {ast, comments} =
      Code.string_to_quoted_with_comments!(source,
        columns: true,
        token_metadata: true,
        literal_encoder: &{:ok, {:__block__, &2, [&1]}}
      )

    {other, blocks} =
      Macro.prewalk(ast, [], fn
        {:config, meta, [{:__block__, _, [:vps_deploy]} = app, fields]} = call, acc
        when is_list(fields) and fields != [] ->
          unrelated = Enum.reject(fields, &(key(&1) in Exclusions.keys()))
          {{:config, meta, [app, unrelated]}, [call | acc]}

        {:config, _, [{:__block__, _, [:vps_deploy]} | _]}, _ ->
          Mix.raise(@unsafe)

        node, acc ->
          {node, acc}
      end)

    case blocks do
      [] ->
        missing!()

      [call] ->
        unless ast == call or (match?({:__block__, _, _}, ast) and call in elem(ast, 2)),
          do: Mix.raise(@unsafe)

      _ ->
        Mix.raise(@unsafe)
    end

    [{:config, _, [_, fields]}] = blocks
    {{:__block__, first, _}, _} = hd(fields)
    selected = Enum.filter(fields, &(key(&1) in Exclusions.keys()))
    lists = Map.new(selected, &list!/1)
    if map_size(lists) != length(selected), do: Mix.raise(@unsafe)

    %{
      first: first,
      lists: lists,
      comments: comments,
      opts: Map.new(lists, fn {key, list} -> {key, Enum.map(list.items, &elem(&1, 1))} end),
      other: Macro.prewalk(other, &Macro.update_meta(&1, fn _ -> [] end))
    }
  rescue
    e in [SyntaxError, TokenMissingError, MismatchedDelimiterError] ->
      Mix.raise("Invalid config/config.exs: #{Exception.message(e)}")
  end

  defp key({{:__block__, _, [name]}, _}) when is_atom(name), do: name
  defp key(_), do: Mix.raise(@unsafe)

  defp list!({_, {:__block__, meta, [items]}} = field) when is_list(items) do
    unless meta[:closing], do: Mix.raise(@unsafe)

    entries =
      Enum.map(items, fn
        {:__block__, position, [value]} when is_binary(value) -> {position, value}
        _ -> Mix.raise(@unsafe)
      end)

    {key(field), %{meta: meta, items: entries}}
  end

  defp list!(_), do: Mix.raise(@unsafe)

  defp edit(editor, updated) do
    lines = String.split(editor.source, "\n")
    changes = for key <- Exclusions.keys(), updated[key] != editor.opts[key], do: key
    {existing, new} = Enum.split_with(changes, &Map.has_key?(editor.lists, &1))
    newline = if String.contains?(editor.source, "\r\n"), do: "\r\n", else: "\n"

    edits =
      for key <- existing do
        %{meta: meta, items: items} = editor.lists[key]
        start = offset(lines, meta)
        stop = offset(lines, meta[:closing])

        comments =
          Enum.filter(
            editor.comments,
            &(position(&1) > position(meta) and position(&1) < position(meta[:closing]))
          )

        replacement =
          if comments == [] do
            render(updated[key])
          else
            commented_list(items, updated[key], comments, meta[:closing], newline)
          end

        {start, stop + 1, replacement}
      end

    at = offset(lines, editor.first)
    indent = String.duplicate(" ", editor.first[:column] - 1)
    prefix = String.slice(Enum.at(lines, editor.first[:line] - 1), 0, editor.first[:column] - 1)
    separator = if String.trim(prefix) == "", do: "," <> newline <> indent, else: ", "
    insert = Enum.map_join(new, "", &"#{&1}: #{render(updated[&1])}#{separator}")

    [{at, at, insert} | edits]
    |> Enum.sort(:desc)
    |> Enum.reduce(editor.source, fn {start, stop, replacement}, source ->
      binary_part(source, 0, start) <>
        replacement <> binary_part(source, stop, byte_size(source) - stop)
    end)
  end

  defp render(values),
    do: inspect(values, limit: :infinity, printable_limit: :infinity, binaries: :as_strings)

  defp position(meta), do: {meta[:line], meta[:column]}

  # Keep comments in source order alongside surviving items. New patterns
  # always follow the existing ones. The reparse above checks the result.
  defp commented_list(items, updated, comments, closing, newline) do
    kept =
      for {meta, value} <- items, value in updated, do: {position(meta), render(value) <> ","}

    notes = for comment <- comments, do: {position(comment), comment.text}
    added = updated -- Enum.map(items, &elem(&1, 1))

    rows =
      Enum.map(Enum.sort(kept ++ notes), &elem(&1, 1)) ++ Enum.map(added, &(render(&1) <> ","))

    indent = String.duplicate(" ", closing[:column] - 1)
    "[" <> newline <> Enum.map_join(rows, "", &(indent <> "  " <> &1 <> newline)) <> indent <> "]"
  end

  defp offset(lines, meta) do
    {before, [line | _]} = Enum.split(lines, meta[:line] - 1)

    Enum.reduce(before, 0, &(byte_size(&1) + 1 + &2)) +
      byte_size(String.slice(line, 0, meta[:column] - 1))
  end

  defp replace!(editor, candidate) do
    tmp = @path <> ".#{System.pid()}.#{System.unique_integer([:positive])}.tmp"
    File.write!(tmp, "", [:exclusive])

    try do
      File.chmod!(tmp, 0o600)
      File.write!(tmp, candidate)
      File.chmod!(tmp, Bitwise.band(editor.stat.mode, 0o7777))

      attrs = [:type, :inode, :mode, :mtime, :size]

      if Map.take(File.lstat!(@path), attrs) != Map.take(editor.stat, attrs) or
           File.read!(@path) != editor.source do
        Mix.raise("config/config.exs changed during editing. Please retry.")
      end

      File.rename!(tmp, @path)
    after
      File.rm(tmp)
    end
  end
end
