defmodule AshTigerBeetle.MixProject do
  use Mix.Project

  def project do
    [
      app: :ash_tigerbeetle,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      aliases: aliases(),
      docs: docs()
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp docs do
    [
      main: "readme",
      extras: [
        "README.md",
        "documentation/testing.md",
        "documentation/ids.md",
        "documentation/creating-events.md",
        "documentation/names.md",
        "documentation/policies.md",
        "documentation/multitenancy.md",
        "documentation/reading.md",
        "documentation/wire-forms.md",
        "documentation/ledger-patterns.md",
        "documentation/translating-errors.md",
        "documentation/glossary.md"
      ],
      groups_for_extras: [Guides: ~r{documentation/}]
    ]
  end

  defp aliases do
    [test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"]]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger]
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      # 3.42.1 fixes the advisories that `mix hex.audit` reports for 3.40.1 (policies and
      # filter checks without the actor, the tenant or the as_of of the action; read policies
      # skipped by an atomic bulk destroy and lateral-join loads; hooks before authorization).
      {:ash, ">= 3.42.1 and < 4.0.0"},
      {:ash_postgres, "~> 2.16"},
      {:spark, "~> 2.7"},
      # Pinned to one version: the extension builds and tests against TigerBeetle 0.17.9.
      {:tigerbeetlex, "== 0.17.9"},
      {:nimble_options, "~> 1.2"},
      # Optional: AshTigerBeetle.Amount (Money and amounts) compiles only when it is present.
      {:ex_money, "~> 6.3", optional: true},
      # ex_money reads digital tokens (crypto currencies) with it; the tests of Amount use one.
      {:digital_token, "~> 2.1", only: :test},
      {:telemetry, "~> 1.3"},
      {:simple_sat, "~> 0.1", only: :test},
      # Optional: the extension implements the error protocols of these three packages
      # (AshTigerBeetle.Error) only when the application has them. Mix compiles a dependency
      # with the code paths of its declared dependencies only, so a test-only entry would
      # leave the implementations out of every application.
      {:ash_json_api, "~> 1.8", optional: true},
      {:ash_graphql, "~> 1.13", optional: true},
      {:ash_phoenix, "~> 2.3", optional: true},
      # AshJsonApi builds its OpenAPI schema with it.
      {:open_api_spex, "~> 3.22", only: :test},
      # GPL 3.0 (PropCheck and PropEr); test only, so Hex does not ship it.
      {:propcheck, "~> 1.5", only: :test},
      {:ex_doc, "~> 0.38", only: :dev, runtime: false},
      # Lean backed formatter
      {:burnish, "~> 0.1", only: [:dev, :test], runtime: false}
    ]
  end
end
