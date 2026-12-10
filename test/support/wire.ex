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
