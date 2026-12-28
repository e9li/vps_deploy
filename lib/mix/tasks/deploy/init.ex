defmodule Mix.Tasks.Deploy.Init do
  @shortdoc "Interactive setup for VPS deployment configuration"

  @moduledoc """
  Interactively configures VPS deployment for the current project.

  Asks for all required settings and writes them to `config/config.exs`.

  ## Usage

      mix deploy.init
  """

  use Mix.Task
  alias Mix.Tasks.Deploy.CLI

  @impl Mix.Task
  def run(args) do
    CLI.parse_deploy_args!(args)
    CLI.log_step("VPS Deploy - Configuration Setup")

    app_name = infer_app_name()

    app_name = prompt("App name", app_name)
    service_name = prompt("Systemd service name", "#{app_name}-app")
    vps_user = prompt("VPS SSH user", app_name)
    vps_host = prompt("VPS host (IP or domain)", nil)
    deploy_dir = prompt("Deploy directory on server", "/home/#{vps_user}/www/#{app_name}")
    use_database = Mix.shell().yes?("  Use database (Ecto)?")

    VpsDeploy.Validation.name!(app_name, :app_name)
    VpsDeploy.Validation.name!(service_name, :service_name)
    VpsDeploy.ssh_connect_args(vps_user, vps_host)
    VpsDeploy.Validation.dir!(deploy_dir)

    CLI.log_step("Default excludes:")
    Mix.shell().info(Enum.map_join(VpsDeploy.default_excludes(), "\n", &"  - #{&1}"))

    extra_excludes =
      prompt("Additional excludes (comma-separated, or leave empty)", "")
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> VpsDeploy.Validation.patterns!(:extra_excludes)

    excludes =
      if extra_excludes == [] do
        nil
      else
        extra_excludes
      end

    CLI.log_step("Configuration summary:")
    Mix.shell().info("  App name:       #{app_name}")
    Mix.shell().info("  Service name:   #{service_name}")
    Mix.shell().info("  VPS user:       #{vps_user}")
    Mix.shell().info("  VPS host:       #{vps_host}")
    Mix.shell().info("  Deploy dir:     #{deploy_dir}")
    Mix.shell().info("  Use database:   #{use_database}")

    if excludes do
      Mix.shell().info("  Excludes:       defaults + #{length(extra_excludes)} custom")
    else
      Mix.shell().info("  Excludes:       defaults")
    end

    Mix.shell().info("")

    if Mix.shell().yes?("Write this configuration to config/config.exs?") do
      case write_config(
             app_name,
             service_name,
             vps_user,
             vps_host,
             deploy_dir,
             use_database,
             excludes
           ) do
        :ok ->
          CLI.log_success("Configuration written to config/config.exs")

          Mix.shell().info("""
          Manage deployment exclusions:
            mix deploy.exclude
            mix deploy.exclude add <pattern>
            mix deploy.exclude remove <pattern>
          """)

          Mix.shell().info("  You can now deploy with: mix deploy")

          Mix.shell().info(
            "  First time? Run: mix deploy.setup  (configures passwordless sudo on the server)\n"
          )

        :skipped ->
          :ok
      end
    else
      Mix.shell().info("\nAborted. You can run `mix deploy.init` again or add config manually.\n")
    end
  end

  defp prompt(label, nil) do
    answer = Mix.shell().prompt("  #{label}:") |> String.trim()

    if answer == "" do
      CLI.log_error("This field is required.")
      prompt(label, nil)
    else
      answer
    end
  end

  defp prompt(label, default) do
    answer = Mix.shell().prompt("  #{label} [#{default}]:") |> String.trim()
    if answer == "", do: default, else: answer
  end

  defp infer_app_name do
    case Mix.Project.config()[:app] do
      nil -> nil
      app -> to_string(app)
    end
  end

  defp write_config(
         app_name,
         service_name,
         vps_user,
         vps_host,
         deploy_dir,
         use_database,
         excludes
       ) do
    config_path = Path.join(File.cwd!(), "config/config.exs")

    config_block =
      build_config_block(
        app_name,
        service_name,
        vps_user,
        vps_host,
        deploy_dir,
        use_database,
        excludes
      )

    if File.exists?(config_path) do
      existing = File.read!(config_path)

      case VpsDeploy.overlay_config_source(existing, config_block) do
        :skipped ->
          CLI.log_warn(
            "config/config.exs already contains :vps_deploy configuration. Please update it manually or remove the existing block first."
          )

          :skipped

        {:ok, updated} ->
          File.write!(config_path, updated)
          :ok
      end
    else
      Mix.raise("config/config.exs not found. Are you in a Mix project directory?")
    end
  end

  defp build_config_block(
         app_name,
         service_name,
         vps_user,
         vps_host,
         deploy_dir,
         use_database,
         excludes
       ) do
    lines = [
      "# VPS Deploy configuration",
      "config :vps_deploy,",
      "  app_name: #{inspect(app_name)},",
      "  service_name: #{inspect(service_name)},",
      "  vps_user: #{inspect(vps_user)},",
      "  vps_host: #{inspect(vps_host)},",
      "  deploy_dir: #{inspect(deploy_dir)},",
      "  use_database: #{inspect(use_database)}"
    ]

    lines =
      if excludes do
        excludes_str = inspect(excludes, limit: :infinity, pretty: true, width: 80)

        List.update_at(lines, -1, &(&1 <> ",")) ++
          ["  extra_excludes: #{excludes_str}"]
      else
        lines
      end

    Enum.join(lines, "\n")
  end
end
