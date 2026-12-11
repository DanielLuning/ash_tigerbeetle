defmodule AshTigerBeetle.TenantCheckReadsTest do
  # The tenant check of a resource (AshTigerBeetle.TenantCheck) on the read paths: the six
  # read actions and the Account calculation (with the formulas over it). Each read checks
  # what it got from TigerBeetle, before it converts and returns it, so a record outside the
  # tenant fails the whole call. The exception is get_account_balances: its result has no
  # ledger, so with a check it looks the Account up first, checks it, and reads only if the
  # check allows.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2]

  alias AshTigerBeetle.Error.{AccountNotFound, TenantCheck}
  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.{Generated, TenantLedgers, TenantWallet}
  alias TigerBeetlex.AccountFlags

  setup do
    ledger = fresh_ledger()
    other = fresh_ledger()
    TenantLedgers.allow("acme", [ledger])

    %{
      ledger: ledger,
      other: other,
      mine: account!(ledger),
      mine_too: account!(ledger),
      foreign: account!(other),
      foreign_too: account!(other)
    }
  end

  defp run(action, args, tenant, resource \\ TenantWallet) do
    resource
    |> Ash.ActionInput.for_action(action, args, tenant: tenant)
    |> Ash.run_action()
  end

  defp flush_checks do
    receive do
      {:tenant_check, _tenant, _pairs} -> flush_checks()
    after
      0 -> :ok
    end
  end

  # Stores a Transfer through the generic action, with a tenant that owns the ledger, and
  # clears the messages of the check.
  defp seed!(ledger, from, to, extra \\ []) do
    TenantLedgers.allow("seeder", [ledger])

    transfer =
      Map.merge(
        %{
          id: ID.generate(),
          debit_account_id: from,
          credit_account_id: to,
          amount: 3,
          ledger: ledger,
          code: 1
        },
        Map.new(extra)
      )

    assert {:ok, [%{status: :created}]} =
             run(:create_transfers, %{transfers: [transfer]}, "seeder")

    flush_checks()
    transfer.id
  end

  defp history_account!(ledger), do: account!(ledger, %AccountFlags{history: true})

  # A row of the tenant "acme" whose Account is on `ledger`: the tenant owns the ledger while
  # the row is written, and loses it afterwards.
  defp wallet_on!(ledger, from) do
    TenantLedgers.allow("acme", [ledger | Process.get({TenantLedgers, "acme"}, [])])

    {:ok, wallet} =
      TenantWallet
      |> Ash.Changeset.for_create(
        :open,
        %{ledger: ledger, deposit: 5, from_account_id: from},
        tenant: "acme"
      )
      |> Ash.create()

    flush_checks()
    wallet
  end

  describe "lookup_accounts" do
    test "gives the Accounts, the nil of a missing id, and calls the function once", ctx do
      unknown = ID.generate()

      assert {:ok, [account, nil]} =
               assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
                 run(:lookup_accounts, %{ids: [ctx.mine, unknown]}, "acme")
               end)

      assert account.ledger == ctx.ledger

      ledger = ctx.ledger
      assert_received {:tenant_check, "acme", [{:account, ^ledger, _code}]}
      refute_received {:tenant_check, _tenant, _pairs}
    end

    test "fails the whole call when one Account is outside the tenant", ctx do
      result =
        assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
          run(:lookup_accounts, %{ids: [ctx.mine, ctx.foreign]}, "acme")
        end)

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{reason: reason}]}} = result
      assert reason =~ "not a ledger of the tenant"
    end

    test "makes no call for an empty list or for ids that are all missing", _ctx do
      assert {:ok, []} = run(:lookup_accounts, %{ids: []}, "acme")
      assert {:ok, [nil]} = run(:lookup_accounts, %{ids: [ID.generate()]}, "acme")
      refute_received {:tenant_check, _tenant, _pairs}
    end

    test "gives the function nil when the caller gives no tenant", ctx do
      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{reason: reason}]}} =
               run(:lookup_accounts, %{ids: [ctx.mine]}, nil)

      assert reason == "the tenant nil has no ledgers"
      assert_received {:tenant_check, nil, [{:account, _ledger, _code}]}
    end
  end

  describe "lookup_transfers, account_transfers and query_transfers" do
    test "give the Transfers of the tenant, with the kind transfer", ctx do
      id = seed!(ctx.ledger, ctx.mine, ctx.mine_too)
      ledger = ctx.ledger

      assert {:ok, [%{id: ^id}]} = run(:lookup_transfers, %{ids: [id]}, "acme")
      assert_received {:tenant_check, "acme", [{:transfer, ^ledger, 1}]}

      assert {:ok, [%{id: ^id}]} =
               run(
                 :account_transfers,
                 %{account_id: ctx.mine, limit: 10, flags: [:debits, :credits]},
                 "acme"
               )

      assert_received {:tenant_check, "acme", [{:transfer, ^ledger, 1}]}

      assert {:ok, [%{id: ^id}]} =
               run(:query_transfers, %{ledger: ctx.ledger, limit: 10}, "acme")

      assert_received {:tenant_check, "acme", [{:transfer, ^ledger, 1}]}
    end

    test "fail the whole call for a Transfer outside the tenant", ctx do
      id = seed!(ctx.other, ctx.foreign, ctx.foreign_too)

      for {action, args} <- [
            {:lookup_transfers, %{ids: [id]}},
            {:account_transfers,
             %{account_id: ctx.foreign, limit: 10, flags: [:debits, :credits]}},
            {:query_transfers, %{ledger: ctx.other, limit: 10}}
          ] do
        assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{}]}} =
                 run(action, args, "acme")
      end
    end

    test "make no call when a filter read finds nothing", ctx do
      assert {:ok, []} = run(:query_transfers, %{ledger: ctx.ledger, limit: 10}, "acme")

      assert {:ok, []} =
               run(
                 :account_transfers,
                 %{account_id: ctx.foreign, limit: 10, flags: [:debits, :credits]},
                 "acme"
               )

      refute_received {:tenant_check, _tenant, _pairs}
    end
  end

  describe "query_accounts" do
    test "gives the Accounts of the tenant and refuses a ledger outside it", ctx do
      assert {:ok, accounts} = run(:query_accounts, %{ledger: ctx.ledger, limit: 10}, "acme")
      assert length(accounts) == 2

      ledger = ctx.ledger
      assert_received {:tenant_check, "acme", [{:account, ^ledger, _code}]}

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{}]}} =
               run(:query_accounts, %{ledger: ctx.other, limit: 10}, "acme")
    end
  end

  describe "account_balances, with a tenant check" do
    test "looks the Account up first, then reads, when the Account is in the tenant", ctx do
      account = history_account!(ctx.ledger)
      seed!(ctx.ledger, ctx.mine, account)
      ledger = ctx.ledger

      result =
        assert_tigerbeetle_calls([lookup_accounts: 1, get_account_balances: 1], fn ->
          run(
            :account_balances,
            %{account_id: account, limit: 10, flags: [:debits, :credits]},
            "acme"
          )
        end)

      assert {:ok, [%{credits_posted: 3}]} = result
      assert_received {:tenant_check, "acme", [{:account, ^ledger, _code}]}
    end

    test "refuses an Account outside the tenant before it reads the balances", ctx do
      account = history_account!(ctx.other)
      seed!(ctx.other, ctx.foreign, account)

      result =
        assert_tigerbeetle_calls([lookup_accounts: 1, get_account_balances: 0], fn ->
          run(
            :account_balances,
            %{account_id: account, limit: 10, flags: [:debits, :credits]},
            "acme"
          )
        end)

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{}]}} = result
    end

    test "a missing Account is not found with no read, and the function is not called", ctx do
      args = %{account_id: ID.generate(), limit: 10, flags: [:debits, :credits]}

      assert {:error, %Ash.Error.Invalid{errors: [%AccountNotFound{}]}} =
               assert_tigerbeetle_calls([lookup_accounts: 1, get_account_balances: 0], fn ->
                 run(:account_balances, args, "acme")
               end)

      # check_empty: false gives [] for an Account that does not exist, as it does without a check.
      assert {:ok, []} =
               assert_tigerbeetle_calls([lookup_accounts: 1, get_account_balances: 0], fn ->
                 run(:balance_poll, args, "acme")
               end)

      refute_received {:tenant_check, _tenant, _pairs}
    end

    test "an Account with a history and no balances is an empty list; with no history, an error",
         ctx do
      with_history = history_account!(ctx.ledger)
      args = %{limit: 10, flags: [:debits, :credits]}

      assert {:ok, []} =
               assert_tigerbeetle_calls([lookup_accounts: 1, get_account_balances: 1], fn ->
                 run(:account_balances, Map.put(args, :account_id, with_history), "acme")
               end)

      assert {:error, %Ash.Error.Invalid{errors: [%{field: :account_id} = error]}} =
               assert_tigerbeetle_calls([lookup_accounts: 1, get_account_balances: 1], fn ->
                 run(:account_balances, Map.put(args, :account_id, ctx.mine), "acme")
               end)

      assert Exception.message(error) =~ "no history flag"

      # check_empty: false gives [] for the Account with no history, as it does without a check.
      assert {:ok, []} = run(:balance_poll, Map.put(args, :account_id, ctx.mine), "acme")
    end

    test "an invalid argument makes no request and does not call the function", ctx do
      assert {:error, %Ash.Error.Invalid{}} =
               assert_tigerbeetle_calls([lookup_accounts: 0, get_account_balances: 0], fn ->
                 run(
                   :account_balances,
                   %{account_id: ctx.mine, limit: 0, flags: [:debits, :credits]},
                   "acme"
                 )
               end)

      refute_received {:tenant_check, _tenant, _pairs}
    end

    test "gives the function nil when the caller gives no tenant", ctx do
      args = %{account_id: ctx.mine, limit: 10, flags: [:debits, :credits]}

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{reason: reason}]}} =
               assert_tigerbeetle_calls([lookup_accounts: 1, get_account_balances: 0], fn ->
                 run(:account_balances, args, nil)
               end)

      assert reason == "the tenant nil has no ledgers"
    end

    test "a resource with no tenant check sends the requests of before", ctx do
      account = history_account!(ctx.ledger)
      seed!(ctx.ledger, ctx.mine, account)
      args = %{account_id: account, limit: 10, flags: [:debits, :credits]}

      assert {:ok, [_balance]} =
               assert_tigerbeetle_calls([get_account_balances: 1, lookup_accounts: 0], fn ->
                 run(:account_balances, args, nil, Generated)
               end)

      # An empty reply still makes the one lookup that tells the cases apart.
      empty_args = %{args | account_id: history_account!(ctx.ledger)}

      assert {:ok, []} =
               assert_tigerbeetle_calls([get_account_balances: 1, lookup_accounts: 1], fn ->
                 run(:account_balances, empty_args, nil, Generated)
               end)
    end
  end

  describe "the Account calculation and the formulas over it" do
    test "give the Accounts of the tenant, with one call for every record of the read", ctx do
      w1 = wallet_on!(ctx.ledger, ctx.mine)
      _w2 = wallet_on!(ctx.ledger, ctx.mine)

      result =
        assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
          Ash.read(TenantWallet, tenant: "acme", load: [:account, :credits_posted])
        end)

      assert {:ok, rows} = result
      assert length(rows) == 2
      assert Enum.all?(rows, &(&1.credits_posted == 5 and &1.account.ledger == ctx.ledger))

      # Two rows on one ledger: one call, one pair.
      ledger = ctx.ledger
      assert_received {:tenant_check, "acme", [{:account, ^ledger, 10}]}
      refute_received {:tenant_check, _tenant, _pairs}
      assert w1.account_id
    end

    test "fail the whole read when one row points to an Account outside the tenant", ctx do
      _mine = wallet_on!(ctx.ledger, ctx.mine)
      _foreign = wallet_on!(ctx.other, ctx.foreign)
      TenantLedgers.allow("acme", [ctx.ledger])

      for load <- [[:account], [:credits_posted]] do
        assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{} | _]}} =
                 Ash.read(TenantWallet, tenant: "acme", load: load)
      end

      # Ash.load on records that were read with no load.
      {:ok, rows} = Ash.read(TenantWallet, tenant: "acme")

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{} | _]}} =
               Ash.load(rows, [:account], tenant: "acme")
    end

    test "make no call when no row has an Account", _ctx do
      assert {:ok, []} = Ash.read(TenantWallet, tenant: "acme", load: [:account])
      refute_received {:tenant_check, _tenant, _pairs}
    end
  end

  describe "a function that fails" do
    # A row of the tenant "raises" or "wrong", seeded: the actions would fail on the write.
    defp seed_wallet!(ledger, tenant) do
      Ash.Seed.seed!(TenantWallet, %{
        id: ID.generate(),
        account_id: account!(ledger),
        ledger: ledger,
        deposit: 1,
        org_id: tenant
      })
    end

    # A read fetched its records before the check, so a failure comes after the request.
    # Ash raises an exception from a generic action and a calculation again.
    defp outcome(fun) do
      fun.()
    rescue
      error -> {:raised, error}
    end

    test "a raise in a read action leaves the call as a raised Ash.Error.Unknown", ctx do
      result =
        assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
          outcome(fn -> run(:lookup_accounts, %{ids: [ctx.mine]}, "raises") end)
        end)

      assert {:raised, %Ash.Error.Unknown{} = error} = result
      assert Exception.message(error) =~ "the body of the check raised"
    end

    test "a wrong return value in a read action is the same", ctx do
      assert {:raised, %Ash.Error.Unknown{} = error} =
               outcome(fn -> run(:lookup_accounts, %{ids: [ctx.mine]}, "wrong") end)

      assert Exception.message(error) =~ "must return :ok or {:error, reason}"
    end

    test "a raise and a wrong return value in the Account calculation", ctx do
      for tenant <- ["raises", "wrong"] do
        seed_wallet!(ctx.ledger, tenant)

        assert {:raised, %Ash.Error.Unknown{}} =
                 outcome(fn -> Ash.read(TenantWallet, tenant: tenant, load: [:account]) end)
      end
    end
  end
end
