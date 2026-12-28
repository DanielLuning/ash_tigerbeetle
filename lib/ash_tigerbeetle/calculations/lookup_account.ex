defmodule AshTigerBeetle.Calculations.LookupAccount do
  @moduledoc """
  A calculation that gives the TigerBeetle Account of each record, as an
  `AshTigerBeetle.Account`, with every field that TigerBeetle stores.

      attributes do
        tigerbeetle_id :account_id
      end

      calculations do
        calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)
      end

  `lookup_account/1` comes from `AshTigerBeetle.Resource.Builtins`; the module form
  `{AshTigerBeetle.Calculations.LookupAccount, account_id: :account_id}` is the same.

  The resource must list the `AshTigerBeetle.Resource` extension, in both forms. Without
  it, the calculation raises when it runs.

  ## Options

    * `:account_id` - the attribute of the same resource that holds the Account id.
      Required. The resource checks when it compiles that the attribute exists and has
      the type `AshTigerBeetle.Type.ID`.

  ## Behaviour

  One load of the calculation for any number of records sends one `lookup_accounts`
  request with the distinct ids, or several when the ids are more than
  `config :ash_tigerbeetle, :request_events_max` (see `AshTigerBeetle.Client`). Ash calls the
  calculation once for each read, and once for each page or batch of a stream.

    * A record whose attribute is `nil` gets `nil`: it refers to no Account.
    * An id that TigerBeetle does not know fails the whole read with one
      `AshTigerBeetle.Error.AccountNotFound` for each missing id. Ash has no way to give an
      error to one record of a read.
    * In the result, a zero `user_data_128`, `ledger` or `code` is `nil`
      (see `AshTigerBeetle.Account`).

  ## Balances and other values

  The extension gives the Account and no balance formula: TigerBeetle stores four
  balances, and what a "balance" is depends on how the application uses its Accounts.
  Write each value as an Ash expression on this calculation. Ash runs the calculation once
  for all of them, so they cost one lookup together:

      calculate :credits_posted, AshTigerBeetle.Type.Amount, expr(account[:credits_posted]),
        filterable?: false,
        sortable?: false

      calculate :spendable, :integer,
        expr(account[:credits_posted] - account[:debits_posted] - account[:debits_pending]),
        filterable?: false,
        sortable?: false

  ## Policies

  Ash does not authorise what a calculation reads. To hide the Account from some actors,
  declare this calculation with `public?: true` and give it a field policy. A formula over it
  needs a field policy of its own: Ash does not apply the policy of a dependency to a
  calculation. When a simple check forbids the field, Ash does not run the calculation, so
  the actor causes no lookup. See the policies guide.

  ## Filters and sorts

  The value comes from TigerBeetle, not from the database, so the database cannot filter or
  sort by it. The extension always makes this calculation `filterable? false` and
  `sortable? false`, so Ash refuses a filter or a sort by it with a clear error.

  Declare each expression calculation over it with `filterable? false` and
  `sortable? false` too, as in the examples. Without them, a filter or a sort by the
  formula fails on AshPostgres with an unclear error. This also applies to a formula on
  another resource that reads the Account through a relationship, such as
  `expr(wallet.account[:credits_posted])`, and to a formula over another formula.

  The extension does not change a formula. It gives a compile warning for each formula that
  does not set both, on each resource that uses the `AshTigerBeetle.Resource` extension. The
  warning follows relationships and formulas to other resources. A formula is an Ash
  expression, so a resource without the extension can have one over the Account of a
  related resource. Such a resource gets no check, so set both options there yourself.
  """

  use Ash.Resource.Calculation

  alias AshTigerBeetle.{Client, Read}
  alias AshTigerBeetle.Error.AccountNotFound
  alias AshTigerBeetle.Resource.Required
  alias AshTigerBeetle.Type.ID

  @impl true
  def init(opts) do
    case Keyword.fetch(opts, :account_id) do
      {:ok, name} when is_atom(name) and name != nil ->
        case Keyword.keys(opts) -- [:account_id] do
          [] -> {:ok, opts}
          unknown -> {:error, "unknown options #{inspect(unknown)}; the option is :account_id"}
        end

      _ ->
        {:error, "the option :account_id must name the attribute that holds the Account id"}
    end
  end

  @impl true
  def load(_query, opts, _context), do: [opts[:account_id]]

  @impl true
  def calculate(records, opts, context) do
    # The calculation context has no resource (nil, probe Ash 3.38.1): the records name it.
    resource =
      case records do
        [%{__struct__: struct} | _] -> struct
        _other -> nil
      end

    if resource, do: Required.check!(resource, "the calculation #{inspect(__MODULE__)}")

    meta = AshTigerBeetle.Telemetry.meta(resource, nil, :calculation)

    AshTigerBeetle.Telemetry.action_span(meta, context.tracer, fn ->
      accounts(records, opts, resource, context.tenant, bypass_all?(context))
    end)
  end

  # Ash marks a read that reads every tenant with `:bypass_all`: an aggregate with
  # `multitenancy :bypass` (in the private context) and a read action with
  # `multitenancy :bypass_all` (in the context). Such a read has no tenant to check
  # against, so the tenant check does not run, and the policies decide who may make it.
  defp bypass_all?(context) do
    case context.source_context do
      %{private: %{multitenancy: :bypass_all}} -> true
      %{multitenancy: :bypass_all} -> true
      _other -> false
    end
  end

  defp accounts(records, opts, resource, tenant, bypass_all?) do
    # Keyed by the 16-byte form, so two spellings of one id are one Account.
    wires = Enum.map(records, &wire(Map.get(&1, opts[:account_id])))
    wanted = wires |> Enum.reject(&is_nil/1) |> Enum.uniq()

    # The tenant check of the resource that holds the calculation runs on the raw Accounts,
    # once for each run of the calculation: every record of the read, in one call.
    with {:ok, raw} <- lookup(wanted),
         :ok <- check(bypass_all?, resource, tenant, raw) do
      accounts = Map.new(raw, &{&1.id, Read.account(&1)})

      case Enum.reject(wanted, &Map.has_key?(accounts, &1)) do
        [] ->
          {:ok, Enum.map(wires, &(&1 && Map.fetch!(accounts, &1)))}

        missing ->
          {:error,
           Enum.map(
             missing,
             &AccountNotFound.exception(account_id: ID.from_wire(&1), field: opts[:account_id])
           )}
      end
    end
  end

  defp check(true, _resource, _tenant, _raw), do: :ok

  defp check(false, resource, tenant, raw),
    do: AshTigerBeetle.Tenant.check_records(resource, tenant, :account, raw)

  defp wire(nil), do: nil
  defp wire(id), do: ID.to_wire(id)

  defp lookup([]), do: {:ok, []}
  defp lookup(wires), do: Client.lookup_accounts(wires)
end
