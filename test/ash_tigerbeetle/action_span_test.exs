defmodule AshTigerBeetle.ActionSpanTest do
  # The action span: one span for the TigerBeetle work of each entry point call (a row
  # action's change, a generic create action, a read action, the Account calculation), as a
  # :telemetry span and an Ash.Tracer span. Each request inside it names the span and its
  # number in the action.
  #
  # One test changes the app config, so the module is not async.
  use AshTigerBeetle.Test.DataCase, async: false

  alias Ash.Tracer.Simple.Span
  alias AshTigerBeetle.{Client, ID}
  alias AshTigerBeetle.Test.Ledger.{Group, Holder, Wallet}
  alias AshTigerBeetle.Test.TelemetryForward
  alias AshTigerBeetle.Type.ID, as: IDType

  @action [:ash_tigerbeetle, :action]
  @request [:ash_tigerbeetle, :client, :request]

  setup do
    before = Application.fetch_env(:ash_tigerbeetle, :request_events_max)

    on_exit(fn ->
      case before do
        {:ok, value} -> Application.put_env(:ash_tigerbeetle, :request_events_max, value)
        :error -> Application.delete_env(:ash_tigerbeetle, :request_events_max)
      end
    end)

    me = self()

    ref =
      TelemetryForward.attach(
        [@action ++ [:start], @action ++ [:stop], @request ++ [:start]],
        fn _metadata -> self() == me end
      )

    %{ref: ref}
  end

  # The action stops and the request starts that `fun` emits, in order.
  defp events(ref, fun) do
    collect(ref, [])
    result = fun.()
    {result, collect(ref, [])}
  end

  defp collect(ref, acc) do
    receive do
      {^ref, event, _measurements, metadata} -> collect(ref, [{event, metadata} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp stops(events), do: for({@action ++ [:stop], meta} <- events, do: meta)
  defp requests(events), do: for({@request ++ [:start], meta} <- events, do: meta)

  defp open!(ledger, from, opts \\ []) do
    Wallet
    |> Ash.Changeset.for_create(:open, %{ledger: ledger, deposit: 5, from_account_id: from}, opts)
    |> Ash.create!()
  end

  test "a row action: one span for each change, and its request names it", %{ref: ref} do
    ledger = fresh_ledger()
    from = account!(ledger)

    {_wallet, events} = events(ref, fn -> open!(ledger, from) end)

    # The Account change, then the Transfer change.
    assert [accounts, transfers] = stops(events)

    for stop <- [accounts, transfers] do
      assert %{resource: Wallet, action: :open, kind: :create, result: :ok, requests: 1} = stop
    end

    assert accounts.events == 1
    assert transfers.events == 1

    # The change key tells the two spans apart: the module and its position in the action.
    assert accounts.change == {AshTigerBeetle.Changes.CreateAccounts, 0}
    assert transfers.change == {AshTigerBeetle.Changes.CreateTransfers, 1}

    assert [account_request, transfer_request] = requests(events)
    assert account_request.operation == :create_accounts
    assert account_request.parent == accounts.telemetry_span_context
    assert account_request.request == 1
    assert transfer_request.parent == transfers.telemetry_span_context
    assert transfer_request.request == 1
  end

  test "a split generic create numbers its requests, the exists lookup with them",
       %{ref: ref} do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)

    transfer = fn flags ->
      %{
        id: ID.generate(),
        debit_account_id: a,
        credit_account_id: b,
        amount: 1,
        ledger: ledger,
        code: 1,
        flags: flags
      }
    end

    # A linked chain stored before: the retry answers exists for it, which a lookup settles.
    stored = [transfer.([:linked]), transfer.([])]

    run = fn list ->
      Wallet
      |> Ash.ActionInput.for_action(:create_transfers, %{transfers: list})
      |> Ash.run_action()
    end

    {:ok, _} = run.(stored)
    Application.put_env(:ash_tigerbeetle, :request_events_max, 2)

    {result, events} = events(ref, fn -> run.(stored ++ [transfer.([])]) end)

    assert {:ok, results} = result
    assert Enum.map(results, & &1.status) == [:exists, :exists, :created]

    assert [stop] = stops(events)
    assert %{resource: Wallet, action: :create_transfers, kind: :create, result: :ok} = stop
    assert stop.requests == 3
    # 2 + 1 create events, and 1 lookup id: the lookup reads the events after the cause.
    assert stop.events == 4

    assert [{:create_transfers, 1}, {:create_transfers, 2}, {:lookup_transfers, 3}] =
             for(request <- requests(events), do: {request.operation, request.request})

    assert Enum.all?(requests(events), &(&1.parent == stop.telemetry_span_context))
  end

  test "an update on the atomic path has a span", %{ref: ref} do
    ledger = fresh_ledger()
    from = account!(ledger)
    wallet = open!(ledger, from)
    collect(ref, [])

    {_wallet, events} =
      events(ref, fn ->
        wallet
        |> Ash.Changeset.for_update(:top_up, %{
          transfer_id: ID.generate(),
          from_account_id: from,
          amount: 2
        })
        |> Ash.update!()
      end)

    assert [%{action: :top_up, kind: :create, requests: 1, result: :ok}] = stops(events)
  end

  test "a read action and the Account calculation have a span", %{ref: ref} do
    ledger = fresh_ledger()
    from = account!(ledger)
    wallet = open!(ledger, from)
    collect(ref, [])

    {_, events} =
      events(ref, fn ->
        Wallet
        |> Ash.ActionInput.for_action(:lookup_accounts, %{ids: [from]})
        |> Ash.run_action!()
      end)

    assert [%{resource: Wallet, action: :lookup_accounts, kind: :read, requests: 1}] =
             stops(events)

    {_, events} = events(ref, fn -> Ash.load!(wallet, :account) end)

    assert [%{resource: Wallet, action: nil, kind: :calculation, requests: 1, result: :ok}] =
             stops(events)
  end

  test "an aggregate's lookup is a calculation span of the related resource", %{ref: ref} do
    ledger = fresh_ledger()
    from = account!(ledger)
    group = Ash.create!(Group, %{})
    holder = Ash.create!(Holder, %{name: "h", group_id: group.id})

    Wallet
    |> Ash.Changeset.for_create(:open, %{ledger: ledger, deposit: 5, from_account_id: from})
    |> Ash.Changeset.force_change_attribute(:holder_id, holder.id)
    |> Ash.create!()

    collect(ref, [])

    {loaded, events} = events(ref, fn -> Ash.load!(group, :tb_sum) end)

    assert loaded.tb_sum == 5
    assert [%{resource: Wallet, kind: :calculation, requests: 1}] = stops(events)
  end

  test "an entry point call that sends nothing emits the span with no request", %{ref: ref} do
    {[], events} =
      events(ref, fn ->
        Wallet
        |> Ash.ActionInput.for_action(:lookup_accounts, %{ids: []})
        |> Ash.run_action!()
      end)

    assert [%{requests: 0, events: 0, result: :ok}] = stops(events)
    assert requests(events) == []
  end

  test "a direct Client call has no parent and no number", %{ref: ref} do
    {_, events} = events(ref, fn -> Client.lookup_accounts([IDType.to_wire(ID.generate())]) end)

    assert [request] = requests(events)
    refute Map.has_key?(request, :parent)
    refute Map.has_key?(request, :request)
  end

  test "a span that raises restores the outer state", %{ref: ref} do
    assert_raise RuntimeError, fn ->
      AshTigerBeetle.Telemetry.action_span(
        %{resource: Wallet, action: :x, kind: :read},
        nil,
        fn -> raise "boom" end
      )
    end

    {_, events} = events(ref, fn -> Client.lookup_accounts([IDType.to_wire(ID.generate())]) end)
    assert [request] = requests(events)
    refute Map.has_key?(request, :parent)
  end

  test "a nested span owns its requests, and the outer count continues after it", %{ref: ref} do
    lookup = fn -> Client.lookup_accounts([IDType.to_wire(ID.generate())]) end

    span =
      &AshTigerBeetle.Telemetry.action_span(%{resource: Wallet, action: &1, kind: :read}, nil, &2)

    {_, events} =
      events(ref, fn ->
        span.(:outer, fn ->
          lookup.()
          span.(:inner, lookup)
          lookup.()
        end)
      end)

    assert [inner, outer] = stops(events)
    assert {inner.action, inner.requests} == {:inner, 1}
    assert {outer.action, outer.requests} == {:outer, 2}

    assert [{o, 1}, {i, 1}, {o, 2}] = for(r <- requests(events), do: {r.parent, r.request})
    assert o == outer.telemetry_span_context
    assert i == inner.telemetry_span_context
  end

  # The Ash.Tracer spans of type :custom that `fun` sends to this process.
  defp tracer_spans(fun) do
    messages()
    fun.()
    for {:span, %Span{type: :custom} = span} <- messages(), do: span
  end

  test "each entry point gets the tracer of its context" do
    ledger = fresh_ledger()
    from = account!(ledger)
    wallet = open!(ledger, from)
    tracer = [tracer: Ash.Tracer.Simple]
    wallet_name = inspect(Wallet)

    spans =
      tracer_spans(fn ->
        wallet
        |> Ash.Changeset.for_update(
          :top_up,
          %{transfer_id: ID.generate(), from_account_id: from, amount: 1},
          tracer
        )
        |> Ash.update!()
      end)

    assert [%Span{name: "tigerbeetle " <> _}] = spans
    assert hd(spans).name == "tigerbeetle #{wallet_name}.top_up"

    transfer = %{
      id: ID.generate(),
      debit_account_id: from,
      credit_account_id: wallet.account_id,
      amount: 1,
      ledger: ledger,
      code: 1
    }

    spans =
      tracer_spans(fn ->
        Wallet
        |> Ash.ActionInput.for_action(:create_transfers, %{transfers: [transfer]}, tracer)
        |> Ash.run_action!()
      end)

    assert [%Span{name: "tigerbeetle " <> _} = span] = spans
    assert span.name == "tigerbeetle #{wallet_name}.create_transfers"

    spans =
      tracer_spans(fn ->
        Wallet
        |> Ash.ActionInput.for_action(:lookup_accounts, %{ids: [from]}, tracer)
        |> Ash.run_action!()
      end)

    assert [%Span{} = span] = spans
    assert span.name == "tigerbeetle #{wallet_name}.lookup_accounts"

    spans = tracer_spans(fn -> Ash.load!(wallet, :account, tracer) end)
    assert [%Span{} = span] = spans
    assert span.name == "tigerbeetle #{wallet_name} calculation"
    assert %{kind: :calculation, requests: 1} = span.metadata
  end

  test "an aggregate's lookup gets the tracer of the load" do
    ledger = fresh_ledger()
    from = account!(ledger)
    group = Ash.create!(Group, %{})
    holder = Ash.create!(Holder, %{name: "h", group_id: group.id})

    Wallet
    |> Ash.Changeset.for_create(:open, %{ledger: ledger, deposit: 5, from_account_id: from})
    |> Ash.Changeset.force_change_attribute(:holder_id, holder.id)
    |> Ash.create!()

    spans = tracer_spans(fn -> Ash.load!(group, :tb_sum, tracer: Ash.Tracer.Simple) end)
    assert [%Span{} = span] = spans
    assert span.name == "tigerbeetle #{inspect(Wallet)} calculation"
  end

  test "the Ash.Tracer span: type :custom, named after the resource and action" do
    ledger = fresh_ledger()
    from = account!(ledger)

    open!(ledger, from, tracer: Ash.Tracer.Simple)

    spans = for {:span, %Span{type: :custom} = span} <- messages(), do: span
    name = "tigerbeetle #{inspect(Wallet)}.open"

    assert [%Span{name: ^name} = first, %Span{name: ^name}] = spans
    assert %{kind: :create, requests: 1, result: :ok} = first.metadata
  end

  defp messages(acc \\ []) do
    receive do
      message -> messages([message | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
