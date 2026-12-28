defmodule Mix.Tasks.Deploy.CLI do
  @moduledoc false

  def log_step(msg) do
    Mix.shell().info(IO.ANSI.format([:blue, "==> ", :reset, msg]))
  end

  def log_success(msg) do
    Mix.shell().info(IO.ANSI.format([:green, "✓ ", msg, :reset]))
  end

  def log_warn(msg) do
    Mix.shell().info(IO.ANSI.format([:yellow, "! ", msg, :reset]))
  end

  def log_error(msg) do
    Mix.shell().info(IO.ANSI.format([:red, "✗ ", msg, :reset]))
  end

  def confirm?(message) do
    case IO.gets("#{message} [y/N]: ") do
      answer when is_binary(answer) -> String.downcase(String.trim(answer)) in ["y", "yes"]
      _ -> false
    end
  end

  def parse_deploy_args!(args, strict \\ []) do
    {opts, rest, invalid} = OptionParser.parse(args, strict: strict)

    if invalid != [] do
      Mix.raise("Invalid option(s): " <> Enum.map_join(invalid, ", ", &elem(&1, 0)))
    end

    if rest != [] do
      Mix.raise("Unknown arguments: #{Enum.join(rest, " ")}")
    end

    opts
  end

  def short(text) do
    text
    |> to_string()
    |> String.trim()
    |> String.replace(~r/\s+/, " ")
    |> String.slice(0, 200)
  end
end
