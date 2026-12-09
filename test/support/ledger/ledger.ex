defmodule AshTigerBeetle.Test.Ledger do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshTigerBeetle.Test.Ledger.Wallet do
      define :open_wallet, action: :open
    end

    resource AshTigerBeetle.Test.Ledger.Bare
    resource AshTigerBeetle.Test.Ledger.Cached
    resource AshTigerBeetle.Test.Ledger.Generated
    resource AshTigerBeetle.Test.Ledger.Group
    resource AshTigerBeetle.Test.Ledger.GuardedWallet
    resource AshTigerBeetle.Test.Ledger.Holder
    resource AshTigerBeetle.Test.Ledger.NamedRow
    resource AshTigerBeetle.Test.Ledger.Organization
    resource AshTigerBeetle.Test.Ledger.Payment
    resource AshTigerBeetle.Test.Ledger.RetryRow
  end
end
