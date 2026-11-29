import Config

# The client's addresses are set at run time, from the port of the run's own replica.
config :ash_tigerbeetle, cluster_id: 0, addresses: ["127.0.0.1:1"]
config :ash, default_string_length_count: :codepoints
config :logger, level: :warning

config :ash_tigerbeetle_bench,
  ecto_repos: [Bench.Repo],
  ash_domains: [Bench.Ledger]

config :ash_tigerbeetle_bench, Bench.Repo,
  username: System.get_env("PGUSER", "postgres"),
  password: System.get_env("PGPASSWORD", "postgres"),
  hostname: System.get_env("PGHOST", "localhost"),
  database: "ash_tigerbeetle_bench",
  pool_size: 10
