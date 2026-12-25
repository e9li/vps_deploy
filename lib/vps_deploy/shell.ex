defmodule VpsDeploy.Shell do
  @moduledoc false

  @spec shell_quote(String.t()) :: String.t()
  def shell_quote(value) when is_binary(value) do
    "'" <> String.replace(value, "'", "'\"'\"'") <> "'"
  end

  def display_arg(arg) do
    if arg =~ ~r/\A[a-zA-Z0-9_@%+=:,\.\/-]+\z/, do: arg, else: shell_quote(arg)
  end
end
