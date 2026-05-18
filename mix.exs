defmodule VpsDeploy.MixProject do
  use Mix.Project

  @version "0.1.5"
  @source_url "https://git.e9li.com/e9li/vps_deploy"

  def project do
    [
      app: :vps_deploy,
      version: @version,
      elixir: "~> 1.15",
      start_permanent: false,
      deps: deps(),
      description: "Simple VPS deployment for Phoenix applications via rsync + SSH.",
      package: package(),
      source_url: @source_url
    ]
  end

  def application do
    [extra_applications: []]
  end

  defp deps do
    []
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url}
    ]
  end
end
