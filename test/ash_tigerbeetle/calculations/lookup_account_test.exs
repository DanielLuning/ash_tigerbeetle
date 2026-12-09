defmodule AshTigerBeetle.Calculations.LookupAccountTest do
  # The Account calculation: one lookup for all records of a read, AccountNotFound for the
  # whole read when an Account is missing, nil for a nil id, and formulas over it that share
  # the lookup. At compile time: the checks of the account_id option, the calculation made not
  # filterable and not sortable, and a warning for a formula over it that still is.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2]

  require Ash.Query

  alias AshTigerBeetle.{Account, ID}
  alias AshTigerBeetle.Calculations.LookupAccount
  alias AshTigerBeetle.Error.AccountNotFound
  alias AshTigerBeetle.Test.Ledger.{Holder, Wallet}

  defp open!(ledger, from, deposit) do
    Wallet
    |> Ash.Changeset.for_create(:open, %{ledger: ledger, deposit: deposit, from_account_id: from})
    |> Ash.create!()
  end

  describe "a read" do
    test "loads the Account of every record with one lookup" do
      ledger = fresh_ledger()
      from = account!(ledger)
      wallets = for deposit <- [3, 5, 7], do: open!(ledger, from, deposit)

      loaded =
        assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
          Wallet
          |> Ash.Query.filter(id in ^Enum.map(wallets, & &1.id))
          |> Ash.Query.sort(:deposit)
          |> Ash.Query.load(:account)
          |> Ash.read!()
        end)

      for {wallet, %Wallet{account: account}} <- Enum.zip(wallets, loaded) do
        assert %Account{
                 id: id,
                 ledger: ^ledger,
                 code: 10,
                 credits_posted: credits,
                 debits_posted: 0,
                 flags: []
               } = account

        assert id == wallet.account_id
        assert credits == wallet.deposit
        assert account.timestamp > 0
      end
    end

    test "formulas over the calculation share its one lookup" do
      ledger = fresh_ledger()
      from = account!(ledger)
      wallet = open!(ledger, from, 9)

      assert %Wallet{credits_posted: 9, spendable: 9, account: %Account{}} =
               assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
                 Ash.load!(wallet, [:credits_posted, :spendable, :account])
               end)
    end

    test "records with the same Account send its id once" do
      ledger = fresh_ledger()
      from = account!(ledger)
      wallet = open!(ledger, from, 4)
      twin = %{wallet | id: ID.generate()}

      telemetry = self()
      ref = make_ref()

      :telemetry.attach(
        ref,
        [:ash_tigerbeetle, :client, :request, :start],
        fn _event, _measurements, meta, _ ->
          if meta.caller == telemetry, do: send(telemetry, {ref, meta.operation, meta.events})
        end,
        nil
      )

      try do
        assert [%Wallet{account: account}, %Wallet{account: account}] =
                 Ash.load!([wallet, twin], :account)

        assert account.id == wallet.account_id
      after
        :telemetry.detach(ref)
      end

      assert_received {^ref, :lookup_accounts, 1}
      refute_received {^ref, _, _}
    end

    test "a record with a nil id gets nil and needs no lookup" do
      record = %Wallet{id: ID.generate(), account_id: nil, ledger: 1, deposit: 0}

      assert [%Wallet{account: nil}] =
               assert_tigerbeetle_calls([], fn -> Ash.load!([record], :account) end)
    end

    test "an Account that TigerBeetle does not know fails the whole read with AccountNotFound" do
      ledger = fresh_ledger()
      from = account!(ledger)
      known = open!(ledger, from, 1)
      missing = for _ <- 1..2, do: %{known | id: ID.generate(), account_id: ID.generate()}

      assert {:error, %Ash.Error.Invalid{errors: errors}} = Ash.load([known | missing], :account)

      assert Enum.all?(errors, &match?(%AccountNotFound{field: :account_id}, &1))

      assert errors |> Enum.map(& &1.account_id) |> Enum.sort() ==
               missing |> Enum.map(& &1.account_id) |> Enum.sort()

      # The message names TigerBeetle, the Account, its id and the attribute.
      [%{account_id: id} = error | _] = errors

      assert Exception.message(error) =~
               "TigerBeetle has no Account with the id #{id} (the id is from account_id)"
    end

    test "a load through a has_many relationship sends one lookup for the rows of all parents" do
      ledger = fresh_ledger()
      from = account!(ledger)

      holders =
        for name <- ["first", "second"] do
          holder = Ash.create!(Holder, %{name: name})

          for deposit <- [1, 2] do
            Wallet
            |> Ash.Changeset.for_create(:open, %{
              ledger: ledger,
              deposit: deposit,
              from_account_id: from
            })
            |> Ash.Changeset.force_change_attribute(:holder_id, holder.id)
            |> Ash.create!()
          end

          holder
        end

      loaded =
        assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
          Holder
          |> Ash.Query.filter(id in ^Enum.map(holders, & &1.id))
          |> Ash.Query.load(wallets: [:account])
          |> Ash.read!()
        end)

      for holder <- loaded do
        assert holder.wallets |> Enum.map(& &1.account.credits_posted) |> Enum.sort() == [1, 2]
      end
    end

    test "a stream looks up once for each batch" do
      ledger = fresh_ledger()
      from = account!(ledger)
      wallets = for deposit <- 1..5, do: open!(ledger, from, deposit)

      credits =
        assert_tigerbeetle_calls([lookup_accounts: 3], fn ->
          Wallet
          |> Ash.Query.filter(id in ^Enum.map(wallets, & &1.id))
          |> Ash.Query.load(:account)
          |> Ash.stream!(batch_size: 2, stream_with: :keyset)
          |> Enum.map(& &1.account.credits_posted)
        end)

      assert Enum.sort(credits) == [1, 2, 3, 4, 5]
    end

    test "a load of a formula looks up again, unless it reuses the Accounts of the records" do
      ledger = fresh_ledger()
      from = account!(ledger)
      wallet = Ash.load!(open!(ledger, from, 9), :account)

      # The default: a load gives the current value, so it reads TigerBeetle again.
      assert %Wallet{spendable: 9} =
               assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
                 Ash.load!(wallet, :spendable)
               end)

      assert %Wallet{spendable: 9} =
               assert_tigerbeetle_calls([], fn ->
                 Ash.load!(wallet, :spendable, reuse_values?: true)
               end)
    end

    test "a filter or a sort by the calculation or a formula is refused with a clear error" do
      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.InvalidFilterReference{}]}} =
               Wallet |> Ash.Query.filter(account[:credits_posted] > 0) |> Ash.read()

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.InvalidFilterReference{}]}} =
               Wallet |> Ash.Query.filter(spendable > 0) |> Ash.read()

      for field <- [:account, :spendable] do
        assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.UnsortableField{}]}} =
                 Wallet |> Ash.Query.sort(field) |> Ash.read()
      end
    end
  end

  describe "at compile time" do
    defp compile(calculations, attributes \\ nil, relationships \\ nil) do
      name = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

      attributes =
        attributes ||
          quote do
            tigerbeetle_id :account_id
          end

      {{:module, module, _, _}, _} =
        Code.eval_quoted(
          quote do
            defmodule unquote(name) do
              use Ash.Resource,
                domain: nil,
                data_layer: AshPostgres.DataLayer,
                extensions: [AshTigerBeetle.Resource]

              postgres do
                table "never_created"
                repo AshTigerBeetle.Test.Repo
              end

              attributes do
                uuid_primary_key :id
                unquote(attributes)
              end

              actions do
                defaults [:read]
              end

              relationships do
                unquote(relationships)
              end

              calculations do
                unquote(calculations)
              end
            end
          end
        )

      module
    end

    # The formulas are source text: in a quote, `account` would be a variable of this module
    # and not a reference.
    defp warnings(source, relationships \\ nil) do
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        compile(Code.string_to_quoted!(source), nil, relationships)
      end)
    end

    defp calculation(resource, name), do: Ash.Resource.Info.calculation(resource, name)

    test "the builtin gives the same calculation as the module form" do
      by_builtin =
        compile(
          quote do
            calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)
          end
        )

      by_module =
        compile(
          quote do
            calculate :account,
                      AshTigerBeetle.Account,
                      {AshTigerBeetle.Calculations.LookupAccount, account_id: :account_id}
          end
        )

      assert calculation(by_builtin, :account).calculation ==
               {LookupAccount, [account_id: :account_id]}

      assert %{calculation(by_builtin, :account) | __spark_metadata__: nil} ==
               %{calculation(by_module, :account) | __spark_metadata__: nil}
    end

    test "the calculation is not filterable and not sortable, also when written so" do
      resource =
        compile(
          quote do
            calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id),
              filterable?: true,
              sortable?: true
          end
        )

      assert %{filterable?: false, sortable?: false} = calculation(resource, :account)
    end

    test "an account_id that names no attribute is a compile error" do
      error =
        assert_raise Spark.Error.DslError, fn ->
          compile(
            quote do
              calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :nope)
            end
          )
        end

      assert error.message =~ "LookupAccount: account_id: the resource has no attribute :nope"
    end

    test "an account_id attribute with another type is a compile error" do
      error =
        assert_raise Spark.Error.DslError, fn ->
          compile(
            quote do
              calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :other)
            end,
            quote do
              attribute :other, :uuid
            end
          )
        end

      assert error.message =~ "the attribute :other has the type Ash.Type.UUID"
      assert error.message =~ "AshTigerBeetle.Type.ID"
    end

    test "a formula over the calculation that is still filterable or sortable is a warning" do
      text =
        warnings("""
        calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)
        calculate :posted, :integer, expr(account[:credits_posted])
        calculate :half, :integer, expr(account[:credits_posted]), filterable?: false
        calculate :twice, :integer, expr(posted * 2), filterable?: false, sortable?: false
        calculate :again, :integer, expr(posted + 1), sortable?: false
        """)

      assert text =~ "calculation :posted: the value comes from TigerBeetle"
      assert text =~ "Set `filterable? false` and `sortable? false`"
      assert text =~ ~r/calculation :half: .*Set `sortable\? false`, so/s
      # Through another formula.
      assert text =~ ~r/calculation :again: .*Set `filterable\? false`, so/s
      refute text =~ "calculation :twice:"
      refute text =~ "calculation :account:"
    end

    test "a formula through a relationship is a warning, also through a formula there" do
      text =
        warnings(
          """
          calculate :posted, :integer, expr(wallet.account[:credits_posted])
          calculate :left, :integer, expr(wallet.spendable)
          calculate :parent_posted, :integer, expr(parent.parent.account[:credits_posted])
          calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)
          calculate :deposit, :integer, expr(wallet.deposit)
          """,
          quote do
            belongs_to :wallet, AshTigerBeetle.Test.Ledger.Wallet,
              attribute_type: AshTigerBeetle.Type.ID

            belongs_to :parent, __MODULE__
          end
        )

      assert text =~ "calculation :posted: the value comes from TigerBeetle"
      assert text =~ "calculation :left: the value comes from TigerBeetle"
      assert text =~ "calculation :parent_posted: the value comes from TigerBeetle"
      refute text =~ "calculation :deposit:"
    end

    test "a formula that does not use the calculation gives no warning" do
      text =
        warnings("""
        calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)
        calculate :same, :boolean, expr(account_id == id)
        """)

      refute text =~ "comes from TigerBeetle"
    end
  end
end
