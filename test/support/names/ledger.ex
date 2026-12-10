defmodule AshTigerBeetle.Test.Names.Ledger do
  @moduledoc false
  # The ledger names of the tests. The integers are not the ones that other tests give to
  # the replica (1, 2 and 7 are common, and fresh_ledger/0 gives numbers from 1,000).
  use AshTigerBeetle.Type.Ledger, values: [eur: 901, usd: 902, sek: 903]
end

defmodule AshTigerBeetle.Test.Names.AccountCode do
  @moduledoc false
  use AshTigerBeetle.Type.AccountCode, values: [customer: 601, liquidity: 602]
end

defmodule AshTigerBeetle.Test.Names.TransferCode do
  @moduledoc false
  use AshTigerBeetle.Type.TransferCode, values: [deposit: 701, withdrawal: 702]
end
