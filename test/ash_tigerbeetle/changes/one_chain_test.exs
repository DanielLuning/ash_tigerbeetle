defmodule AshTigerBeetle.Changes.OneChainTest.TemplateDomain do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshTigerBeetle.Changes.OneChainTest.TemplateWallet
  end
end

defmodule AshTigerBeetle.Changes.OneChainTest.TemplateWallet do
  @moduledoc false
  # Flags from an Ash template (context/1), which Ash fills before the change runs. Same
  # table as Wallet.
  use Ash.Resource,
    domain: AshTigerBeetle.Changes.OneChainTest.TemplateDomain,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "wallets"
    repo AshTigerBeetle.Test.Repo
    migrate? false
  end

  attributes do
    attribute :id, AshTigerBeetle.Type.ID,
      primary_key?: true,
      allow_nil?: false,
      default: &AshTigerBeetle.ID.generate/0,
      public?: true

    attribute :account_id, AshTigerBeetle.Type.ID,
      allow_nil?: false,
      default: &AshTigerBeetle.ID.generate/0,
      public?: true

    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  actions do
    defaults [:read]

    create :pair_with_flag_template do
      accept [:ledger, :deposit]
      argument :ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :to_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

      change {AshTigerBeetle.Changes.CreateTransfers,
              transfers: [
                [
                  id: &AshTigerBeetle.Test.Ledger.Wallet.first_id/2,
                  debit_account_id: {:argument, :from_account_id},
                  credit_account_id: {:argument, :to_account_id},
                  amount: 1,
                  ledger: {:attribute, :ledger},
                  code: 1,
                  flags: context(:first_flags)
                ],
                [
                  id: &AshTigerBeetle.Test.Ledger.Wallet.second_id/2,
                  debit_account_id: {:argument, :from_account_id},
                  credit_account_id: {:argument, :to_account_id},
                  amount: 1,
                  ledger: {:attribute, :ledger},
                  code: 1
                ]
              ]}
    end
  end
end

