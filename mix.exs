defmodule AshTigerBeetle.MixProject do
  use Mix.Project

  def project do
    [
      app: :ash_tigerbeetle,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      # The tests define resources at run time, and each one implements Inspect: a protocol
      # that is consolidated before the tests run cannot take a new implementation.
      consolidate_protocols: Mix.env() != :test,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      aliases: aliases(),
      docs: docs(),
      # The test environment, as `mix ci` runs: test/support is in the analysis. Mix is in the
      # PLT because the dev cluster tasks call it. Both PLTs are in _build, so the CI cache
      # of _build keeps them (a new PLT takes about two minutes).
      dialyzer: [plt_add_apps: [:ex_unit, :mix], plt_core_path: "_build/#{Mix.env()}"]
    ]
  end

  # `mix ci` runs every check of the quality gate in the test environment.
  def cli do
    [preferred_envs: [ci: :test]]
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
    [
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      ci: [
        "compile --warnings-as-errors",
        "format --check-formatted",
        "test --warnings-as-errors",
        "dialyzer",
        "ex_dna --max-clones 0",
        "credo --strict",
        "reach.check --arch --smells --dead-code --strict"
      ]
    ]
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
      # 3.43.0 fixes the advisories that `mix hex.audit` reports for 3.42.1 (filter checks
      # on the actor decided up front for a nil actor; field policies and private fields not
      # applied to keysets, records of bulk actions and of an atomic update_many, records
      # returned as structs, and at_path filter input). The types of the extension implement
      # cast_from_untrusted_embedded/2, which 3.43.0 added for keysets. 3.42.1 fixed the
      # earlier ones (policies without the actor, the tenant or the as_of of the action; read
      # policies skipped by an atomic bulk destroy and lateral-join loads; hooks before
      # authorization).
      {:ash, ">= 3.43.0 and < 4.0.0"},
      {:ash_postgres, "~> 2.16"},
      {:spark, "~> 2.7"},
      # Pinned to one version: the extension builds and tests against TigerBeetle 0.18.1.
      {:tigerbeetlex, "== 0.18.1"},
      {:nimble_options, "~> 1.2"},
      # Optional: AshTigerBeetle.Amount (Money and amounts) compiles only when it is present.
      {:ex_money, "~> 6.3", optional: true},
      # Optional: the installer (mix ash_tigerbeetle.install) runs only when the application
      # has Igniter, as with Ash's and AshPostgres's installers. The lower bound is
      # AshPostgres's; the functions that the installer calls are the same in 0.6.29. The
      # lock holds 0.8.4: Igniter 0.8.5 and later need ex_ast 0.16, and Reach (dev and test)
      # needs ex_ast 0.12. The new-app job of CI installs into an app with the newest Igniter.
      {:igniter, ">= 0.6.29 and < 1.0.0", optional: true},
      # ex_money reads digital tokens (crypto currencies) with it; the tests of Amount use one.
      {:digital_token, "~> 2.1", only: :test},
      {:telemetry, "~> 1.3"},
      {:simple_sat, "~> 0.1", only: :test},
      # Optional: the extension implements the error protocols of these three packages
      # (AshTigerBeetle.Error) only when the application has them. Mix compiles a dependency
      # with the code paths of its declared dependencies only, so a test-only entry would
      # leave the implementations out of every application.
      # 1.9.0 fixes the advisory that `mix hex.audit` reports for 1.8.0.
      {:ash_json_api, "~> 1.9", optional: true},
      {:ash_graphql, "~> 1.13", optional: true},
      {:ash_phoenix, "~> 2.3", optional: true},
      # AshJsonApi builds its OpenAPI schema with it.
      {:open_api_spex, "~> 3.22", only: :test},
      # GPL 3.0 (PropCheck and PropEr); test only, so Hex does not ship it.
      {:propcheck, "~> 1.5", only: :test},
      {:ex_doc, "~> 0.38", only: :dev, runtime: false},
      # Lean backed formatter
      {:burnish, "~> 0.1", only: [:dev, :test], runtime: false},
      # The quality gate of `mix ci` and of the CI job quality.
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:ex_dna, "~> 1.6", only: [:dev, :test], runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      # Credo checks for the patterns of generated code.
      {:ex_slop, "~> 0.4", only: [:dev, :test], runtime: false},
      # The architecture and code smell check of `mix ci`.
      {:reach, "~> 2.8", only: [:dev, :test], runtime: false}
    ]
  end
end
