defmodule AshTigerBeetle.Resource do
  @moduledoc """
  The Spark extension for resources that create TigerBeetle Accounts and Transfers.

      defmodule MyApp.Wallet do
        use Ash.Resource,
          domain: MyApp.Ledger,
          data_layer: AshPostgres.DataLayer,
          extensions: [AshTigerBeetle.Resource]
      end

  It adds no DSL section. It imports `AshTigerBeetle.Resource.Builtins`, so an action writes
  `change create_transfers(...)` and `change create_accounts(...)`. The import covers the
  whole resource module: a resource that defines its own `create_transfers/1` or
  `create_accounts/1` and calls it without a module name does not compile. The
  `AshTigerBeetle.Resource.Builtins` moduledoc gives the fixes.

  When the resource compiles, it:

    * refuses a resource whose data layer is not AshPostgres (ADR 0001): only a database
      transaction can roll back the row when TigerBeetle refuses an event;
    * checks the options of every `AshTigerBeetle.Changes.CreateAccounts` and
      `AshTigerBeetle.Changes.CreateTransfers` change and compiles their field plans, so an
      unknown field, a missing `id`, a missing attribute or argument, or an id attribute
      without the type `AshTigerBeetle.Type.ID` stops the build;
    * warns about a static flag list that TigerBeetle must refuse, and about a field that
      uses an Ash template (`arg/1`, `context/1`), because such a template stops Ash from
      keeping a bulk action in one batch.
  """

  use Spark.Dsl.Extension,
    sections: [],
    imports: [AshTigerBeetle.Resource.Builtins],
    transformers: [AshTigerBeetle.Resource.Transformers.CompilePlans],
    verifiers: [AshTigerBeetle.Resource.Verifiers.Fields]
end
