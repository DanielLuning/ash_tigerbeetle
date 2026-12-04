import Config

config :ash_tigerbeetle,
  cluster_id: 0,
  addresses: ["127.0.0.1:" <> System.get_env("TIGERBEETLE_DEV_PORT", "3000")],
  # The dev cluster runs with --development, which takes 253 events in one request.
  request_events_max: 253

config :recipes, Recipes.Repo,
  username: System.get_env("PGUSER", "postgres"),
  password: System.get_env("PGPASSWORD", "postgres"),
  hostname: System.get_env("PGHOST", "localhost"),
  database: "ash_tigerbeetle_recipes_dev"
