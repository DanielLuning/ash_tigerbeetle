defmodule Bench.Ledger do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource Bench.Ledger.Payment
    resource Bench.Ledger.Guarded
  end
end
