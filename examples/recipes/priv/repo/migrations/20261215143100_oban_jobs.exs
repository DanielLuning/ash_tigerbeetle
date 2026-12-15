defmodule Recipes.Repo.Migrations.ObanJobs do
  @moduledoc """
  The table of Oban's jobs, for the AshOban trigger of Recipes.Payout.
  """
  use Ecto.Migration

  # The version of the schema, as the Oban docs advise: a new Oban release adds a migration.
  def up, do: Oban.Migration.up(version: 14)

  def down, do: Oban.Migration.down(version: 1)
end
