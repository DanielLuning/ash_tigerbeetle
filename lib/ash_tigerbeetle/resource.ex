defmodule AshTigerBeetle.Resource do
  @moduledoc """
  The Spark extension for resources that create TigerBeetle Accounts and Transfers.

      defmodule MyApp.Wallet do
        use Ash.Resource,
          domain: MyApp.Ledger,
          data_layer: AshPostgres.DataLayer,
          extensions: [AshTigerBeetle.Resource]
      end

  It adds no DSL section. When the resource compiles, it:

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
    transformers: [AshTigerBeetle.Resource.Transformers.CompilePlans],
    verifiers: [AshTigerBeetle.Resource.Verifiers.Fields]
end
