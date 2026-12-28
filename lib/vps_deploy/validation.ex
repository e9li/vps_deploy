defmodule VpsDeploy.Validation do
  @moduledoc false
  @roots ~w(/ /bin /boot /dev /etc /home /lib /lib64 /media /mnt /opt /proc /root /run /sbin /srv /sys /tmp /usr /var /var/www)
  @names %{
    app_name: ~r/\A[a-zA-Z0-9_][a-zA-Z0-9_.-]*\z/,
    service_name: ~r/\A[a-zA-Z0-9_][a-zA-Z0-9_@.-]*\z/,
    vps_user: ~r/\A[a-zA-Z0-9_][a-zA-Z0-9_.-]*\z/,
    vps_host: ~r/\A(?:[a-zA-Z0-9_][a-zA-Z0-9_.-]*|[a-fA-F0-9:]*:[a-fA-F0-9:]*:[a-fA-F0-9:.]*)\z/,
    migrate_module: ~r/\A[A-Z]\w*(?:\.[A-Z]\w*)*\z/
  }

  def text!(value, field) do
    value =
      if is_atom(value) and value not in [nil, false, true], do: to_string(value), else: value

    unless is_binary(value) and String.trim(value) != "" and not (value =~ ~r/[\x00-\x1f\x7f]/) do
      raise "vps_deploy: :#{field} must be non-empty text without control characters"
    end

    value
  end

  def name!(value, field) do
    value = text!(value, field)
    unless value =~ Map.fetch!(@names, field), do: raise("vps_deploy: invalid :#{field}")
    value
  end

  def dir!(value) do
    dir = text!(value, :deploy_dir) |> String.trim_trailing("/")

    if not (dir =~ ~r/\A\/[a-zA-Z0-9_.+@\/-]+\z/) or dir in @roots or
         dir =~ ~r{\A/home/[^/]+\z} or String.contains?(dir, "//") or
         Enum.any?(String.split(dir, "/"), &(&1 in [".", ".."])) do
      raise "vps_deploy: unsafe :deploy_dir; use an absolute dedicated application directory such as /srv/my_app"
    end

    dir
  end

  # Resolve the nearest existing parent without creating anything (also used by dry-run).
  def destination_probe(dir) do
    """
    target=#{VpsDeploy.Shell.shell_quote(dir)}
    parent=$target
    suffix=''
    while [ ! -d "$parent" ]; do
      if [ -e "$parent" ] || [ -L "$parent" ]; then echo "Invalid deployment directory: $parent"; exit 1; fi
      suffix="/${parent##*/}$suffix"
      parent=${parent%/*}
      parent=${parent:-/}
    done
    base=$(CDPATH='' cd -P "$parent" && pwd -P) || exit 1
    home=$(CDPATH='' cd -P "$HOME" && pwd -P) || exit 1
    resolved=${base%/}$suffix
    case "$resolved" in
      ''|"$home"|#{Enum.join(@roots, "|")}) echo "Unsafe deployment directory: $target"; exit 1 ;;
      /home/*/*) ;;
      /home/*) echo "Refusing home directory: $target"; exit 1 ;;
    esac
    """
  end

  def boolean!(nil, _, default), do: default
  def boolean!(value, _, _) when is_boolean(value), do: value
  def boolean!(_, field, _), do: raise("vps_deploy: :#{field} must be true or false")

  def choice!(nil, _, [default | _]), do: default

  def choice!(value, field, allowed) do
    unless value in allowed, do: raise("vps_deploy: :#{field} must be one of #{inspect(allowed)}")
    value
  end

  def seconds!(nil, _, default), do: default
  def seconds!(n, _, _) when is_integer(n) and n > 0 and n <= 86_400, do: n

  def seconds!(_, field, _),
    do: raise("vps_deploy: :#{field} must be an integer from 1 to 86400 seconds")

  def health_path!(nil), do: nil

  def health_path!(path) do
    unless is_binary(path) and not (path =~ ~r/\s|:\/\//),
      do: raise("vps_deploy: :health_path must be a local HTTP path")

    text!(path, :health_path)
  end

  def patterns!(list, field) when is_list(list) do
    Enum.map(list, fn value ->
      case text!(value, field) do
        "!" -> raise "vps_deploy: :#{field} cannot contain ! because it clears rsync protections"
        pattern -> pattern
      end
    end)
  end

  def patterns!(_, field), do: raise("vps_deploy: :#{field} must be a list of patterns")

  def script!(nil), do: nil

  def script!(script) do
    unless is_binary(script) and String.trim(script) != "" and not String.contains?(script, "\0") do
      raise "vps_deploy: :remote_script must be a non-empty string"
    end

    script
  end
end
