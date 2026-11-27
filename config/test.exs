import Config

config :ash_tigerbeetle,
  cluster_id: 0,
  addresses: ["127.0.0.1:" <> System.get_env("TIGERBEETLE_TEST_PORT", "3001")]
