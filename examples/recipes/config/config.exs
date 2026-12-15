import Config

config :recipes,
  ecto_repos: [Recipes.Repo],
  ash_domains: [Recipes]

config :ash, default_string_length_count: :codepoints

# Recipes.Payout. AshOban names the queue of a trigger after the resource and the trigger.
config :recipes, Oban,
  repo: Recipes.Repo,
  queues: [payout_send: 1, payout_send_atomic: 1],
  plugins: [],
  # AshOban adds the crontab of each trigger.
  cron: [crontab: []]

import_config "#{config_env()}.exs"
