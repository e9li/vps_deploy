defmodule VpsDeploy.Preview do
  @moduledoc false
  alias VpsDeploy.{Remote, Validation}

  def destination!(config) do
    Remote.find_executable!("ssh")
    Remote.find_executable!("rsync")

    probe =
      Validation.destination_probe(config.deploy_dir) <>
        """
        if [ -d "$target" ]; then
          echo VPS_DEPLOY_EXISTS
        elif [ -n "$suffix" ] && [ -x "$parent" ] && [ -w "$parent" ]; then
          command -v rsync >/dev/null 2>&1 || { echo "rsync missing on server"; exit 1; }
          echo VPS_DEPLOY_MISSING
        else
          echo "Cannot create or inspect deployment directory"
          exit 1
        fi
        """

    case Remote.ssh_capture(config, probe) do
      {:ok, out} ->
        case out |> String.split("\n", trim: true) |> List.last() do
          "VPS_DEPLOY_EXISTS" -> :existing
          "VPS_DEPLOY_MISSING" -> :missing
          _ -> Mix.raise("Preview aborted: could not determine destination state")
        end

      {:error, code, out} ->
        Mix.raise(
          "Preview aborted: SSH or destination check failed (exit #{code}): #{String.slice(out, 0, 200)}"
        )
    end
  end

  def scan!(project_root, config, destination) do
    args = Remote.rsync_args(project_root, config, dry_run: true)

    # A first install can lack several parent directories. Scan against an
    # absent local destination so the preview never needs a remote mkdir.
    args =
      if destination == :missing do
        empty =
          Path.join(
            System.tmp_dir!(),
            "vps_deploy_preview_#{System.pid()}_#{System.unique_integer([:positive])}"
          )

        unless File.lstat(empty) == {:error, :enoent},
          do: Mix.raise("Cannot preview an empty directory")

        List.replace_at(args, -1, empty <> "/")
      else
        args
      end

    case Remote.run("rsync", args, into: "") do
      {:ok, output} ->
        parse(output, destination)

      {:error, code, output} ->
        Mix.raise("Deployment preview found problems: rsync failed (exit #{code}).\n#{output}")
    end
  end

  # GNU rsync uses 11 columns; openrsync uses 9. Keep diagnostics visible.
  def parse(output, destination) do
    output
    |> String.split("\n", trim: true)
    |> Enum.map(&classify(&1, destination))
    |> Enum.reject(&is_nil/1)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp classify("*deleting   " <> rest, _), do: {:deleted, rest}
  defp classify("*deleting " <> rest, _), do: {:deleted, rest}
  defp classify("deleting " <> path, _), do: {:deleted, path}

  defp classify(line, destination) do
    case Regex.run(~r/^([<>ch.][fdLDS])([^\s]{7,9}) (.*)$/, line) do
      [_, _, _, "./"] ->
        nil

      [_, _, attrs, path] ->
        if destination == :missing or String.starts_with?(attrs, "+"),
          do: {:new, path},
          else: {:modified, path}

      nil ->
        unless line =~
                 ~r/^(Transfer starting:|sending (incremental )?file list|building file list|sent \d|total size is |created directory )/ do
          {:details, line}
        end
    end
  end
end
