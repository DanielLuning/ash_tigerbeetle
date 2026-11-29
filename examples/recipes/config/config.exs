import Config

config :recipes,
  ecto_repos: [Recipes.Repo],
  ash_domains: [Recipes]

config :ash, default_string_length_count: :codepoints

import_config "#{config_env()}.exs"
