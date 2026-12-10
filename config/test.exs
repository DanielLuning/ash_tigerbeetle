import Config

config :ash_tigerbeetle,
  cluster_id: 0,
  addresses: ["127.0.0.1:" <> System.get_env("TIGERBEETLE_TEST_PORT", "3001")],
  # The dev cluster runs with --development, which takes 253 events in one request.
  request_events_max: 253

config :ash_tigerbeetle, ecto_repos: [AshTigerBeetle.Test.Repo]

config :ash_tigerbeetle, AshTigerBeetle.Test.Repo,
  username: System.get_env("PGUSER", "postgres"),
  password: System.get_env("PGPASSWORD", "postgres"),
  hostname: System.get_env("PGHOST", "localhost"),
  database: "ash_tigerbeetle_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 20,
  priv: "test/support/repo"

config :logger, level: :warning

config :ash_tigerbeetle, ash_domains: [AshTigerBeetle.Test.Ledger]

config :ash, default_string_length_count: :codepoints

# ex_money starts no exchange rate service: no test needs rates, and the service would fetch them.
config :ex_money, auto_start_exchange_rate_service: false
