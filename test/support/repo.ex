defmodule AshTigerBeetle.Test.Repo do
  @moduledoc false
  use AshPostgres.Repo, otp_app: :ash_tigerbeetle, warn_on_missing_ash_functions?: false

  # PostgreSQL 18 or later and btree_gist: the temporal resource of the tests needs both (a
  # primary key WITHOUT OVERLAPS, backed by a GiST exclusion).
  def installed_extensions, do: ["ash-functions", "btree_gist"]
  def min_pg_version, do: %Version{major: 18, minor: 0, patch: 0}
end
