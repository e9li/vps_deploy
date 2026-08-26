defmodule Mix.Tasks.Deploy.CLI do
  @moduledoc false

  def log_step(msg) do
    Mix.shell().info([IO.ANSI.blue(), "==> ", IO.ANSI.reset(), msg])
  end

  def log_success(msg) do
    Mix.shell().info([IO.ANSI.green(), "✓ ", msg, IO.ANSI.reset()])
  end

  def log_warn(msg) do
    Mix.shell().info([IO.ANSI.yellow(), "! ", msg, IO.ANSI.reset()])
  end

  def log_error(msg) do
    Mix.shell().info([IO.ANSI.red(), "✗ ", msg, IO.ANSI.reset()])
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
