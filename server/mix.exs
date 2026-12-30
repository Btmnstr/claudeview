defmodule Claudeview.MixProject do
  use Mix.Project

  def project do
    [
      app: :claudeview,
      version: "0.1.0",
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {Claudeview.Application, []}
    ]
  end

  # test_helper.exs starts the app itself, once it has pointed it at a scratch
  # directory; started any earlier it would watch and serve the real defaults.
  defp aliases, do: [test: "test --no-start"]

  defp deps do
    [
      {:bandit, "~> 1.5"},
      {:plug, "~> 1.16"},
      {:jason, "~> 1.4"},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false}
    ]
  end
end
