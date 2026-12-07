defmodule AshTigerBeetle.RequestSizeTest do
  # The request size of `config :ash_tigerbeetle, :request_events_max`: a lookup and the list
  # of a generic create action are split into requests of at most that many events, and a
  # linked chain is never cut. A row action, and a chain longer than the limit, get an input
  # error before any request.
  #
  # The tests change the app config, so the module is not async: ExUnit runs it after the
  # async modules, when no other test reads the value.
  use AshTigerBeetle.Test.DataCase, async: false

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2]

  alias AshTigerBeetle.{Client, CreateTransferResult, Error, ID}
  alias AshTigerBeetle.Client.Gate
  alias AshTigerBeetle.Test.Ledger.Wallet
  alias AshTigerBeetle.Type.ID, as: IDType

  setup do
    before = Application.fetch_env(:ash_tigerbeetle, :request_events_max)

    on_exit(fn ->
      # The config first: the step after it must not keep the value from the next test.
      case before do
        {:ok, value} -> Application.put_env(:ash_tigerbeetle, :request_events_max, value)
        :error -> Application.delete_env(:ash_tigerbeetle, :request_events_max)
      end

      # A test that blocks the shared client leaves it open for the next test.
      Gate.open(Client)
      assert Gate.state(Client) == :open, "the shared client is still blocked"
    end)
  end

  defp max!(value), do: Application.put_env(:ash_tigerbeetle, :request_events_max, value)

  defp run(action, args),
    do: Wallet |> Ash.ActionInput.for_action(action, args) |> Ash.run_action()

  defp transfer(ledger, from, to, flags \\ []) do
    %{
      id: ID.generate(),
      debit_account_id: from,
      credit_account_id: to,
      amount: 1,
      ledger: ledger,
      code: 1,
      flags: flags
    }
  end

  # A linked chain of `n` Transfers.
  defp chain(n, ledger, a, b) do
    for i <- 1..n, do: transfer(ledger, a, b, if(i < n, do: [:linked], else: []))
  end

  # The events of each create_transfers request of `fun`, in order.
  defp request_sizes(fun) do
    me = self()
    ref = make_ref()

    :telemetry.attach(
      ref,
      [:ash_tigerbeetle, :client, :request, :start],
      fn _event, _measurements, meta, _ ->
        if meta.caller == me and meta.operation == :create_transfers,
          do: send(me, {ref, meta.events})
      end,
      nil
    )

    result =
      try do
        fun.()
      after
        :telemetry.detach(ref)
      end

    {result, collect(ref, [])}
  end

  defp collect(ref, acc) do
    receive do
      {^ref, events} -> collect(ref, [events | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  describe "the setting" do
    test "defaults to 8189, the limit of a replica in TigerBeetle's default configuration" do
      Application.delete_env(:ash_tigerbeetle, :request_events_max)
      assert Client.request_events_max() == 8189
    end

    test "must be an integer from 1 to 8189" do
      for value <- [0, 8190, "253", nil] do
        max!(value)

        assert_raise ArgumentError,
                     ~r/request_events_max must be an integer from 1 to 8189/,
                     fn ->
                       Client.request_events_max()
                     end
      end
    end

    test "a wrong value stops the client at start" do
      max!(0)
      Process.flag(:trap_exit, true)

      assert {:error, {%ArgumentError{message: message}, _}} =
               Client.start_link(name: :"client_#{System.unique_integer([:positive])}")

      assert message =~ "request_events_max"
    end
  end

  describe "a lookup" do
    test "is split into requests of at most the limit, and keeps the order of the ids" do
      ledger = fresh_ledger()
      ids = for _ <- 1..7, do: account!(ledger)
      missing = ID.generate()
      max!(3)

      wire = Enum.map(ids ++ [missing], &IDType.to_wire/1)

      assert {:ok, accounts} =
               assert_tigerbeetle_calls([lookup_accounts: 3], fn ->
                 Client.lookup_accounts(wire)
               end)

      # TigerBeetle skips the missing id.
      assert Enum.map(accounts, &IDType.from_wire(&1.id)) == ids
    end

    test "of the Account calculation is split over its distinct ids" do
      ledger = fresh_ledger()
      from = account!(ledger)

      wallets =
        for deposit <- 1..5 do
          Wallet
          |> Ash.Changeset.for_create(:open, %{
            ledger: ledger,
            deposit: deposit,
            from_account_id: from
          })
          |> Ash.create!()
        end

      max!(2)

      loaded =
        assert_tigerbeetle_calls([lookup_accounts: 3], fn -> Ash.load!(wallets, :account) end)

      assert Enum.map(loaded, & &1.account.id) == Enum.map(wallets, & &1.account_id)
      assert Enum.map(loaded, & &1.account.credits_posted) == Enum.to_list(1..5)
    end

    test "with no ids sends nothing" do
      assert {:ok, []} = assert_tigerbeetle_calls([], fn -> Client.lookup_transfers([]) end)
    end
  end

  describe "a generic create action" do
    test "with Accounts splits its list and never cuts a linked chain" do
      ledger = fresh_ledger()
      max!(3)

      accounts =
        for flags <- [[], [:linked], [:linked], [], [:linked], []],
            do: %{id: ID.generate(), ledger: ledger, code: 1, flags: flags}

      me = self()
      ref = make_ref()

      :telemetry.attach(
        ref,
        [:ash_tigerbeetle, :client, :request, :start],
        fn _, _, meta, _ ->
          if meta.caller == me and meta.operation == :create_accounts,
            do: send(me, {ref, meta.events})
        end,
        nil
      )

      result =
        try do
          run(:create_accounts, %{accounts: accounts})
        after
          :telemetry.detach(ref)
        end

      # Groups of 1, 3 and 2 events: the requests hold 1, 3 and 2.
      assert collect(ref, []) == [1, 3, 2]
      assert {:ok, results} = result
      assert Enum.map(results, & &1.id) == Enum.map(accounts, & &1.id)
      assert Enum.all?(results, &(&1.status == :created))
    end

    test "splits its list into requests and never cuts a linked chain" do
      ledger = fresh_ledger()
      [a, b] = for _ <- 1..2, do: account!(ledger)
      max!(4)

      # Groups of 1, 3, 2, 1 and 4 events: the requests hold 4 (1 + 3), 3 (2 + 1) and 4.
      list =
        [transfer(ledger, a, b)] ++
          chain(3, ledger, a, b) ++
          chain(2, ledger, a, b) ++ [transfer(ledger, a, b)] ++ chain(4, ledger, a, b)

      {result, sizes} = request_sizes(fn -> run(:create_transfers, %{transfers: list}) end)

      assert sizes == [4, 3, 4]
      assert {:ok, results} = result
      assert Enum.map(results, & &1.id) == Enum.map(list, & &1.id)
      assert Enum.all?(results, &match?(%CreateTransferResult{status: :created}, &1))
      assert lookup(:account, b).credits_posted == length(list)
    end

    test "keeps a failed chain's refusals and the other results in list order" do
      ledger = fresh_ledger()
      [a, b] = for _ <- 1..2, do: account!(ledger)
      max!(2)

      # The second event of the chain names an Account that does not exist.
      [c1, c2] = chain(2, ledger, a, b)
      bad = %{c2 | credit_account_id: ID.generate()}
      list = [transfer(ledger, a, b), c1, bad, transfer(ledger, a, b)]

      {result, sizes} = request_sizes(fn -> run(:create_transfers, %{transfers: list}) end)

      assert sizes == [1, 2, 1]

      assert {:ok,
              [
                %CreateTransferResult{status: :created},
                %Error.CreateTransfer{status: :linked_event_failed, index: 1, chain: 1..2},
                %Error.CreateTransfer{status: :credit_account_not_found, index: 2, chain: 1..2},
                %CreateTransferResult{status: :created}
              ]} = result
    end

    test "refuses a chain longer than the limit before any request" do
      ledger = fresh_ledger()
      [a, b] = for _ <- 1..2, do: account!(ledger)
      max!(3)

      list = [transfer(ledger, a, b)] ++ chain(4, ledger, a, b)

      assert {:error, error} =
               assert_tigerbeetle_calls([], fn ->
                 run(:create_transfers, %{transfers: list})
               end)

      assert %Ash.Error.Changes.InvalidArgument{field: :transfers, message: message} =
               hd(error.errors)

      assert message =~ "the linked chain of elements 1..4 has 4 Transfers"
      assert message =~ "at most 3"
    end

    test "an error between two requests: the first request is stored, a retry is safe" do
      ledger = fresh_ledger()
      [a, b] = for _ <- 1..2, do: account!(ledger)
      max!(2)
      list = for _ <- 1..4, do: transfer(ledger, a, b)

      # The client blocks after the first request, so the second one fails as a whole.
      me = self()
      ref = make_ref()

      :telemetry.attach(
        ref,
        [:ash_tigerbeetle, :client, :request, :stop],
        fn _event, _measurements, meta, _ ->
          if meta.caller == me and meta.operation == :create_transfers do
            :telemetry.detach(ref)
            Gate.block(Client, :client_release_too_high)
          end
        end,
        nil
      )

      assert {:error, error} = run(:create_transfers, %{transfers: list})

      assert %Error.Client{reason: :client_release_too_high, events: 2} =
               client_error = hd(error.errors)

      # The error keeps the results of the first request; the last two events are unknown.
      first_two = list |> Enum.take(2) |> Enum.map(& &1.id)

      assert [%CreateTransferResult{status: :created}, %CreateTransferResult{status: :created}] =
               client_error.results

      assert Enum.map(client_error.results, & &1.id) == first_two

      # Open the shared client at once: a wait for its poll could fail on a slow runner and
      # leave the client blocked for the next tests. The release test covers the poll.
      Gate.open(Client)
      assert Gate.state(Client) == :open
      assert lookup(:account, b).credits_posted == 2

      assert {:ok, results} = run(:create_transfers, %{transfers: list})
      assert Enum.map(results, & &1.status) == [:exists, :exists, :created, :created]
      assert lookup(:account, b).credits_posted == 4
    end
  end

  describe "a value above the replica's limit" do
    test "gets too_much_data, a configuration error, and nothing of that request is stored" do
      ledger = fresh_ledger()
      [a, b] = for _ <- 1..2, do: account!(ledger)
      # The test replica takes 253 events in one request.
      max!(300)
      list = for _ <- 1..254, do: transfer(ledger, a, b)

      assert {:error, error} =
               assert_tigerbeetle_calls([create_transfers: 1], fn ->
                 run(:create_transfers, %{transfers: list})
               end)

      assert %Error.Client{reason: :too_much_data, events: 254} = client_error = hd(error.errors)

      assert Exception.message(client_error) =~
               "TigerBeetle create_transfers failed: too_much_data (254 events in one request)"

      assert lookup(:account, b).credits_posted == 0
    end
  end

  describe "a row action" do
    test "with more events than the limit is refused before any request" do
      ledger = fresh_ledger()
      [a, b] = for _ <- 1..2, do: account!(ledger)
      max!(2)

      assert {:error, error} =
               assert_tigerbeetle_calls([], fn ->
                 Wallet
                 |> Ash.Changeset.for_create(:fund_many, %{
                   ledger: ledger,
                   deposit: 1,
                   transfers: chain(3, ledger, a, b)
                 })
                 |> Ash.create()
               end)

      assert %Ash.Error.Changes.InvalidArgument{field: :transfers, message: message} =
               hd(error.errors)

      assert message =~ "the action has 3 Transfers"
      assert Ash.read!(Wallet) == []
    end

    test "with a list argument over the limit is refused in the changeset, before the write" do
      ledger = fresh_ledger()
      [a, b] = for _ <- 1..2, do: account!(ledger)
      max!(2)

      changeset =
        Ash.Changeset.for_create(Wallet, :fund_many, %{
          ledger: ledger,
          deposit: 1,
          transfers: chain(3, ledger, a, b)
        })

      refute changeset.valid?
      assert [%Ash.Error.Changes.InvalidArgument{field: :transfers}] = changeset.errors
    end
  end
end
