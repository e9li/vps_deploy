defmodule VpsDeploy.MixProject do
  use Mix.Project

  @version "0.1.13"
  @source_url "https://git.e9li.com/e9li/vps_deploy.git"
  @github_url "https://github.com/e9li/vps_deploy"

  def project do
    [
      app: :vps_deploy,
      version: @version,
      elixir: "~> 1.15",
      start_permanent: false,
      deps: deps(),
      description: "Simple VPS deployment for Phoenix applications via rsync + SSH.",
      package: package(),
      source_url: @source_url,
      homepage_url: @github_url,
      name: "VpsDeploy",
      docs: [
        main: "readme",
        extras: ["README.md", "CHANGELOG.md", "CONTRIBUTING.md", "LICENSE.md"],
        source_url: @source_url
      ]
    ]
  end

  def application do
    [extra_applications: []]
  end

  defp deps do
    [
      {:ex_doc, "~> 0.40", only: :dev, runtime: false}
    ]
  end

  defp package do
    [
      maintainers: ["Rafael Egli"],
      licenses: ["MIT"],
      links: %{
        "Repository" => "https://git.e9li.com/e9li/vps_deploy",
        "GitHub" => @github_url
      }
    ]
  end
end
