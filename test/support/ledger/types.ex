defmodule AshTigerBeetle.Test.Ledger.TransferCode do
  @moduledoc false
  # A typed Transfer code, for a read action argument.
  use Ash.Type.NewType, subtype_of: :integer, constraints: [min: 1, max: 99]
end

defmodule AshTigerBeetle.Test.Ledger.FilterFlag do
  @moduledoc false
  # The flags of an Account filter as an enum, for a read action argument.
  use Ash.Type.Enum, values: [:debits, :credits, :reversed]
end
