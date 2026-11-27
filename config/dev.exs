import Config

config :ash_tigerbeetle,
  cluster_id: 0,
  addresses: ["127.0.0.1:" <> System.get_env("TIGERBEETLE_DEV_PORT", "3000")]
