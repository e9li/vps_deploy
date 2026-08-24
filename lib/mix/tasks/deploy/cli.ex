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

  def parse_deploy_args!(args, extra_strict \\ []) do
    {opts, rest, invalid} =
      OptionParser.parse(args, strict: Keyword.merge([dry_run: :boolean], extra_strict))

    if invalid != [] do
      Mix.raise("Invalid option: #{inspect(invalid)}")
    end

    if rest != [] do
      Mix.raise("Unknown arguments: #{Enum.join(rest, " ")}")
    end

    opts
  end
end
