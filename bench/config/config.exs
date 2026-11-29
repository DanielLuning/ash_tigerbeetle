import Config

# The client's addresses are set at run time, from the port of the run's own replica.
config :ash_tigerbeetle, cluster_id: 0, addresses: ["127.0.0.1:1"]
config :ash, default_string_length_count: :codepoints
config :logger, level: :warning
