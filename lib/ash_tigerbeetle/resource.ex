defmodule AshTigerBeetle.Resource do
  @moduledoc """
  The Spark extension for resources that create TigerBeetle Accounts and Transfers.

      defmodule MyApp.Wallet do
        use Ash.Resource,
          domain: MyApp.Ledger,
          data_layer: AshPostgres.DataLayer,
          extensions: [AshTigerBeetle.Resource]
      end

  Each building block of AshTigerBeetle needs the extension on its resource: a change, a
  generic action in its short form or its long form, the Account calculation and a
  `tigerbeetle_*` aggregate. The extension checks each one when the resource compiles. A
  change, a generic action or the Account calculation on a resource without the extension
  raises when it runs, before any request.

  It adds one section, `tigerbeetle`, with one option: `tenant_check`, the module that
  tells which ledgers and codes belong to a tenant (see the multitenancy guide). The
  [DSL reference](DSL-AshTigerBeetle.Resource.md) lists each entity with all its options.

  It adds one entity, `tigerbeetle_id`, to Ash's `attributes` section, for an id attribute:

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
  block: the extension itself never generates an id. The ids guide shows when a
  retry must pass the id instead ("Store the id before the send").

  It adds one entity for each aggregate kind to Ash's `aggregates` section:
  `tigerbeetle_count`, `tigerbeetle_sum`, `tigerbeetle_min`, `tigerbeetle_max`,
  `tigerbeetle_avg`, `tigerbeetle_exists`, `tigerbeetle_first` and `tigerbeetle_list`. Use one
  for an aggregate that reads a value from TigerBeetle, such as a balance:

      aggregates do
        tigerbeetle_sum :balance, :wallets, :credits_posted, type: AshTigerBeetle.Type.Amount
      end

  An Ash aggregate runs as SQL, and the database does not have the value. A
  `tigerbeetle_*` aggregate becomes a calculation with the same name, which loads every
  related row, looks up their Accounts (one lookup for all rows of a read) and computes
  the value as Ash computes the aggregate. Each entity takes the arguments and options of
  the Ash kind. `sum`, `min`, `max`, `first` and `list` also take `type`, the type of the
  field that they read. No data layer has the value, so a filter or a sort by it is
  refused. A value that the actor may not see (a field policy of the related resource) hides
  the aggregate: it is an `Ash.ForbiddenField` for that record. Each load reads all related
  rows into memory, so the cost grows with their number. An aggregate that a query adds at
  run time, with `Ash.Query.aggregate/5`, runs as SQL: over a value from TigerBeetle it fails.

  It adds one entity for each TigerBeetle operation to Ash's `actions` section:
  `tigerbeetle_create_accounts`, `tigerbeetle_create_transfers`,
  `tigerbeetle_lookup_accounts`, `tigerbeetle_lookup_transfers`,
  `tigerbeetle_get_account_transfers`, `tigerbeetle_get_account_balances`,
  `tigerbeetle_query_accounts` and `tigerbeetle_query_transfers`. Each is the short form of
  the generic action with the module of that operation (`AshTigerBeetle.Actions.*`):

      actions do
        tigerbeetle_create_transfers :send_transfers

        tigerbeetle_get_account_transfers :account_transfers do
          argument :limit, :integer, allow_nil?: false, default: 100
        end
      end

  The entity sets `returns` and `run`, and adds the operation's arguments with
  TigerBeetle's names: the list (`transfers`, `accounts` or `ids`), or each filter field
  with its base type. An argument that TigerBeetle needs is never nil and has no default.
  The `do` block takes every option and entity of an Ash `action`; an argument that it
  declares again replaces the generated one. The long form, with `run` and the module,
  stays for an action whose list argument has another name.

  It imports `AshTigerBeetle.Resource.Builtins`, so an action writes
  `change create_transfers(...)` and `change create_accounts(...)`. The import covers the
  whole resource module: a resource that defines its own `create_transfers/1` or
  `create_accounts/1` and calls it without a module name does not compile. The
  `AshTigerBeetle.Resource.Builtins` moduledoc gives the fixes.

  When the resource compiles, it:

    * refuses an action that saves a row and creates Accounts or Transfers (a create or
      update action that calls `create_accounts` or `create_transfers`) when the data layer is
      not AshPostgres: only a database transaction can roll back the row when TigerBeetle
      refuses an event. A resource with no such action takes any data layer, also none: the
      generic actions write no row, and the calculations and aggregates read;
    * checks the options of every `AshTigerBeetle.Changes.CreateAccounts` and
      `AshTigerBeetle.Changes.CreateTransfers` change and compiles their field plans, so an
      unknown field, a missing `id`, a missing attribute or argument, or an id attribute
      without the type `AshTigerBeetle.Type.ID` stops the build;
    * declares the record metadata of each action with a change: `:tigerbeetle_transfers`
      as `{:array, AshTigerBeetle.CreateTransferResult}`, `:tigerbeetle_accounts` as
      `{:array, AshTigerBeetle.CreateAccountResult}`, unless the action declares it itself;
    * refuses the Ash templates `arg/1` and `tenant/0` as the source of a field: an
      argument has one form, `{:argument, name}`, and a function reads the tenant;
    * warns about a static flag list that TigerBeetle must refuse;
    * checks each generic action of a TigerBeetle operation, in the short form and in the
      long form: for a create, the list argument, its type and the options; for a read, the
      argument names, their types and the required arguments. It warns about an argument
      whose name looks like a filter field with a typo;
    * checks that the `account_id` option of the Account calculation
      (`AshTigerBeetle.Calculations.LookupAccount`) names an attribute of the type
      `AshTigerBeetle.Type.ID`, and makes the calculation `filterable? false` and
      `sortable? false`;
    * warns about a formula over the Account calculation that Ash can filter or sort by;
    * changes each `tigerbeetle_*` aggregate into a calculation with the same name;
    * warns about an Ash aggregate, or an inline aggregate in a formula, that reads a value
      from TigerBeetle, and names the `tigerbeetle_*` entity to use;
    * warns about a `tigerbeetle_*` aggregate that reads no value from TigerBeetle, or whose
      `type` is not the type of its field.
  """

  alias AshTigerBeetle.Resource.GeneratedActions

  # `tigerbeetle_id`, added to Ash's attributes section as uuid_primary_key
  # is (ash: lib/ash/resource/dsl.ex).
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

  # `tigerbeetle_count` .. `tigerbeetle_list`, added to Ash's aggregates section. Each copies
  # the Ash entity of its kind, so it takes the same arguments and options, and builds the
  # same Ash.Resource.Aggregate struct (Spark adds an entity to a section that is not
  # patchable only when it builds the struct of an entity there). The `implementation`
  # field marks it: the compile step (`Compile.Calculations`) changes each marked aggregate into a
  # calculation after Ash's transformers. `filterable?` and `sortable?` are fixed to false,
  # because no data layer has the value. `type` is the type of the field that the
  # aggregate reads; count, exists and avg have a type that does not depend on the field.
  @typed_kinds [:sum, :min, :max, :first, :list]

  # One example for each kind, for the reference page. `wallets` is a relationship, and
  # `credits_posted` a calculation of the related resource over its Account.
  @aggregate_examples %{
    count: """
    tigerbeetle_count :funded_wallets, :wallets do
      filter expr(credits_posted > 0)
    end
    """,
    exists: """
    tigerbeetle_exists :has_funded_wallet, :wallets do
      filter expr(credits_posted > 0)
    end
    """,
    sum:
      "tigerbeetle_sum :balance, :wallets, :credits_posted, type: AshTigerBeetle.Type.Amount, default: 0",
    min:
      "tigerbeetle_min :smallest_balance, :wallets, :credits_posted, type: AshTigerBeetle.Type.Amount",
    max:
      "tigerbeetle_max :largest_balance, :wallets, :credits_posted, type: AshTigerBeetle.Type.Amount",
    avg: "tigerbeetle_avg :average_balance, :wallets, :credits_posted",
    first: """
    tigerbeetle_first :newest_balance, :wallets, :credits_posted do
      type AshTigerBeetle.Type.Amount
      sort opened_at: :desc
    end
    """,
    list: """
    tigerbeetle_list :balances, :wallets, :credits_posted do
      type AshTigerBeetle.Type.Amount
      sort :opened_at
    end
    """
  }

  @aggregate_entities (for section <- Ash.Resource.Dsl.sections(),
                           section.name == :aggregates,
                           entity <- section.entities,
                           entity.name in [:count, :sum, :min, :max, :avg, :exists, :first, :list] do
                         kind = entity.name

                         # Ash also takes a resource module (an aggregate over a resource with
                         # no relationship); the compile step refuses one, so the text says so.
                         schema =
                           entity.schema
                           |> Keyword.drop([:filterable?, :sortable?])
                           |> Keyword.update!(
                             :relationship_path,
                             &Keyword.put(
                               &1,
                               :doc,
                               "The relationship or relationship path to use for the aggregate. " <>
                                 "A resource module, which Ash takes for an aggregate with no " <>
                                 "relationship, is refused: the aggregate loads its rows through " <>
                                 "a relationship."
                             )
                           )

                         schema =
                           if kind in @typed_kinds do
                             schema ++
                               [
                                 type: [
                                   type: Ash.OptionsHelpers.ash_type(),
                                   required: true,
                                   doc:
                                     "The type of the field that the aggregate reads. The " <>
                                       "aggregate has this type#{if kind == :list, do: " as the type of each element", else: ""}."
                                 ],
                                 constraints: [
                                   type: :keyword_list,
                                   default: [],
                                   doc: "The constraints of `type`."
                                 ]
                               ]
                           else
                             schema
                           end

                         # Ash's text of a join filter points to "the aggregates guide", which
                         # is Ash's guide, not a page of this package.
                         nested =
                           for {key, entities} <- entity.entities do
                             {key,
                              for nested_entity <- entities do
                                if nested_entity.name == :join_filter,
                                  do: %{
                                    nested_entity
                                    | describe: """
                                      Declares a join filter on the aggregate: a filter on the
                                      rows of one step of the relationship path. See
                                      [the aggregates guide of Ash](https://hexdocs.pm/ash/aggregates.html).
                                      """
                                  },
                                  else: nested_entity
                              end}
                           end

                         %{
                           entity
                           | name: :"tigerbeetle_#{kind}",
                             entities: nested,
                             describe: """
                             Declares a `#{kind}` aggregate that runs in memory instead of as
                             SQL, for an aggregate that reads a value from TigerBeetle: the
                             Account calculation (`lookup_account`) of the related resource, or
                             a field that refers to it, in the field, the filter or the sort.

                             It takes the arguments and options of
                             `d:Ash.Resource.Dsl.aggregates.#{kind}`#{if kind in @typed_kinds, do: ", plus `type` and its `constraints`", else: ""}.
                             The extension changes it into a calculation with the same name,
                             which loads the related rows (one lookup for all rows of a read)
                             and computes the value as Ash computes the aggregate. No data
                             layer has the value, so a filter or a sort by it is refused.

                             Each load reads all related rows into memory, so the cost grows
                             with their number. A value that the actor may not see (a field
                             policy of the related resource) makes the aggregate an
                             `Ash.ForbiddenField` for that record. See the reading guide.

                             With `multitenancy :bypass`, it reads the related rows of every
                             tenant, and the Account calculation does not run the tenant check
                             on them. See the multitenancy guide.
                             """,
                             examples: [Map.fetch!(@aggregate_examples, kind)],
                             schema: schema,
                             auto_set_fields:
                               entity.auto_set_fields ++
                                 [
                                   implementation: AshTigerBeetle.Calculations.Aggregate,
                                   filterable?: false,
                                   sortable?: false
                                 ]
                         }
                       end)

  # The one section of the extension: settings of the TigerBeetle building blocks of the
  # resource. Every building block of the resource reads it, so none can be forgotten (an
  # option on each change and each action would fail open for the one that has no option).
  # `tenant_check` is in `no_depend_modules`: Spark makes a module name in an option a
  # compile-time dependency (`mix xref graph` labels the edge `compile`), so the resource
  # would compile again each time the check module changes.
  @tigerbeetle_section %Spark.Dsl.Section{
    name: :tigerbeetle,
    describe: "Settings of the TigerBeetle building blocks of the resource.",
    no_depend_modules: [:tenant_check],
    examples: [
      """
      tigerbeetle do
        tenant_check MyApp.TenantLedgers
      end
      """
    ],
    schema: [
      tenant_check: [
        type: {:custom, AshTigerBeetle.TenantCheck, :validate_option, []},
        required: false,
        doc: """
        The module that tells which ledgers and codes belong to a tenant. It implements
        `AshTigerBeetle.TenantCheck`: `check(tenant, pairs)` returns `:ok` or
        `{:error, reason}`. The changes and the generic actions that send events call it
        before their first request, and the read actions and the Account calculation call it
        on what they read. The option takes a module name, not a function: a function capture
        in a resource is a compile-time dependency on its module. See
        `AshTigerBeetle.TenantCheck`.
        """
      ]
    ]
  }

  use Spark.Dsl.Extension,
    sections: [@tigerbeetle_section],
    dsl_patches: [
      %Spark.Dsl.Patch.AddEntity{section_path: [:attributes], entity: @tigerbeetle_id}
      | for(
          entity <- @aggregate_entities,
          do: %Spark.Dsl.Patch.AddEntity{section_path: [:aggregates], entity: entity}
        ) ++
          for(
            entity <- GeneratedActions.entities(),
            do: %Spark.Dsl.Patch.AddEntity{section_path: [:actions], entity: entity}
          )
    ],
    imports: [AshTigerBeetle.Resource.Builtins],
    transformers: [AshTigerBeetle.Resource.Transformers.Compile],
    verifiers: [
      AshTigerBeetle.Resource.Verifiers.RowChanges,
      AshTigerBeetle.Resource.Verifiers.GenericActions,
      AshTigerBeetle.Resource.Verifiers.Calculations
    ]
end
