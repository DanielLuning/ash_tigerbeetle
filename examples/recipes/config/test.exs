import Config

config :ash_tigerbeetle,
  cluster_id: 0,
  addresses: ["127.0.0.1:" <> System.get_env("TIGERBEETLE_TEST_PORT", "3001")],
  # The dev cluster runs with --development, which takes 253 events in one request.
  request_events_max: 253

config :recipes, Recipes.Repo,
  username: System.get_env("PGUSER", "postgres"),
  password: System.get_env("PGPASSWORD", "postgres"),
  hostname: System.get_env("PGHOST", "localhost"),
  database: "ash_tigerbeetle_recipes_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 20

# The tests run the jobs themselves (AshOban.Test.schedule_and_run_triggers/2).
config :recipes, Oban, testing: :manual

config :logger, level: :warning
