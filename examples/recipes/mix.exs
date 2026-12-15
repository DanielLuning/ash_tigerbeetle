defmodule Recipes.MixProject do
  use Mix.Project

  # The recipe demos: TigerBeetle's coding recipes written as a
  # user writes them, with the public API of ash_tigerbeetle only. A separate project: the
  # library does not depend on it, and `mix test` in the root does not compile it.
  def project do
    [
      app: :recipes,
      version: "0.1.0",
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      aliases: aliases()
    ]
  end

  def application do
    [mod: {Recipes.Application, []}, extra_applications: [:logger]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp deps do
    [
      {:ash_tigerbeetle, path: "../.."},
      # Recipes.Payout: a trigger that sends a Transfer from a background job. The library
      # does not depend on AshOban.
      {:ash_oban, "~> 0.10"}
    ]
  end

  defp aliases do
    [test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"]]
  end
end
