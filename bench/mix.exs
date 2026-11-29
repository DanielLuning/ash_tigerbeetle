defmodule AshTigerBeetleBench.MixProject do
  use Mix.Project

  # The benchmark harness (design.md section 8). A separate project: the library does not
  # depend on it, and `mix test` in the root does not compile it.
  def project do
    [
      app: :ash_tigerbeetle_bench,
      version: "0.1.0",
      elixir: "~> 1.20",
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger, :inets, :ssl]]

  defp deps do
    [
      {:ash_tigerbeetle, path: ".."},
      # Policies need a SAT solver; the same one as the library tests.
      {:simple_sat, "~> 0.1"}
    ]
  end
end
