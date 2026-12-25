defmodule VpsDeploy.HealthCheck do
  @moduledoc false

  def script(service, dir, opts) do
    svc = VpsDeploy.shell_quote(service)
    timeout = opts[:health_timeout] || 60
    interval = opts[:health_interval] || 2
    request_timeout = opts[:health_request_timeout] || 5
    env = VpsDeploy.shell_quote(Path.join(dir, ".env"))

    http =
      if path = opts[:health_path] do
        path = if String.starts_with?(path, "/"), do: path, else: "/" <> path

        """
        if [ -f #{env} ]; then
          port=$(unset PORT; set -a; . #{env} || exit 1; printf '%s' "$PORT")
        fi
        case "$port" in
          '') echo "Warning: .env or PORT missing, skipping HTTP health check" ;;
          *[!0-9]*) echo "ERROR: Invalid PORT"; exit 1 ;;
          *) url="http://127.0.0.1:$port"#{VpsDeploy.shell_quote(path)} ;;
        esac
        """
      end

    """
    echo "Checking service..."
    url=''
    port=''
    #{http}
    deadline=$(( $(date +%s) + #{timeout} ))
    while :; do
      if sudo -n systemctl is-active --quiet #{svc}; then
        remaining=$((deadline - $(date +%s)))
        [ "$remaining" -gt 0 ] || break
        limit=#{request_timeout}
        if [ "$limit" -gt "$remaining" ]; then limit=$remaining; fi
        if [ -z "$url" ] || curl -fsS --max-time "$limit" "$url" >/dev/null; then
          echo "Service is running!"
          exit 0
        fi
      fi
      remaining=$((deadline - $(date +%s)))
      [ "$remaining" -gt 0 ] || break
      pause=#{interval}
      if [ "$pause" -gt "$remaining" ]; then pause=$remaining; fi
      sleep "$pause"
    done
    echo "ERROR: Service failed to start or become healthy within #{timeout}s"
    sudo -n systemctl status #{svc} --no-pager || true
    exit 1
    """
  end
end
