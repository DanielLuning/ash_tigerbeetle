defmodule AshTigerBeetle.TenantCheckTest do
  # The tenant check of a resource (AshTigerBeetle.TenantCheck) on the write paths: a row
  # action (create and update), and the generic actions. The check runs after the events are
  # built and before the first request, so a refusal leaves no request, no row and no event.
  # The fixture function (TenantLedgers) reads the ledgers of a tenant from the process
  # dictionary and sends each call to the test process.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2]

  alias AshTigerBeetle.Error.TenantCheck
  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.{TenantLedgers, TenantWallet}

  setup do
    ledger = fresh_ledger()
    other = fresh_ledger()
    TenantLedgers.allow("acme", [ledger])
    %{ledger: ledger, other: other, from: account!(ledger), other_from: account!(other)}
  end

  defp create(action, params, tenant) do
    TenantWallet
    |> Ash.Changeset.for_create(action, params, tenant: tenant)
    |> Ash.create()
  end

  defp open(tenant, ledger, from),
    do: create(:open, %{ledger: ledger, deposit: 5, from_account_id: from}, tenant)

  defp run(action, args, tenant) do
    TenantWallet
    |> Ash.ActionInput.for_action(action, args, tenant: tenant)
    |> Ash.run_action()
  end

  defp transfer(ledger, from, to, extra \\ []) do
    Map.merge(
      %{
        id: ID.generate(),
        debit_account_id: from,
        credit_account_id: to,
        amount: 1,
        ledger: ledger,
        code: 1
      },
      Map.new(extra)
    )
  end

  defp flush_checks do
    receive do
      {:tenant_check, _tenant, _pairs} -> flush_checks()
    after
      0 -> :ok
    end
  end

  describe "a row action" do
    test "sends its events when every ledger belongs to the tenant", ctx do
      assert {:ok, wallet} = open("acme", ctx.ledger, ctx.from)

      # One call for each change: the Account change, then the Transfer change.
      ledger = ctx.ledger
      assert_received {:tenant_check, "acme", [{:account, ^ledger, 10}]}
      assert_received {:tenant_check, "acme", [{:transfer, ^ledger, 1}]}

      assert lookup(:account, wallet.account_id).credits_posted == 5
    end

    test "refuses a ledger outside the tenant, before any request, and keeps no row", ctx do
      result =
        assert_tigerbeetle_calls([create_accounts: 0, create_transfers: 0], fn ->
          open("acme", ctx.other, ctx.other_from)
        end)

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{} = error]}} = result
      assert error.resource == TenantWallet
      assert error.reason =~ "not a ledger of the tenant"
      assert Exception.message(error) =~ "refused the call"
      assert Ash.read!(TenantWallet, tenant: "acme") == []
    end

    test "refuses a tenant that has no ledgers", ctx do
      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{reason: reason}]}} =
               open("globex", ctx.ledger, ctx.from)

      assert reason =~ "has no ledgers"
    end

    test "an Account change alone calls the function once, with the kind account", ctx do
      assert {:ok, wallet} = create(:open_account, %{ledger: ctx.ledger, deposit: 0}, "acme")

      ledger = ctx.ledger
      assert_received {:tenant_check, "acme", [{:account, ^ledger, 10}]}
      refute_received {:tenant_check, _tenant, _pairs}
      assert lookup(:account, wallet.account_id).ledger == ledger
    end

    test "a list argument of a row action gives the distinct pairs", ctx do
      to = account!(ctx.ledger)

      # A row action sends one linked chain.
      list = [
        transfer(ctx.ledger, ctx.from, to, flags: [:linked]),
        transfer(ctx.ledger, ctx.from, to, code: 2, flags: [:linked]),
        transfer(ctx.ledger, ctx.from, to)
      ]

      assert {:ok, wallet} =
               create(:fund_many, %{ledger: ctx.ledger, deposit: 0, transfers: list}, "acme")

      assert length(wallet.__metadata__.tigerbeetle_transfers) == 3

      ledger = ctx.ledger
      assert_received {:tenant_check, "acme", [{:transfer, ^ledger, 1}, {:transfer, ^ledger, 2}]}
    end

    test "a list argument of a row action is refused for a ledger outside the tenant", ctx do
      list = [
        transfer(ctx.ledger, ctx.from, account!(ctx.ledger), flags: [:linked]),
        transfer(ctx.other, ctx.other_from, account!(ctx.other))
      ]

      result =
        assert_tigerbeetle_calls([create_transfers: 0], fn ->
          create(:fund_many, %{ledger: ctx.ledger, deposit: 0, transfers: list}, "acme")
        end)

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{}]}} = result
      assert Ash.read!(TenantWallet, tenant: "acme") == []
    end

    test "a post with ledger 0 in a list argument of a row action is refused", ctx do
      post = %{
        id: ID.generate(),
        pending_id: ID.generate(),
        amount: 0,
        ledger: 0,
        code: 0,
        flags: [:post_pending_transfer]
      }

      result =
        assert_tigerbeetle_calls([create_transfers: 0], fn ->
          create(:fund_many, %{ledger: ctx.ledger, deposit: 0, transfers: [post]}, "acme")
        end)

      assert {:error, %Ash.Error.Invalid{errors: [error]}} = result
      assert %Ash.Error.Changes.InvalidArgument{field: :transfers, path: [:transfers, 0]} = error
      refute_received {:tenant_check, _tenant, _pairs}
      assert Ash.read!(TenantWallet, tenant: "acme") == []
    end

    test "calls the function once for each change, so the Accounts stay when the Transfer is refused",
         ctx do
      account_id = ID.generate()

      result =
        create(
          :open_on_two_ledgers,
          %{
            id: ID.generate(),
            account_id: account_id,
            ledger: ctx.ledger,
            deposit: 5,
            transfer_ledger: ctx.other,
            from_account_id: ctx.from
          },
          "acme"
        )

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{}]}} = result

      ledger = ctx.ledger
      other = ctx.other
      assert_received {:tenant_check, "acme", [{:account, ^ledger, 10}]}
      assert_received {:tenant_check, "acme", [{:transfer, ^other, 1}]}

      # The first change sent its Account before the second change built its Transfer. The
      # row rolled back; TigerBeetle does not.
      assert lookup(:account, account_id).ledger == ledger
      assert Ash.read!(TenantWallet, tenant: "acme") == []
    end

    test "gets nil when Ash allows a call with no tenant, and the function decides", ctx do
      params = %{ledger: ctx.ledger, deposit: 5}

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{reason: reason}]}} =
               create(:open_global, params, nil)

      assert reason == ~s(the tenant nil has no ledgers)
      assert_received {:tenant_check, nil, [{:account, _ledger, 10}]}

      # A function that allows nil lets the call through.
      TenantLedgers.allow(nil, [ctx.ledger])
      assert {:ok, wallet} = create(:open_global, params, nil)
      assert wallet.org_id == nil
      assert lookup(:account, wallet.account_id).ledger == ctx.ledger
    end

    test "an update on the atomic path calls the function, and a refusal keeps the row", ctx do
      assert {:ok, wallet} = open("acme", ctx.ledger, ctx.from)
      flush_checks()

      top_up = fn ->
        wallet
        |> Ash.Changeset.for_update(
          :top_up,
          %{transfer_id: ID.generate(), from_account_id: ctx.from, amount: 3},
          tenant: "acme"
        )
        |> Ash.update()
      end

      assert {:ok, updated} = top_up.()
      assert updated.deposit == 8
      ledger = ctx.ledger
      assert_received {:tenant_check, "acme", [{:transfer, ^ledger, 3}]}

      TenantLedgers.allow("acme", [])

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{}]}} =
               assert_tigerbeetle_calls([create_transfers: 0], top_up)

      assert Ash.get!(TenantWallet, wallet.id, tenant: "acme").deposit == 8
    end
  end

  describe "a function that fails" do
    test "fails a row action before any request and keeps no row", ctx do
      result =
        assert_tigerbeetle_calls([create_accounts: 0, create_transfers: 0], fn ->
          try do
            open("raises", ctx.ledger, ctx.from)
          rescue
            error -> {:raised, error}
          end
        end)

      assert {:raised, %Ash.Error.Unknown{}} = result

      assert Ash.read!(TenantWallet, tenant: "raises") == []
    end
  end

  describe "a post or a void" do
    setup ctx do
      params = %{
        account_id: account!(ctx.ledger),
        ledger: ctx.ledger,
        deposit: 5,
        from_account_id: ctx.from
      }

      {:ok, wallet} = create(:hold, params, "acme")
      flush_checks()
      %{wallet: wallet}
    end

    defp post(action, wallet, tenant) do
      wallet
      |> Ash.Changeset.for_update(action, %{post_id: ID.generate(), amount: 5}, tenant: tenant)
      |> Ash.update()
    end

    test "with ledger 0 and code 0 is refused before the function and before any request",
         ctx do
      result =
        assert_tigerbeetle_calls([create_transfers: 0], fn ->
          post(:post_hold, ctx.wallet, "acme")
        end)

      assert {:error, %Ash.Error.Invalid{errors: [error]}} = result
      assert %Ash.Error.Changes.InvalidChanges{} = error
      assert Exception.message(error) =~ "tenant check"
      assert Exception.message(error) =~ "the ledger and the code of the pending Transfer"

      # The function never saw the event.
      refute_received {:tenant_check, _tenant, _pairs}
    end

    test "with the ledger and the code of the pending Transfer reaches the function", ctx do
      assert {:ok, posted} = post(:post_hold_explicit, ctx.wallet, "acme")
      assert [%{status: :created}] = posted.__metadata__.tigerbeetle_transfers

      ledger = ctx.ledger
      assert_received {:tenant_check, "acme", [{:transfer, ^ledger, 2}]}
    end

    test "inside a list argument is refused with the position of the element", ctx do
      list = [
        transfer(ctx.ledger, ctx.from, ctx.from, id: ID.generate()),
        %{
          id: ID.generate(),
          pending_id: ID.generate(),
          amount: 0,
          ledger: 0,
          code: 0,
          flags: [:void_pending_transfer]
        },
        %{
          id: ID.generate(),
          pending_id: ID.generate(),
          amount: 0,
          ledger: ctx.ledger,
          code: 0,
          flags: [:post_pending_transfer]
        }
      ]

      result =
        assert_tigerbeetle_calls([create_transfers: 0], fn ->
          run(:create_transfers, %{transfers: list}, "acme")
        end)

      assert {:error, %Ash.Error.Invalid{errors: errors}} = result

      assert [[:transfers, 1], [:transfers, 2]] ==
               errors |> Enum.map(& &1.path) |> Enum.sort()

      assert Enum.all?(errors, &match?(%Ash.Error.Changes.InvalidArgument{field: :transfers}, &1))
      refute_received {:tenant_check, _tenant, _pairs}
    end
  end

  describe "the generic actions" do
    test "send their events when every ledger belongs to the tenant", ctx do
      to = account!(ctx.ledger)
      t = transfer(ctx.ledger, ctx.from, to)

      assert {:ok, [%{status: :created}]} = run(:create_transfers, %{transfers: [t]}, "acme")

      ledger = ctx.ledger
      assert_received {:tenant_check, "acme", [{:transfer, ^ledger, 1}]}
    end

    test "refuse a ledger outside the tenant, before any request", ctx do
      t = transfer(ctx.other, ctx.other_from, account!(ctx.other))

      result =
        assert_tigerbeetle_calls([create_transfers: 0], fn ->
          run(:create_transfers, %{transfers: [t]}, "acme")
        end)

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{reason: reason}]}} = result
      assert reason =~ "not a ledger of the tenant"
    end

    test "give the function the distinct pairs, with the kind, in the order of the first event",
         ctx do
      ledger = ctx.ledger

      accounts =
        for code <- [10, 11, 10] do
          %{id: ID.generate(), ledger: ledger, code: code}
        end

      assert {:ok, [_, _, _]} = run(:create_accounts, %{accounts: accounts}, "acme")
      assert_received {:tenant_check, "acme", [{:account, ^ledger, 10}, {:account, ^ledger, 11}]}
    end

    test "do not call the function for an empty list", _ctx do
      assert {:ok, []} = run(:create_transfers, %{transfers: []}, "acme")
      refute_received {:tenant_check, _tenant, _pairs}
    end

    test "give the function nil when the caller gives no tenant: Ash does not refuse it",
         ctx do
      t = transfer(ctx.ledger, ctx.from, account!(ctx.ledger))

      result =
        assert_tigerbeetle_calls([create_transfers: 0], fn ->
          run(:create_transfers, %{transfers: [t]}, nil)
        end)

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{reason: reason}]}} = result
      assert reason == "the tenant nil has no ledgers"
      assert_received {:tenant_check, nil, [{:transfer, _ledger, 1}]}

      TenantLedgers.allow(nil, [ctx.ledger])
      assert {:ok, [%{status: :created}]} = run(:create_transfers, %{transfers: [t]}, nil)
    end

    test "fail the call when the function raises, before any request", ctx do
      t = transfer(ctx.ledger, ctx.from, account!(ctx.ledger))

      # Ash raises an exception from a generic action as Ash.Error.Unknown.
      result =
        assert_tigerbeetle_calls([create_transfers: 0], fn ->
          try do
            run(:create_transfers, %{transfers: [t]}, "raises")
          rescue
            error -> {:raised, error}
          end
        end)

      assert {:raised, %Ash.Error.Unknown{} = error} = result
      assert Exception.message(error) =~ "the body of the check raised"
    end

    test "fail the call when the function returns another value, before any request", ctx do
      t = transfer(ctx.ledger, ctx.from, account!(ctx.ledger))

      result =
        assert_tigerbeetle_calls([create_transfers: 0], fn ->
          try do
            run(:create_transfers, %{transfers: [t]}, "wrong")
          rescue
            error -> {:raised, error}
          end
        end)

      assert {:raised, %Ash.Error.Unknown{} = error} = result
      assert Exception.message(error) =~ "must return :ok or {:error, reason}"
    end
  end
end
