defmodule AshTigerBeetle.Test.Repo do
  @moduledoc false
  use AshPostgres.Repo, otp_app: :ash_tigerbeetle, warn_on_missing_ash_functions?: false

  def installed_extensions, do: ["ash-functions"]
  def min_pg_version, do: %Version{major: 16, minor: 0, patch: 0}
end
