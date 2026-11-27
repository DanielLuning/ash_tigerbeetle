defmodule AshTigerBeetle.Test.Ledger do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshTigerBeetle.Test.Ledger.Wallet
    resource AshTigerBeetle.Test.Ledger.Organization
    resource AshTigerBeetle.Test.Ledger.Payment
  end
end
