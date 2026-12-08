defmodule Bench.Ledger do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource Bench.Ledger.Payment
    resource Bench.Ledger.Guarded
    resource Bench.Ledger.Holder
    resource Bench.Ledger.Region
    resource Bench.Ledger.Group
    resource Bench.Ledger.Pocket
  end
end
