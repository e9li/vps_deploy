defmodule VpsDeploy.Rsync do
  @moduledoc false
  alias VpsDeploy.{Remote, Validation}

  @safety_excludes ~w(.env .deploy.lock .releases .vps_deploy)
  @default_excludes ~w(
    .expert _build deps docs .git .hex .mix .env
    erl_crash.dump scripts .DS_Store
    priv/static/files priv/static/uploads priv/uploads
    AGENTS.md .deploy.lock .releases .vps_deploy
  )
  def default_excludes, do: @default_excludes
  def safety_excludes, do: @safety_excludes

  def excludes(opts) do
    base =
      if is_nil(opts[:excludes]),
        do: @default_excludes,
        else: Validation.patterns!(opts.excludes, :excludes)

    extra = Validation.patterns!(Map.get(opts, :extra_excludes, []), :extra_excludes)
    merge_excludes(base ++ extra)
  end

  def merge_excludes(nil), do: merge_excludes(@default_excludes)

  def merge_excludes(list) when is_list(list) do
    Enum.uniq(@safety_excludes ++ Enum.map(list, &to_string/1))
  end

  @spec args(String.t(), map(), keyword()) :: [String.t()]
  def args(project_root, config, opts \\ []) do
    dir = Validation.dir!(config.deploy_dir)

    host =
      if String.contains?(config.vps_host, ":"), do: "[#{config.vps_host}]", else: config.vps_host

    exclude_args = Enum.flat_map(config.excludes, &["--exclude", &1])
    transport = Enum.join(["ssh" | Remote.ssh_options()], " ")
    dry = if opts[:dry_run], do: ["--dry-run", "--itemize-changes"], else: []

    ["-avz", "--delete"] ++
      dry ++
      ["-e", transport] ++
      exclude_args ++
      ["#{project_root}/", "#{config.vps_user}@#{host}:#{dir}/"]
  end

  def sync!(root, config), do: Remote.run!("rsync", args(root, config))
end
