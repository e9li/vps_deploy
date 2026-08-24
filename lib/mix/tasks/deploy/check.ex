defmodule Mix.Tasks.Deploy.Check do
  @shortdoc "Preflight checks for VPS deploy (no rsync or build)"

  @moduledoc """
  Checks SSH, sudo, Elixir, deploy directory, and `.env` without deploying.

      mix deploy.check
  """

  use Mix.Task

  alias Mix.Tasks.Deploy.CLI
  alias VpsDeploy.Remote

  @impl Mix.Task
  def run(args) do
    CLI.parse_deploy_args!(args)
    config = VpsDeploy.config()

    CLI.log_step("Checking #{config.vps_user}@#{config.vps_host}...")

    errors =
      []
      |> check_local("ssh")
      |> check_local("rsync")
      |> check_ssh(config)
      |> check_deploy_dir(config)
      |> check_sudo(config)
      |> check_unit(config)
      |> check_elixir(config)
      |> check_env(config)

    if errors == [] do
      CLI.log_success("All checks passed")
    else
      Enum.each(errors, &CLI.log_error/1)
      Mix.raise("mix deploy.check failed (#{length(errors)} problem(s))")
    end
  end

  defp check_local(errors, name) do
    if System.find_executable(name) do
      CLI.log_success("#{name} found")
      errors
    else
      ["#{name} not found in PATH" | errors]
    end
  end

  defp check_ssh(errors, config) do
    case Remote.ssh_capture(config, "true") do
      {:ok, _} ->
        CLI.log_success("SSH login works")
        errors

      {:error, code, out} ->
        ["SSH failed (exit #{code}): #{short(out)}" | errors]
    end
  end

  defp check_deploy_dir(errors, config) do
    dir = VpsDeploy.shell_quote(config.deploy_dir)

    case Remote.ssh_capture(config, "test -d #{dir}") do
      {:ok, _} ->
        CLI.log_success("Deploy directory exists (#{config.deploy_dir})")
        errors

      {:error, _, _} ->
        ["Deploy directory missing: #{config.deploy_dir}" | errors]
    end
  end

  defp check_sudo(errors, config) do
    svc = VpsDeploy.shell_quote(config.service_name)

    remote = """
    set +e
    sudo -n systemctl is-active --quiet #{svc} 2>/dev/null
    echo $?
    """

    case Remote.ssh_capture(config, remote) do
      {:ok, out} ->
        rc = String.trim(out)

        if rc == "1" do
          ["Passwordless sudo is not configured. Run mix deploy.setup." | errors]
        else
          CLI.log_success("Passwordless sudo for systemctl works")
          errors
        end

      {:error, code, out} ->
        # is-active returns 3 when inactive; ssh then exits 3. That is still sudo-ok.
        if code == 3 or code == 4 do
          CLI.log_success("Passwordless sudo for systemctl works")
          errors
        else
          ["Could not check sudo (exit #{code}): #{short(out)}" | errors]
        end
    end
  end

  defp check_unit(errors, config) do
    svc = VpsDeploy.shell_quote(config.service_name)

    case Remote.ssh_capture(config, "sudo -n systemctl status #{svc} --no-pager >/dev/null") do
      {:ok, _} ->
        CLI.log_success("Systemd unit #{config.service_name} is loaded")
        errors

      {:error, _, out} ->
        if String.contains?(out, "could not be found") or String.contains?(out, "not-found") do
          CLI.log_warn("Systemd unit #{config.service_name} is not installed yet")
          errors
        else
          CLI.log_warn("Could not read systemd unit (#{short(out)})")
          errors
        end
    end
  end

  defp check_elixir(errors, config) do
    case Remote.ssh_capture(config, "elixir -v") do
      {:ok, out} ->
        CLI.log_success("Elixir on server: #{String.trim(out) |> String.replace("\n", " / ")}")
        errors

      {:error, _, out} ->
        ["elixir not found on the server: #{short(out)}" | errors]
    end
  end

  defp check_env(errors, config) do
    if config.use_database do
      env = VpsDeploy.shell_quote(Path.join(config.deploy_dir, ".env"))

      case Remote.ssh_capture(config, "test -f #{env}") do
        {:ok, _} ->
          CLI.log_success(".env exists")
          errors

        {:error, _, _} ->
          [
            ".env missing at #{config.deploy_dir}/.env (required when use_database: true)"
            | errors
          ]
      end
    else
      errors
    end
  end

  defp short(text) do
    text
    |> to_string()
    |> String.trim()
    |> String.replace(~r/\s+/, " ")
    |> String.slice(0, 200)
  end
end
