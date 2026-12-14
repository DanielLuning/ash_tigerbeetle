defmodule AshTigerBeetle.Test.WireRouter do
  @moduledoc false
  # The JSON:API routes of the test domain, for the wire tests of the name types.
  use AshJsonApi.Router, domains: [AshTigerBeetle.Test.Ledger], open_api: "/open_api"
end

defmodule AshTigerBeetle.Test.WireSchema do
  @moduledoc false
  # The GraphQL schema of the test domain, for the wire tests of the name types.
  use Absinthe.Schema

  use AshGraphql, domains: [AshTigerBeetle.Test.Ledger]

  query do
  end

  mutation do
  end
end

defmodule AshTigerBeetle.Test.DigitAdapter do
  @moduledoc false
  # The adapter of the guide "JSON:API and GraphQL", as the wire tests run it. Absinthe cannot
  # map a name with an underscore before a digit (`user_data_64`) to a GraphQL name and back
  # (absinthe issue 601): the schema lists `userData64`, and the default adapter refuses that
  # name in a query. This adapter puts the underscore back for a field name.
  use Absinthe.Adapter

  @impl true
  def to_internal_name(nil, _role), do: nil

  def to_internal_name(name, :field) do
    name
    |> Absinthe.Adapter.LanguageConventions.to_internal_name(:field)
    |> String.replace(~r/([a-z])(\d)/, "\\1_\\2")
  end

  def to_internal_name(name, role),
    do: Absinthe.Adapter.LanguageConventions.to_internal_name(name, role)

  @impl true
  def to_external_name(name, role),
    do: Absinthe.Adapter.LanguageConventions.to_external_name(name, role)
end
