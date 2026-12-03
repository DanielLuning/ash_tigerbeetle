defmodule AshTigerBeetle.Actions.GenericActionsTest do
  # S2.3: AshTigerBeetle.Actions.CreateTransfers and CreateAccounts (design.md section 4.1,
  # items 2 and 3; section 4.6, item 1; section 6, item 7).
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test,
    only: [assert_tigerbeetle_calls: 2, refute_transfer: 1, assert_account: 2]

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.{CreateAccountResult, CreateTransferResult}
  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.Wallet

  defp run(action, args) do
    Wallet |> Ash.ActionInput.for_action(action, args) |> Ash.run_action()
  end

  defp transfer(ledger, from, to, amount, extra \\ []) do
    Map.merge(
      %{
        id: ID.generate(),
        debit_account_id: from,
        credit_account_id: to,
        amount: amount,
        ledger: ledger,
        code: 1
      },
      Map.new(extra)
    )
  end

  test "creates the Transfers in one request, returns the entries, writes no row" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)
    t1 = transfer(ledger, a, b, 4)
    t2 = transfer(ledger, b, a, 1)

    result =
      assert_tigerbeetle_calls([create_transfers: 1], fn ->
        run(:create_transfers, %{transfers: [t1, t2]})
      end)

    assert {:ok,
            [
              %CreateTransferResult{id: id1, status: :created, timestamp: ts1},
              %CreateTransferResult{id: id2, status: :created}
            ]} = result

    assert {id1, id2} == {t1.id, t2.id}
    assert ts1 == lookup(:transfer, t1.id).timestamp
    assert lookup(:account, b).credits_posted == 4
    assert Ash.read!(Wallet) == []
  end

  test "a retry with the same ids answers exists, which is success" do
    ledger = fresh_ledger()
    t = transfer(ledger, account!(ledger), account!(ledger), 2)

    assert {:ok, [%{status: :created}]} = run(:create_transfers, %{transfers: [t]})
    assert {:ok, [%{status: :exists}]} = run(:create_transfers, %{transfers: [t]})
  end

  test "a refused Transfer gives a result with its error, index and path; the others are stored" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)
    good = transfer(ledger, a, b, 1)
    bad = transfer(ledger, ID.generate(), b, 1)

    # One result for each event (research-6je.46): the stored one, then the refused one,
    # which is the error itself (research-6je.35).
    assert {:ok, [%CreateTransferResult{id: good_id, status: :created}, error]} =
             run(:create_transfers, %{transfers: [good, bad]})

    assert good_id == good.id

    assert %Error.CreateTransfer{
             status: :debit_account_not_found,
             index: 1,
             fields: [:debit_account_id],
             path: [:transfers, 1]
           } = error

    assert lookup(:transfer, good.id).amount == 1
  end

  test "linked Transfers are all-or-nothing" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)
    first = transfer(ledger, a, b, 1, flags: [:linked])
    bad = transfer(ledger, ID.generate(), b, 1)

    assert {:ok, [%{status: :linked_event_failed}, %{status: :debit_account_not_found}]} =
             run(:create_transfers, %{transfers: [first, bad]})

    refute_transfer(first.id)
  end

  for {label, value} <- [{"nil", nil}, {"an empty list", []}] do
    test "#{label} sends no request and returns []" do
      result =
        assert_tigerbeetle_calls([], fn ->
          run(:create_transfers, %{transfers: unquote(value)})
        end)

      assert result == {:ok, []}
    end
  end

  test "the argument option names another argument" do
    ledger = fresh_ledger()
    t = transfer(ledger, account!(ledger), account!(ledger), 3)

    assert {:ok, [%{id: id}]} = run(:create_payouts, %{payouts: [t]})
    assert id == t.id
  end

  test "creates Accounts and returns the entries" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: ID.generate()

    accounts = [
      %{id: a, ledger: ledger, code: 7},
      %{id: b, ledger: ledger, code: 8, flags: [:history]}
    ]

    assert {:ok,
            [
              %CreateAccountResult{id: ^a, status: :created},
              %CreateAccountResult{id: ^b, status: :created}
            ]} = run(:create_accounts, %{accounts: accounts})

    assert_account(b, code: 8, flags: [:history])
  end

  test "a refused Account gives the error itself; the others are stored" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: ID.generate()

    assert {:ok, [%CreateAccountResult{status: :created}]} =
             run(:create_accounts, %{accounts: [%{id: a, ledger: ledger, code: 7}]})

    # The same id with another code, then a new Account (research-6je.35).
    accounts = [%{id: a, ledger: ledger, code: 8}, %{id: b, ledger: ledger, code: 9}]

    assert {:ok, [error, %CreateAccountResult{id: ^b, status: :created}]} =
             run(:create_accounts, %{accounts: accounts})

    assert %Error.CreateAccount{
             status: :exists_with_different_code,
             index: 0,
             id: ^a,
             fields: [:code],
             path: [:accounts, 0]
           } = error

    assert_account(a, code: 7)
    assert_account(b, code: 9)
  end

  test "an element that is not the typed struct is refused before any call" do
    ledger = fresh_ledger()
    t = transfer(ledger, account!(ledger), account!(ledger), 1)
    input = Ash.ActionInput.for_action(Wallet, :create_transfers, %{})

    result =
      assert_tigerbeetle_calls([], fn ->
        AshTigerBeetle.Changes.Run.generic(
          :transfer,
          # A raw map, as a resource without the extension and with an {:array, :map}
          # argument would pass it.
          %{input | arguments: %{transfers: [t]}},
          []
        )
      end)

    assert {:error, [%Ash.Error.Changes.InvalidArgument{path: [:transfers, 0]} = error]} =
             result

    assert Exception.message(error) =~ "each element must be AshTigerBeetle.Transfer"
  end

  test "a missing argument raises when the action runs, not a silent empty result" do
    input = Ash.ActionInput.for_action(Wallet, :create_payouts, %{})

    assert_raise ArgumentError, ~r/has no argument :transfers/, fn ->
      AshTigerBeetle.Changes.Run.generic(:transfer, input, [])
    end
  end

  test "a struct element without an amount is refused, also when Ash's cast is skipped" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)

    s =
      struct(AshTigerBeetle.Transfer,
        id: ID.generate(),
        debit_account_id: a,
        credit_account_id: b,
        ledger: ledger,
        code: 1
      )

    assert {:error, %Ash.Error.Invalid{}} = run(:create_transfers, %{transfers: [s]})

    input = Ash.ActionInput.for_action(Wallet, :create_transfers, %{})

    assert {:error, [%Ash.Error.Changes.InvalidAttribute{field: :amount, path: [:transfers, 0]}]} =
             AshTigerBeetle.Changes.Run.generic(
               :transfer,
               %{input | arguments: %{transfers: [s]}},
               []
             )

    refute_transfer(s.id)
  end

  test "an unknown option raises when the action runs" do
    input = Ash.ActionInput.for_action(Wallet, :create_transfers, %{})

    assert_raise ArgumentError, ~r/unknown options \[:nope\]/, fn ->
      AshTigerBeetle.Changes.Run.generic(:transfer, input, nope: 1)
    end
  end

  # The test replica runs with --development, which shrinks the batch size: 253 events of
  # 128 bytes fit in one request (probe, TigerBeetle 0.17.9), not 8189.
  test "the largest request the test replica takes: 253 events fit, 254 do not" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)
    transfers = for _ <- 1..253, do: transfer(ledger, a, b, 1)

    assert {:ok, entries} =
             assert_tigerbeetle_calls([create_transfers: 1], fn ->
               run(:create_transfers, %{transfers: transfers})
             end)

    assert length(entries) == 253
    assert lookup(:account, b).credits_posted == 253

    over = for _ <- 1..254, do: transfer(ledger, a, b, 1)

    assert {:error, %{errors: [%Error.Client{reason: :too_much_data}]}} =
             run(:create_transfers, %{transfers: over})

    assert lookup(:account, b).credits_posted == 253
  end

  test "more events than TigerBeetle takes in one request give too_much_data, no split" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)
    transfers = for _ <- 1..254, do: transfer(ledger, a, b, 1)

    assert {:error, error} =
             assert_tigerbeetle_calls([create_transfers: 1], fn ->
               run(:create_transfers, %{transfers: transfers})
             end)

    assert %Error.Client{reason: :too_much_data, events: 254} = hd(error.errors)
    assert lookup(:account, b).credits_posted == 0
  end
end
