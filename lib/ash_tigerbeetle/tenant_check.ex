defmodule AshTigerBeetle.TenantCheck do
  @moduledoc """
  The callback of a tenant check: one function that tells the extension which ledgers and
  codes belong to a tenant.

  A resource declares the module once, in its `tigerbeetle` section:

      defmodule MyApp.Wallet do
        use Ash.Resource,
          data_layer: AshPostgres.DataLayer,
          extensions: [AshTigerBeetle.Resource]

        tigerbeetle do
          tenant_check MyApp.TenantLedgers
        end
      end

      defmodule MyApp.TenantLedgers do
        @behaviour AshTigerBeetle.TenantCheck

        # The body is yours: a map in the code, a config, or a database query.
        @ledgers %{"acme" => [1, 2], "globex" => [3]}

        @impl true
        def check(tenant, pairs) do
          allowed = Map.get(@ledgers, tenant, [])

          case Enum.reject(pairs, fn {_kind, ledger, _code} -> ledger in allowed end) do
            [] -> :ok
            outside -> {:error, {:outside_tenant, outside}}
          end
        end
      end

  Every building block of the resource that sends events or reads them calls the function:
  the changes `create_accounts` and `create_transfers`, the generic actions that create
  Accounts and Transfers, the six read actions, and the Account calculation (the formulas and
  the `tigerbeetle_*` aggregates that read through it follow the resource that holds the
  calculation). Nothing runs for a resource that declares no module.

  ## The call

  `check(tenant, pairs)` gets:

    * `tenant`: the value that the caller gave, as Ash holds it in `changeset.tenant`,
      `input.tenant` and `context.tenant` (the calculation). It is a string or a struct that implements `Ash.ToTenant`, whatever the
      strategy of the multitenancy (`:attribute` or `:context`). It is `nil` when the caller
      gave none: **the extension
      calls the function in that case too**, so the function decides. Ash refuses a missing
      tenant on a row action of a multitenant resource, but not on a generic action. A
      function that must refuse a call with no tenant refuses `nil`.
    * `pairs`: the distinct `{kind, ledger, code}` of the events of one write, or of the
      records that one read got, in the order of the first. `kind` is `:account` or
      `:transfer`, because the codes of Accounts and the codes of Transfers are two separate
      spaces. The function is called once for each change, once for each call of a generic
      action, and once for each run of the Account calculation (every row of a read in one
      call), never with an empty list. A body that reads a database costs one query for each
      call. The function cannot tell a read from a write: one function answers both.

  The function returns `:ok`, or `{:error, reason}`, which fails the whole call with an
  `AshTigerBeetle.Error.TenantCheck` (class `forbidden`) and the reason in its message. The
  extension drops no single event, because what to do with an event outside the tenant is a
  decision of the domain. A function that raises, or returns another value, fails the call:
  Ash raises it as an `Ash.Error.Unknown`, for a write and for a read. A write fails before its
  first request. A read has fetched its records already (see "Reads").

  The reason is for the server: a client of AshJsonApi or AshGraphql, and an AshPhoenix form,
  get the fixed text "the tenant check refused the call" (the guide "JSON:API and GraphQL",
  section "Errors"), because a reason can name the ledgers of another tenant. For a text of
  your own, use the error handler of AshJsonApi or AshGraphql.

  ## Reads

  A read calls the function on what it got from TigerBeetle, before it converts and returns
  it. The records are the raw records of TigerBeetle, so the function always sees integers.
  An id that a lookup did not find is skipped, and a read that found nothing makes no call.
  A record outside the tenant fails the whole read: the extension drops no single record.

  `get_account_balances` is the exception. Its result has no ledger, so with a tenant check
  it looks the Account up first, calls the function with the Account, and reads the balances
  only if the function allows. A missing Account is `AshTigerBeetle.Error.AccountNotFound`,
  or `{:ok, []}` with the option `check_empty: false`, as without a check; both make no read.
  An action with no tenant check sends the same requests as before.

  The Account calculation does not call the function in a read that Ash marks as reading
  every tenant (`:bypass_all`): a `tigerbeetle_*` aggregate with `multitenancy :bypass`, and
  a read action with `multitenancy :bypass_all`. Such a read has no tenant to check against,
  and your policies decide who may make it. A read action with `multitenancy :bypass` keeps
  the check, with the tenant of the caller. See the guide "Multitenancy".

  Every read except `get_account_balances` fetches the records before it checks them: a
  record of another tenant reaches the memory of the process, and the caller gets nothing.

  A refusal and a missing record differ on every read: the caller learns that an id exists
  and is not its own. The ids that the extension generates are hard to guess, and the
  function can choose its reason, but the difference stays.

  ## Post and void

  A post or void Transfer can leave `ledger` and `code` at 0, and TigerBeetle then takes them
  from the pending Transfer. The caller names the pending Transfer by its id, so an event
  with 0 can post or void a pending Transfer of another tenant, and the function cannot see
  that. A resource with a tenant check therefore refuses such an event before it asks the
  function: write the ledger and the code of the pending Transfer. TigerBeetle rejects a
  different value. A `defaults` option of the change gives them to every spec.

  ## What the check does not do

    * It separates two tenants only if they share no ledger. A ledger that two tenants use
      cannot tell their events apart.
    * One action with an Account change and a Transfer change calls the function twice, one
      call for each change. The first change sends its Accounts before the second change
      builds its Transfers, so the Accounts are stored when the check of the Transfers
      refuses: the row rolls back, and TigerBeetle does not. No building block sends
      Accounts and Transfers in one call, so the extension cannot check them together.
    * The resource must list a `multitenancy` of Ash for Ash to scope its rows; this check
      only decides about the events.
  """

  @typedoc "One distinct event type of a call: the kind, the ledger and the code."
  @type pair :: {:account | :transfer, non_neg_integer(), non_neg_integer()}

  @doc """
  Tells whether the events of one call belong to the tenant.

  Return `:ok` to let the call send its events, or `{:error, reason}` to fail the whole call.
  """
  @callback check(tenant :: term(), pairs :: [pair()]) :: :ok | {:error, term()}

  @doc false
  # The option type of `tenant_check`: the name of a module. A function or a capture is
  # refused with the reason, because a remote capture in a resource is a compile-time
  # dependency on its module: the resource compiles again each time that module changes.
  # The section lists the option in `no_depend_modules`, because Spark otherwise makes a
  # module name in an option a compile-time dependency too.
  def validate_option(module) when is_atom(module) and module not in [nil, true, false] do
    if String.starts_with?(Atom.to_string(module), "Elixir.") do
      {:ok, module}
    else
      {:error, "expected the name of a module, got the atom #{inspect(module)}"}
    end
  end

  def validate_option(other) do
    {:error,
     "expected the name of a module that implements AshTigerBeetle.TenantCheck, got: " <>
       "#{inspect(other)}. A function or a capture is not accepted: a capture makes the " <>
       "resource depend on the module of the function when it compiles"}
  end
end
