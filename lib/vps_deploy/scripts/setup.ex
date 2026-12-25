defmodule VpsDeploy.Scripts.Setup do
  @moduledoc false
  alias VpsDeploy.{Sudoers, Systemd}

  def script(config, opts) do
    rules = Sudoers.install(config.vps_user, config.service_name)
    files = if opts[:unit], do: [rules, Systemd.install(config, opts)], else: [rules]
    render(files, opts)
  end

  def ssh_args(user, host, script) do
    command = if user == "root", do: "bash", else: "sudo bash"

    ["-t" | VpsDeploy.Remote.ssh_connect_args(user, host)] ++
      ["#{command} -c #{VpsDeploy.Shell.shell_quote(script)}"]
  end

  # Stage on the destination filesystem. Validate every file before replacing any.
  def render(files, opts) do
    preparations =
      Enum.map_join(files, "\n", fn {path, prepare, _} ->
        """
        target=#{VpsDeploy.Shell.shell_quote(path)}
        if [ -L "$target" ] || { [ -e "$target" ] && [ ! -f "$target" ]; }; then
          echo "Refusing symlink or non-file $target"; exit 1
        fi
        stage=$(mktemp -d "$(dirname "$target")/.vps_deploy.XXXXXXXX")
        stages+=("$stage")
        targets+=("$target")
        candidate="$stage/candidate"
        #{prepare}
        if [ -e "$target" ] && ! cmp -s "$target" "$candidate"; then
          diff -u "$target" "$candidate" | sed -E 's/^([+- ] *Environment=).*/\\1[redacted]/' || true
          #{if opts[:force], do: ":", else: "echo 'Review changes; retry with --force to replace existing files.'; exit 1"}
        fi
        """
      end)

    """
    #!/bin/bash
    set -e
    stages=()
    targets=()
    trap 'for stage in "${stages[@]}"; do rm -rf -- "$stage"; done' EXIT
    #{preparations}
    for i in "${!targets[@]}"; do
      target=${targets[$i]}
      candidate=${stages[$i]}/candidate
      if [ -e "$target" ]; then
        if cmp -s "$target" "$candidate"; then continue; fi
        backup=$(mktemp "$target.bak.XXXXXXXX")
        cp -p "$target" "$backup"
        echo "Backup: $backup"
      fi
      mv -f "$candidate" "$target"
      echo "Installed $target"
    done
    #{Enum.map_join(files, "\n", &elem(&1, 2))}
    """
  end
end
