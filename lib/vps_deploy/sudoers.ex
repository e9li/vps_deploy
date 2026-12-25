defmodule VpsDeploy.Sudoers do
  @moduledoc false
  alias VpsDeploy.Validation

  # sudo skips includedir files containing a dot. '+' cannot occur in configured names.
  def path(service), do: "/etc/sudoers.d/" <> String.replace(service, ".", "+")

  def install(user, service, file \\ nil) do
    user = Validation.name!(user, :vps_user)
    service = Validation.name!(service, :service_name)

    commands = [
      "stop #{service}",
      "start #{service}",
      "restart #{service}",
      "status #{service}",
      "status #{service} --no-pager",
      "is-active #{service}",
      "is-active --quiet #{service}"
    ]

    rules = Enum.map_join(commands, "\n", &"#{user} ALL=(root) NOPASSWD: $systemctl_path #{&1}")

    prepare = """
    systemctl_path=$(command -v systemctl)
    cat > "$candidate" <<VPS_DEPLOY_RULES
    #{rules}
    VPS_DEPLOY_RULES
    chmod 0440 "$candidate"
    visudo -cf "$candidate"
    """

    {file || path(service), prepare, ""}
  end
end
