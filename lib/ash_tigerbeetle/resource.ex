defmodule AshTigerBeetle.Resource do
  @moduledoc """
  The Spark extension for resources that create TigerBeetle Accounts and Transfers.

      defmodule MyApp.Wallet do
        use Ash.Resource,
          domain: MyApp.Ledger,
          data_layer: AshPostgres.DataLayer,
          extensions: [AshTigerBeetle.Resource]
      end

  It adds no DSL section of its own; it adds one entity, `tigerbeetle_id`, to Ash's
  `attributes` section, for an id attribute:

      attributes do
        tigerbeetle_id :id, primary_key?: true
        tigerbeetle_id :account_id
      end

  `tigerbeetle_id :account_id` is the same attribute as

      attribute :account_id, AshTigerBeetle.Type.ID,
        allow_nil?: false,
        default: &AshTigerBeetle.ID.generate/0,
        public?: true

  It takes the options of `attribute`, except `type` and `allow_nil?`. It stays writable, so
  an action that accepts it can take the same id on a retry. The default is a building
  block: the extension itself never generates an id (ADR 0004). The ids guide shows when a
  retry must pass the id instead ("Store the id before the send").

  It imports `AshTigerBeetle.Resource.Builtins`, so an action writes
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
    * declares the record metadata of each action with a change: `:tigerbeetle_transfers`
      as `{:array, AshTigerBeetle.CreateTransferResult}`, `:tigerbeetle_accounts` as
      `{:array, AshTigerBeetle.CreateAccountResult}`, unless the action declares it itself
      (research-6je.35);
    * refuses the Ash templates `arg/1` and `tenant/0` as the source of a field: an
      argument has one form, `{:argument, name}`, and a function reads the tenant;
    * warns about a static flag list that TigerBeetle must refuse.
  """

  # research-6je.32: `tigerbeetle_id`, added to Ash's attributes section as uuid_primary_key
  # is (ash: lib/ash/resource/dsl.ex). The defaults are Daniel's decision of 2026-12-01.
  # The type and allow_nil? are fixed; every other option of `attribute` stays open.
  @tigerbeetle_id_schema Ash.Resource.Attribute.attribute_schema()
                         |> Spark.Options.Helpers.set_default!(:public?, true)
                         |> Spark.Options.Helpers.set_default!(:writable?, true)
                         |> Spark.Options.Helpers.set_default!(:primary_key?, false)
                         |> Spark.Options.Helpers.set_default!(
                           :default,
                           &AshTigerBeetle.ID.generate/0
                         )
                         |> Keyword.drop([:type, :allow_nil?])
                         |> Ash.OptionsHelpers.hide_all_except([:name])

  @tigerbeetle_id %Spark.Dsl.Entity{
    name: :tigerbeetle_id,
    describe: """
    Declares an attribute of type `AshTigerBeetle.Type.ID` that is never nil and defaults to
    `AshTigerBeetle.ID.generate/0`.

    Accepts the options of `d:Ash.Resource.Dsl.attributes.attribute`, except `type` and
    `allow_nil?`, with these defaults:

    ```elixir
    public? true
    writable? true
    primary_key? false
    default &AshTigerBeetle.ID.generate/0
    ```

    The attribute is writable, so an action that accepts it can take the same id on a retry.
    """,
    examples: [
      "tigerbeetle_id :id, primary_key?: true",
      "tigerbeetle_id :account_id"
    ],
    args: [:name],
    target: Ash.Resource.Attribute,
    schema: @tigerbeetle_id_schema,
    auto_set_fields: [type: AshTigerBeetle.Type.ID, allow_nil?: false],
    transform: {Ash.Resource.Attribute, :transform, []}
  }

  use Spark.Dsl.Extension,
    sections: [],
    dsl_patches: [
      %Spark.Dsl.Patch.AddEntity{section_path: [:attributes], entity: @tigerbeetle_id}
    ],
    imports: [AshTigerBeetle.Resource.Builtins],
    transformers: [AshTigerBeetle.Resource.Transformers.CompilePlans],
    verifiers: [AshTigerBeetle.Resource.Verifiers.Fields]
end