defmodule AshTigerBeetle.Changes.OneChainTest do
  # research-6je.43: no hidden partial state. A row action sends several Transfers only as
  # one linked chain (design.md section 4.1, item 4), so a failed row action leaves no
  # stored Transfer behind its rolled-back row. Each refusal comes before any request.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2, refute_transfer: 1]

  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.Wallet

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

  defp fund_many(ledger, transfers) do
    Wallet
    |> Ash.Changeset.for_create(:fund_many, %{ledger: ledger, deposit: 0, transfers: transfers})
    |> Ash.create()
  end

  setup do
    ledger = fresh_ledger()
    %{ledger: ledger, a: account!(ledger), b: account!(ledger)}
  end

  describe "a list argument on a create action" do
    test "an unlinked list is refused before any request, and nothing is stored", ctx do
      first = transfer(ctx.ledger, ctx.a, ctx.b)
      second = transfer(ctx.ledger, ctx.a, ctx.b)

      result = assert_tigerbeetle_calls([], fn -> fund_many(ctx.ledger, [first, second]) end)

      assert {:error,
              %Ash.Error.Invalid{errors: [%Ash.Error.Changes.InvalidArgument{field: :transfers}]}} =
               result

      assert Ash.read!(Wallet) == []
      refute_transfer(first.id)
      refute_transfer(second.id)
    end

    test "a chain whose last event is linked is refused (TigerBeetle would refuse it too)", ctx do
      open = [
        transfer(ctx.ledger, ctx.a, ctx.b, flags: [:linked]),
        transfer(ctx.ledger, ctx.a, ctx.b, flags: [:linked])
      ]

      assert {:error,
              %Ash.Error.Invalid{errors: [%Ash.Error.Changes.InvalidArgument{field: :transfers}]}} =
               assert_tigerbeetle_calls([], fn -> fund_many(ctx.ledger, open) end)
    end

    test "a one-event list with linked is refused", ctx do
      one = [transfer(ctx.ledger, ctx.a, ctx.b, flags: [:linked])]

      assert {:error,
              %Ash.Error.Invalid{errors: [%Ash.Error.Changes.InvalidArgument{field: :transfers}]}} =
               assert_tigerbeetle_calls([], fn -> fund_many(ctx.ledger, one) end)
    end

    test "one event, and one linked chain, are sent", ctx do
      assert {:ok, _} = fund_many(ctx.ledger, [transfer(ctx.ledger, ctx.a, ctx.b)])

      chain = [
        transfer(ctx.ledger, ctx.a, ctx.b, flags: [:linked]),
        transfer(ctx.ledger, ctx.a, ctx.b)
      ]

      assert {:ok, wallet} =
               assert_tigerbeetle_calls([create_transfers: 1], fn ->
                 fund_many(ctx.ledger, chain)
               end)

      assert length(wallet.__metadata__.tigerbeetle_transfers) == 2
    end

    test "a refused event in the chain fails the whole chain: nothing stored, the row rolls back",
         ctx do
      good = transfer(ctx.ledger, ctx.a, ctx.b, flags: [:linked])
      bad = transfer(ctx.ledger, ID.generate(), ctx.b)

      assert {:error, %Ash.Error.Invalid{errors: [error]}} = fund_many(ctx.ledger, [good, bad])

      assert %AshTigerBeetle.Error.CreateTransfer{
               status: :debit_account_not_found,
               index: 1,
               chain: 0..1,
               path: [:transfers, 1]
             } = error

      assert Ash.read!(Wallet) == []
      refute_transfer(good.id)
    end
  end

  describe "a list argument on an update action (atomic)" do
    setup ctx do
      wallet =
        Wallet
        |> Ash.Changeset.for_create(:fund_many, %{ledger: ctx.ledger, deposit: 0, transfers: []})
        |> Ash.create!()

      %{wallet: wallet}
    end

    defp fund_more(wallet, transfers),
      do: wallet |> Ash.Changeset.for_update(:fund_more, %{transfers: transfers}) |> Ash.update()

    test "an unlinked list is refused before any request", ctx do
      list = [transfer(ctx.ledger, ctx.a, ctx.b), transfer(ctx.ledger, ctx.a, ctx.b)]

      assert {:error, %Ash.Error.Invalid{} = error} =
               assert_tigerbeetle_calls([], fn -> fund_more(ctx.wallet, list) end)

      assert Enum.any?(
               error.errors,
               &match?(%Ash.Error.Changes.InvalidArgument{field: :transfers}, &1)
             )

      Enum.each(list, &refute_transfer(&1.id))
    end

    test "a linked chain is sent", ctx do
      chain = [
        transfer(ctx.ledger, ctx.a, ctx.b, flags: [:linked]),
        transfer(ctx.ledger, ctx.a, ctx.b)
      ]

      assert {:ok, _} =
               assert_tigerbeetle_calls([create_transfers: 1], fn ->
                 fund_more(ctx.wallet, chain)
               end)
    end
  end

  describe "static specs whose flags come from a source" do
    defp pair(action, ctx, first_flags) do
      ids = [ID.generate(), ID.generate()]

      params = %{
        ledger: ctx.ledger,
        deposit: 0,
        ids: ids,
        from_account_id: ctx.a,
        to_account_id: ctx.b
      }

      # The template action reads the flags from the context; the others from an argument.
      changeset =
        if action == :pair_with_flag_template do
          Ash.Changeset.for_create(
            AshTigerBeetle.Changes.OneChainTest.TemplateWallet,
            action,
            params,
            context: %{first_flags: first_flags}
          )
        else
          Ash.Changeset.for_create(Wallet, action, Map.put(params, :first_flags, first_flags))
        end

      result = Ash.create(changeset)

      {result, ids}
    end

    test "flags from an argument: refused before the row is written", ctx do
      {result, ids} =
        assert_tigerbeetle_calls([], fn -> pair(:pair_with_flag_argument, ctx, []) end)

      assert {:error,
              %Ash.Error.Invalid{errors: [%Ash.Error.Changes.InvalidChanges{fields: [:flags]}]}} =
               result

      assert Ash.read!(Wallet) == []
      Enum.each(ids, &refute_transfer/1)
    end

    test "flags from an argument that make one chain: sent", ctx do
      assert {{:ok, _}, _ids} = pair(:pair_with_flag_argument, ctx, [:linked])
    end

    test "flags from a template: refused before the row is written", ctx do
      {result, ids} =
        assert_tigerbeetle_calls([], fn -> pair(:pair_with_flag_template, ctx, []) end)

      assert {:error,
              %Ash.Error.Invalid{errors: [%Ash.Error.Changes.InvalidChanges{fields: [:flags]}]}} =
               result

      assert Ash.read!(Wallet) == []
      Enum.each(ids, &refute_transfer/1)
    end

    test "flags from a template that make one chain: sent", ctx do
      assert {{:ok, _}, _ids} = pair(:pair_with_flag_template, ctx, [:linked])
    end

    test "flags from a function: refused in the after_action hook, before the request", ctx do
      {result, ids} =
        assert_tigerbeetle_calls([], fn -> pair(:pair_with_flag_function, ctx, []) end)

      assert {:error,
              %Ash.Error.Invalid{errors: [%Ash.Error.Changes.InvalidChanges{fields: [:flags]}]}} =
               result

      assert Ash.read!(Wallet) == []
      Enum.each(ids, &refute_transfer/1)
    end

    test "flags from a function that make one chain: sent", ctx do
      assert {{:ok, _}, _ids} = pair(:pair_with_flag_function, ctx, [:linked])
    end
  end

  test "the generic action keeps accepting an unlinked list (no row)", ctx do
    list = [transfer(ctx.ledger, ctx.a, ctx.b), transfer(ctx.ledger, ctx.a, ctx.b)]

    assert {:ok, [%{status: :created}, %{status: :created}]} =
             Wallet
             |> Ash.ActionInput.for_action(:create_transfers, %{transfers: list})
             |> Ash.run_action()
  end
end
