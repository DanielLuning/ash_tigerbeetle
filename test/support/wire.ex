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
  # name in a query. This adapter gives the three TigerBeetle names back and changes no other
  # name.
  use Absinthe.Adapter

  # The default adapter turns `userData64` into `user_data64`.
  @user_data %{
    "user_data32" => "user_data_32",
    "user_data64" => "user_data_64",
    "user_data128" => "user_data_128"
  }

  @impl true
  def to_internal_name(nil, _role), do: nil

  def to_internal_name(name, :field) do
    internal = Absinthe.Adapter.LanguageConventions.to_internal_name(name, :field)
    Map.get(@user_data, internal, internal)
  end

  def to_internal_name(name, role),
    do: Absinthe.Adapter.LanguageConventions.to_internal_name(name, role)

  @impl true
  def to_external_name(name, role),
    do: Absinthe.Adapter.LanguageConventions.to_external_name(name, role)
end
