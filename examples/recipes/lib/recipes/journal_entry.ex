defmodule Recipes.JournalEntry do
  @moduledoc """
  Recipe: multi-debit, multi-credit Transfers
  (<https://docs.tigerbeetle.com/coding/recipes/multi-debit-credit-transfers/>).

  One row for each compound journal entry. TigerBeetle has one debit and one credit for
  each Transfer, so the entry is a linked chain of Transfers, given as a list argument.
  `Recipes.JournalEntry.Legs` builds the chain for the recipe's four shapes.
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "journal_entries"
    repo Recipes.Repo
  end

  attributes do
    attribute :id, AshTigerBeetle.Type.ID,
      primary_key?: true,
      allow_nil?: false,
      default: &AshTigerBeetle.ID.generate/0,
      public?: true

    attribute :reference, :string, allow_nil?: false, public?: true
  end

  actions do
    defaults [:read]

    create :record do
      accept [:reference]
      argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
      change {AshTigerBeetle.Changes.CreateTransfers, transfers: {:argument, :transfers}}
    end
  end
end

defmodule Recipes.JournalEntry.Legs do
  @moduledoc """
  Builds the linked chains of the multi-debit, multi-credit recipe. Each function returns
  a list of Transfer maps for `Recipes.JournalEntry`'s `:record` action: a new id for each
  Transfer, and `linked` on every Transfer except the last. Keep the list to retry with
  the same ids.

  A leg is `{account_id, amount}`. `opts` holds `:ledger` and `:code`.
  """

  @amount_max AshTigerBeetle.Type.Amount.amount_max()

  @doc "One debit Account, several credit Accounts: one Transfer for each credit."
  def one_to_many(debit, credits, opts) do
    credits
    |> Enum.map(fn {credit, amount} -> transfer(debit, credit, amount, opts) end)
    |> link()
  end

  @doc "Several debit Accounts, one credit Account: one Transfer for each debit."
  def many_to_one(debits, credit, opts) do
    debits
    |> Enum.map(fn {debit, amount} -> transfer(debit, credit, amount, opts) end)
    |> link()
  end

  @doc """
  Several debits and several credits through a control Account: each debit to the
  control Account, then the control Account to each credit. The two sides must have the
  same total.
  """
  def many_to_many(debits, credits, control, opts) do
    total = fn legs -> legs |> Enum.map(&elem(&1, 1)) |> Enum.sum() end

    if total.(debits) != total.(credits) do
      raise ArgumentError,
            "the debits (#{total.(debits)}) and the credits (#{total.(credits)}) must have the same total"
    end

    (Enum.map(debits, fn {debit, amount} -> transfer(debit, control, amount, opts) end) ++
       Enum.map(credits, fn {credit, amount} -> transfer(control, credit, amount, opts) end))
    |> link()
  end

  @doc """
  Takes `total` from the debit Accounts, in order, each as much as it can, and credits it
  to `credit`. The debit Accounts need `debits_must_not_exceed_credits`. `setup` is a plain
  control Account and `limit` a control Account with `debits_must_not_exceed_credits`;
  both end at a net balance of zero. When the debit Accounts hold less than `total`
  together, the last Transfer fails with `exceeds_credits`, and so does the chain.
  """
  def balancing_debits(debits, credit, total, [setup: setup, limit: limit], opts) do
    contributions =
      Enum.map(debits, fn debit ->
        transfer(debit, setup, total, opts, [:balancing_debit, :balancing_credit])
      end)

    ([transfer(setup, limit, total, opts)] ++
       contributions ++
       [
         transfer(setup, credit, total, opts),
         transfer(limit, setup, @amount_max, opts, [:balancing_credit])
       ])
    |> link()
  end

  defp transfer(debit, credit, amount, opts, flags \\ []) do
    %{
      id: AshTigerBeetle.ID.generate(),
      debit_account_id: debit,
      credit_account_id: credit,
      amount: amount,
      ledger: Keyword.fetch!(opts, :ledger),
      code: Keyword.fetch!(opts, :code),
      flags: flags
    }
  end

  defp link(transfers) do
    {init, [last]} = Enum.split(transfers, -1)
    Enum.map(init, &Map.update!(&1, :flags, fn flags -> [:linked | flags] end)) ++ [last]
  end
end
