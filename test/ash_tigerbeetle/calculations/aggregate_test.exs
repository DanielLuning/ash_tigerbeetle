defmodule AshTigerBeetle.Calculations.AggregateTest do
  # The `tigerbeetle_count` .. `tigerbeetle_list` declarations: each becomes a calculation
  # that runs in memory and gives the value that Ash gives the same aggregate as SQL. The
  # Holder fixture has the aggregates in pairs over the same Wallets: `sql_*` reads the
  # deposit, `tb_*` reads credits_posted from TigerBeetle. A Wallet that only got its deposit
  # has the same value in both, so each pair must be equal. At compile time: the calculation
  # that a declaration becomes, and the verifier warnings.
  # Not async: the compile tests capture stderr, which is global, so a warning of another
  # async test module would land in their text, and theirs in the other's.
  use AshTigerBeetle.Test.DataCase, async: false

  require Ash.Query

  alias Ash.Resource.Info
  alias AshTigerBeetle.Test.Ledger.{Group, Holder, Wallet}

  @pairs [
    :count,
    :uniq_count,
    :sum,
    :min,
    :max,
    :avg,
    :first,
    :list,
    :uniq_list,
    :default_sum,
    :exists,
    :first_wallet
  ]

  defp open!(ledger, from, deposit, holder, opts \\ []) do
    Wallet
    |> Ash.Changeset.for_create(:open, %{ledger: ledger, deposit: deposit, from_account_id: from})
    |> Ash.Changeset.force_change_attribute(:holder_id, holder.id)
    |> Ash.Changeset.force_change_attribute(:closed, Keyword.get(opts, :closed, false))
    |> Ash.create!()
  end

  # Holders with no Wallet, with one, and with three where two have the same deposit.
  defp holders!(group \\ nil) do
    ledger = fresh_ledger()
    from = account!(ledger)
    group_id = group && group.id

    for deposits <- [[], [10], [30, 20, 20]] do
      holder = Ash.create!(Holder, %{name: "h#{length(deposits)}", group_id: group_id})
      for deposit <- deposits, do: open!(ledger, from, deposit, holder)
      holder
    end
  end

  defp read!(holders, loads, opts \\ []) do
    Holder
    |> Ash.Query.filter(id in ^Enum.map(holders, & &1.id))
    |> Ash.Query.sort(:name)
    |> Ash.Query.load(loads)
    |> Ash.read!(opts)
  end

  defp field(record, name), do: Map.fetch!(record, name)

  defp flush_queries do
    receive do
      {:query, _} -> flush_queries()
    after
      0 -> :ok
    end
  end

  describe "a read" do
    test "each declaration gives the value of the same aggregate as SQL" do
      holders = holders!()
      loads = Enum.flat_map(@pairs, &[:"sql_#{&1}", :"tb_#{&1}"])

      for holder <- read!(holders, loads), kind <- @pairs do
        assert field(holder, :"tb_#{kind}") == field(holder, :"sql_#{kind}"),
               "#{kind} of #{holder.name}: #{inspect(field(holder, :"tb_#{kind}"))} != " <>
                 inspect(field(holder, :"sql_#{kind}"))
      end

      assert [empty, _one, three] = read!(holders, [:tb_sum, :tb_default_sum, :tb_uniq_list])
      assert empty.tb_sum == nil
      assert empty.tb_default_sum == 0
      assert three.tb_uniq_list == [20, 30]
    end

    test "a declaration looks up the Accounts of all records of a read at once" do
      holders = holders!()

      assert [nil, 10, 70] =
               assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
                 read!(holders, [:tb_sum])
               end)
               |> Enum.map(& &1.tb_sum)
    end

    test "a filter can use a value from TigerBeetle and a template of the actor" do
      holders = holders!()

      # The filter spendable > 15 drops the Wallet with 10.
      assert [nil, nil, 70] =
               holders |> read!([:tb_filtered_sum]) |> Enum.map(& &1.tb_filtered_sum)

      for holder <- read!(holders, [:sql_actor_sum, :tb_actor_sum], actor: %{min: 15}) do
        assert holder.tb_actor_sum == holder.sql_actor_sum
      end
    end

    test "a policy of the related resource applies, unless authorize? is false" do
      ledger = fresh_ledger()
      from = account!(ledger)
      holder = Ash.create!(Holder, %{name: "guarded"})
      open!(ledger, from, 5, holder)
      open!(ledger, from, 7, holder, closed: true)

      loaded =
        read!(
          [holder],
          [:sql_guarded_sum, :tb_guarded_sum, :sql_unguarded_sum, :tb_unguarded_sum],
          actor: %{}
        )

      assert [%{tb_guarded_sum: 5, sql_guarded_sum: 5}] = loaded
      assert [%{tb_unguarded_sum: 12, sql_unguarded_sum: 12}] = loaded
    end

    test "a read action of the related resource applies" do
      ledger = fresh_ledger()
      from = account!(ledger)
      holder = Ash.create!(Holder, %{name: "open"})
      open!(ledger, from, 5, holder)
      open!(ledger, from, 7, holder, closed: true)

      assert [%{sql_open_sum: 5, tb_open_sum: 5}] = read!([holder], [:sql_open_sum, :tb_open_sum])
    end

    test "a path of two relationships, and a declaration over a declaration" do
      group = Ash.create!(Group, %{})
      holders!(group)

      assert %Group{sql_sum: 80, tb_sum: 80, tb_sum_of_sums: 80} =
               Ash.load!(group, [:sql_sum, :tb_sum, :tb_sum_of_sums])
    end

    test "a join filter and a policy on the second step of a path" do
      ledger = fresh_ledger()
      from = account!(ledger)
      group = Ash.create!(Group, %{})
      holder = Ash.create!(Holder, %{name: "joined", group_id: group.id})
      for deposit <- [10, 20, 30], do: open!(ledger, from, deposit, holder)
      open!(ledger, from, 40, holder, closed: true)

      fields = [:sql_join_sum, :tb_join_sum, :sql_guarded_sum, :tb_guarded_sum]

      assert %Group{sql_join_sum: 90, tb_join_sum: 90, sql_guarded_sum: 60, tb_guarded_sum: 60} =
               Ash.load!(group, fields, actor: %{})
    end

    test "a formula, a code interface and a record load use the declaration" do
      [_, _, holder] = holders!()

      assert %Holder{tb_sum_plus_one: 71} = Ash.load!(holder, :tb_sum_plus_one)
      assert %Holder{tb_sum: 70} = Holder.get_holder!(holder.id, load: [:tb_sum])
    end

    test "a filter or a sort by a declaration is refused with a clear error" do
      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.InvalidFilterReference{}]}} =
               Holder |> Ash.Query.filter(tb_sum > 0) |> Ash.read()

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.UnsortableField{}]}} =
               Holder |> Ash.Query.sort(:tb_sum) |> Ash.read()
    end

    # The reading guide states this cost. Ash shares a relationship that a calculation
    # needs with the query's own load of it only when the read has no authorization. If
    # this test fails after an Ash upgrade, the guide text is out of date.
    test "a declaration and a load of the same relationship look up twice with authorization" do
      holders = holders!()

      for {authorize?, lookups} <- [{true, 2}, {false, 1}] do
        assert [nil, 10, 70] =
                 assert_tigerbeetle_calls([lookup_accounts: lookups], fn ->
                   read!(holders, [:tb_sum, wallets: [:credits_posted]], authorize?: authorize?)
                 end)
                 |> Enum.map(& &1.tb_sum)
      end
    end

    # The third way that the guide names to read the rows once: the read loads the
    # relationship with the value, and a later load of the declaration with reuse_values?
    # and authorize?: false uses those rows, with no database query and no lookup. With
    # authorization, Ash reads the rows again so that their policies apply (a security fix
    # of Ash 3.42).
    test "with reuse_values? a declaration uses the loaded rows: no query and no lookup" do
      holders = read!(holders!(), wallets: [:credits_posted])
      me = self()
      handler = {__MODULE__, make_ref()}

      :telemetry.attach(
        handler,
        [:ash_tiger_beetle, :test, :repo, :query],
        fn _event, _measurements, metadata, _config -> send(me, {:query, metadata.query}) end,
        nil
      )

      # The handler sees the queries of this process: a load without the option sends one.
      Ash.load!(holders, :tb_sum)
      assert_received {:query, _}
      flush_queries()

      assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
        Ash.load!(holders, :tb_sum, reuse_values?: true)
      end)

      assert_received {:query, _}
      flush_queries()

      loaded =
        assert_tigerbeetle_calls([], fn ->
          Ash.load!(holders, :tb_sum, reuse_values?: true, authorize?: false)
        end)

      :telemetry.detach(handler)

      assert Enum.map(loaded, & &1.tb_sum) == [nil, 10, 70]
      refute_received {:query, _}
    end

    # A limit that the guide states: such an aggregate runs as SQL, and the database does
    # not have the value. The declarations are the only form that runs in memory. The data
    # layer asks the calculation for an SQL expression while it builds the query, and the
    # extension's calculations have none, so the error comes before any SQL is sent.
    test "an aggregate that a query adds at run time over a value from TigerBeetle fails" do
      assert {:error, %Ash.Error.Unknown{} = error} = Ash.sum(Wallet, :credits_posted)
      assert Exception.message(error) =~ "LookupAccount.expression/2 is undefined"

      assert {:error, %Ash.Error.Unknown{} = error} = Ash.sum(Holder, :tb_sum)
      assert Exception.message(error) =~ "Aggregate.expression/2 is undefined"

      error =
        assert_raise Ash.Error.Unknown, fn ->
          Holder
          |> Ash.Query.aggregate(:total, :sum, :wallets, field: :credits_posted)
          |> Ash.read()
        end

      assert Exception.message(error) =~ "LookupAccount.expression/2 is undefined"
    end
  end

  describe "at compile time" do
    defp compile(source) do
      name = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

      {{:module, module, _, _}, _} =
        Code.eval_string("""
        defmodule #{inspect(name)} do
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
          end

          actions do
            defaults [:read]
          end

          relationships do
            has_many :wallets, AshTigerBeetle.Test.Ledger.Wallet, destination_attribute: :holder_id
          end

          #{source}
        end
        """)

      module
    end

    defp warnings(source), do: ExUnit.CaptureIO.capture_io(:stderr, fn -> compile(source) end)

    test "a declaration becomes a calculation with the type of its kind" do
      for {name, type} <- [
            tb_sum: AshTigerBeetle.Type.Amount,
            tb_count: Ash.Type.Integer,
            tb_avg: Ash.Type.Float,
            tb_exists: Ash.Type.Boolean,
            tb_list: {:array, AshTigerBeetle.Type.Amount}
          ] do
        refute Info.aggregate(Holder, name)

        assert %{type: ^type, filterable?: false, sortable?: false} =
                 Info.calculation(Holder, name)
      end

      assert Info.aggregate(Holder, :sql_sum)
    end

    test "a declaration of sum, min, max, first or list needs the type" do
      error =
        assert_raise Spark.Error.DslError, fn ->
          compile("""
          aggregates do
            tigerbeetle_sum :total, :wallets, :credits_posted
          end
          """)
        end

      assert error.message =~ "required :type option not found"
    end

    test "an Ash aggregate over a value from TigerBeetle is an error with the fix" do
      text =
        warnings("""
        aggregates do
          sum :total, :wallets, :credits_posted
          count :open, :wallets do
            filter expr(spendable > 0)
          end
          sum :deposits, :wallets, :deposit
        end
        """)

      assert text =~
               "aggregates -> total :\n  the aggregate reads a value that no data layer has"

      assert text =~
               "Write `tigerbeetle_sum` instead of `sum`, with `type: AshTigerBeetle.Type.Amount`"

      assert text =~ "Write `tigerbeetle_count` instead of `count`: it runs in memory"
      refute text =~ "deposits"
    end

    test "a declaration that reads no value from TigerBeetle is a warning" do
      text =
        warnings("""
        aggregates do
          tigerbeetle_sum :deposits, :wallets, :deposit, type: AshTigerBeetle.Type.Amount
          tigerbeetle_count :wallet_count, :wallets
        end
        """)

      assert text =~ "aggregate :deposits: the aggregate reads no value from TigerBeetle"
      assert text =~ "Write `sum` instead of `tigerbeetle_sum`"
      assert text =~ "Write `count` instead of `tigerbeetle_count`"
    end

    test "a declaration with another type than the field is a warning" do
      text =
        warnings("""
        aggregates do
          tigerbeetle_sum :total, :wallets, :credits_posted, type: :string
          tigerbeetle_list :all, :wallets, :credits_posted, type: AshTigerBeetle.Type.Amount
        end
        """)

      assert text =~ "aggregate :total: the aggregate has the type Ash.Type.String, but"
      assert text =~ "Set `type AshTigerBeetle.Type.Amount`"
      refute text =~ "aggregate :all:"
    end

    test "an inline aggregate over a value from TigerBeetle in a formula is a warning" do
      text =
        warnings("""
        calculations do
          calculate :total, :integer, expr(sum(wallets, field: :credits_posted)),
            filterable?: false,
            sortable?: false
          calculate :deposits, :integer, expr(sum(wallets, field: :deposit))
        end
        """)

      assert text =~ "calculation :total: an inline aggregate or exists in the expression"
      assert text =~ "`tigerbeetle_sum`"
      refute text =~ "calculation :deposits:"
    end

    # Each resource has a declaration over the other. The transformer does not look at the
    # related resource, so the two do not wait for each other, and the verifier, which
    # runs when both are compiled, sees both: it finds the Ash aggregate of A and the wrong
    # type of B, which it can only find through the other resource.
    @tag :tmp_dir
    test "two resources with a declaration over each other compile", %{tmp_dir: dir} do
      prefix =
        "AshTigerBeetle.Calculations.AggregateTest.Mutual#{System.unique_integer([:positive])}"

      resource = fn name, other, relationship, aggregate ->
        """
        defmodule #{prefix}.#{name} do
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
            tigerbeetle_id :account_id
            attribute :other_id, :uuid
          end

          relationships do
            #{relationship} :other, #{prefix}.#{other}, #{if relationship == "has_many", do: "destination_attribute: :other_id", else: "source_attribute: :other_id"}
          end

          calculations do
            calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)

            calculate :credits_posted, AshTigerBeetle.Type.Amount, expr(account[:credits_posted]),
              filterable?: false,
              sortable?: false
          end

          aggregates do
            #{aggregate}
          end

          actions do
            defaults [:read]
          end
        end
        """
      end

      files =
        for {name, source} <- [
              {"a.ex",
               resource.("A", "B", "has_many", """
               tigerbeetle_sum :total, :other, :credits_posted, type: AshTigerBeetle.Type.Amount
               sum :bad, :other, :credits_posted
               """)},
              {"b.ex",
               resource.("B", "A", "belongs_to", """
               tigerbeetle_first :other_posted, :other, :credits_posted,
                 type: AshTigerBeetle.Type.Amount
               tigerbeetle_first :wrong, :other, :credits_posted, type: :string
               """)}
            ] do
          path = Path.join(dir, name)
          File.write!(path, source)
          path
        end

      text =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert {:ok, _modules, %{compile_warnings: compile, runtime_warnings: runtime}} =
                   Kernel.ParallelCompiler.compile(files, return_diagnostics: true)

          send(self(), {:diagnostics, Enum.map(compile ++ runtime, & &1.message)})
        end)

      assert_received {:diagnostics, diagnostics}
      text = Enum.join([text | diagnostics], "\n")

      assert text =~ "aggregates -> bad :\n  the aggregate reads a value that no data layer has"
      assert text =~ "B aggregate :wrong: the aggregate has the type Ash.Type.String"
      refute text =~ ":total"
      refute text =~ ":other_posted"

      for {name, field} <- [{"A", :total}, {"B", :other_posted}] do
        assert %{calculation: {AshTigerBeetle.Calculations.Aggregate, _}} =
                 Info.calculation(Module.concat(prefix, name), field)
      end
    end
  end
end
