defmodule AshTigerBeetle.Changes.ResultsTest do
  # Unit tests of the step that maps the results of one create request to result entries
  # or errors. They need no TigerBeetle call: no case here is a chain whose cause is
  # `exists`, which is the one case that makes a lookup.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Changes.Results
  alias AshTigerBeetle.{CreateAccountResult, CreateTransferResult, Error}
  alias AshTigerBeetle.Type.ID

  @sources %{amount: :amount, debit_account_id: :from_account_id}

  # One event as the plan build gives it: the tigerbeetlex struct, the Ash source of each
  # field and the path.
  defp transfer(id, flags \\ []) do
    struct = %TigerBeetlex.Transfer{
      id: ID.to_wire(id),
      flags: struct!(TigerBeetlex.TransferFlags, Map.new(flags, &{&1, true}))
    }

    {struct, @sources, []}
  end

  defp account(id, flags \\ []) do
    struct = %TigerBeetlex.Account{
      id: ID.to_wire(id),
      flags: struct!(TigerBeetlex.AccountFlags, Map.new(flags, &{&1, true}))
    }

    {struct, %{ledger: :ledger}, []}
  end

  defp result(status, timestamp \\ 0),
    do: %TigerBeetlex.CreateTransferResult{status: status, timestamp: timestamp}

  defp ids(count), do: for(_ <- 1..count, do: AshTigerBeetle.ID.generate())

  describe "map/3, for a row action" do
    test "no event gives no entry" do
      assert Results.map(:transfer, [], []) == {:ok, []}
    end

    test "created and exists give one entry for each event, in the order of the events" do
      [a, b] = ids(2)

      assert {:ok,
              [
                %CreateTransferResult{id: ^a, status: :created, timestamp: 11},
                %CreateTransferResult{id: ^b, status: :exists, timestamp: 12}
              ]} =
               Results.map(:transfer, [transfer(a), transfer(b)], [
                 result(:created, 11),
                 result(:exists, 12)
               ])
    end

    test "a refused event that is not linked gives one error with its index and no chain" do
      [a] = ids(1)

      assert {:error, [error]} =
               Results.map(:transfer, [transfer(a)], [result(:debit_account_not_found)])

      assert %Error.CreateTransfer{
               status: :debit_account_not_found,
               index: 0,
               id: ^a,
               chain: nil,
               fields: [:from_account_id]
             } = error

      assert Exception.message(error) == "create_transfers[0]: debit_account_not_found"
    end

    test "a refused chain gives one error, on its cause, with the range of the chain" do
      [a, b, c] = ids(3)
      events = [transfer(a, [:linked]), transfer(b, [:linked]), transfer(c)]

      results = [
        result(:linked_event_failed),
        result(:exceeds_credits),
        result(:linked_event_failed)
      ]

      assert {:error, [error]} = Results.map(:transfer, events, results)

      assert %Error.CreateTransfer{status: :exceeds_credits, index: 1, id: ^b, fields: [:amount]} =
               error

      assert error.chain == 0..2
      assert Exception.message(error) == "create_transfers[1] (chain 0..2): exceeds_credits"
    end

    test "Accounts give Account entries and Account errors" do
      [a, b] = ids(2)

      assert {:ok, [%CreateAccountResult{id: ^a, status: :created, timestamp: 5}]} =
               Results.map(:account, [account(a)], [result(:created, 5)])

      assert {:error, [error]} =
               Results.map(:account, [account(b)], [result(:ledger_must_not_be_zero)])

      assert %Error.CreateAccount{status: :ledger_must_not_be_zero, index: 0, fields: [:ledger]} =
               error

      assert Exception.message(error) == "create_accounts[0]: ledger_must_not_be_zero"
    end
  end

  describe "per_event/3, for a generic action" do
    test "one result for each event, in list order: an entry or the error of that event" do
      [a, b, c] = ids(3)

      assert {:ok, [first, second, third]} =
               Results.per_event(:transfer, [transfer(a), transfer(b), transfer(c)], [
                 result(:created, 7),
                 result(:exceeds_credits),
                 result(:exists, 3)
               ])

      assert %CreateTransferResult{id: ^a, status: :created, timestamp: 7} = first

      assert %Error.CreateTransfer{id: ^b, status: :exceeds_credits, index: 1, chain: nil} =
               second

      assert %CreateTransferResult{id: ^c, status: :exists, timestamp: 3} = third
    end

    test "each event of a refused chain gets its own error with the status TigerBeetle gave" do
      [a, b, c] = ids(3)
      events = [transfer(a, [:linked]), transfer(b), transfer(c)]

      results = [
        result(:linked_event_failed),
        result(:credit_account_not_found),
        result(:created, 9)
      ]

      assert {:ok, [first, second, third]} = Results.per_event(:transfer, events, results)

      assert %Error.CreateTransfer{status: :linked_event_failed, index: 0} = first
      assert first.chain == 0..1
      assert %Error.CreateTransfer{status: :credit_account_not_found, index: 1} = second
      assert second.chain == 0..1
      assert %CreateTransferResult{id: ^c, status: :created} = third
    end
  end

  describe "another count of results than of events" do
    # The code pairs an event with its result by position, so no result can be matched
    # when the counts differ. The call stops and gives both counts.
    for {label, results} <- [
          {"fewer results", quote(do: [result(:created)])},
          {"no result", []},
          {"more results", quote(do: [result(:created), result(:created), result(:created)])}
        ] do
      test "#{label}: map/3 and per_event/3 raise with the two counts" do
        [a, b] = ids(2)
        events = [transfer(a), transfer(b)]
        results = unquote(results)

        message =
          ~r/create_transfers answered with #{length(results)} results for 2 events.*look them up by id/s

        assert_raise RuntimeError, message, fn -> Results.map(:transfer, events, results) end

        assert_raise RuntimeError, message, fn ->
          Results.per_event(:transfer, events, results)
        end
      end
    end

    test "the message names the Account operation for Accounts" do
      [a] = ids(1)

      assert_raise RuntimeError, ~r/create_accounts answered with 0 results for 1 events/, fn ->
        Results.map(:account, [account(a)], [])
      end
    end
  end
end
