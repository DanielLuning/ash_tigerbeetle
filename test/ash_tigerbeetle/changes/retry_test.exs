defmodule AshTigerBeetle.Changes.RetryTest do
  # research-6je.29: a retry with the same ids after the first try saved its row and its
  # events, and only the reply was lost. The extension has no retry code: the app writes
  # the comparison (documentation/ids.md, "Retries"). These tests pin that pattern and the
  # cases around it. The rule: the same ids and the same input give the stored result;
  # other input gives an error and changes nothing.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test,
    only: [assert_tigerbeetle_calls: 2, assert_account: 2, assert_transfer: 2]

  require Ash.Expr

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.RetryRow

  defp create(action, input, opts \\ []) do
    {changeset_opts, create_opts} = Keyword.split(opts, [:actor, :return_skipped_upsert?])

    RetryRow
    |> Ash.Changeset.for_create(action, input, changeset_opts)
    |> Ash.create(Keyword.merge(Keyword.take(changeset_opts, [:actor]), create_opts))
  end

  defp update(row, action, args),
    do: row |> Ash.Changeset.for_update(action, args) |> Ash.update()

  defp row(id), do: Ash.get!(RetryRow, id)

  defp stored(id),
    do:
      Map.take(row(id), [:id, :account_id, :ref, :ledger, :amount, :note, :owner_id, :updated_at])

  defp statuses(record, key), do: Enum.map(record.__metadata__[key] || [], & &1.status)

  defp input(ledger, from) do
    %{
      id: ID.generate(),
      account_id: ID.generate(),
      ref: "r-#{System.unique_integer([:positive])}",
      ledger: ledger,
      amount: 100,
      note: "n1",
      from_account_id: from
    }
  end

  setup do
    ledger = fresh_ledger()
    from = account!(ledger)
    %{ledger: ledger, from: from, input: input(ledger, from)}
  end

  describe "a create retried after its row was saved, by primary key" do
    setup %{input: input} do
      assert {:ok, _} = create(:open_retry, input)
      %{before: stored(input.id)}
    end

    test "a plain create fails on the row key and sends no request", ctx do
      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               assert_tigerbeetle_calls([], fn -> create(:open, ctx.input) end)

      assert %Ash.Error.Changes.InvalidAttribute{field: :id} = error
    end

    test "the same input gives the stored result: exists, exists, and no value changes", ctx do
      assert {:ok, record} =
               assert_tigerbeetle_calls([create_accounts: 1, create_transfers: 1], fn ->
                 create(:open_retry, ctx.input)
               end)

      assert statuses(record, :tigerbeetle_accounts) == [:exists]
      assert statuses(record, :tigerbeetle_transfers) == [:exists]
      # upsert_fields [] keeps the values and the update timestamp.
      assert stored(ctx.input.id) == ctx.before
      assert_account(ctx.input.account_id, credits_posted: 100)
    end

    test "a changed stored input gives StaleRecord, sends nothing and keeps the row", ctx do
      changes = [
        account_id: ID.generate(),
        ref: "other",
        ledger: ctx.ledger + 1,
        amount: 101,
        note: "n2",
        owner_id: Ash.UUID.generate()
      ]

      for {field, value} <- changes do
        assert {:error, %Ash.Error.Invalid{errors: [error]}} =
                 assert_tigerbeetle_calls([], fn ->
                   create(:open_retry, Map.put(ctx.input, field, value))
                 end)

        # The error names no field.
        assert %Ash.Error.Changes.StaleRecord{} = error
        assert stored(ctx.input.id) == ctx.before
      end

      assert_account(ctx.input.account_id, credits_posted: 100)
    end

    test "a changed argument that the row does not store is checked by TigerBeetle", ctx do
      other = account!(ctx.ledger)

      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               assert_tigerbeetle_calls([create_accounts: 1, create_transfers: 1], fn ->
                 create(:open_retry, %{ctx.input | from_account_id: other})
               end)

      assert %Error.CreateTransfer{status: :exists_with_different_debit_account_id} = error
      assert stored(ctx.input.id) == ctx.before
    end

    test "return_skipped_upsert? drops a changed input and returns the stored row", ctx do
      # An Ash opt-in, documented in ids.md as not to be combined with the comparison: the
      # changes then build their requests from the stored row, and TigerBeetle answers exists.
      assert {:ok, record} =
               assert_tigerbeetle_calls([create_accounts: 1, create_transfers: 1], fn ->
                 create(:open_retry, %{ctx.input | note: "n2"}, return_skipped_upsert?: true)
               end)

      assert record.note == "n1"
      assert record.__metadata__.upsert_skipped
      assert statuses(record, :tigerbeetle_transfers) == [:exists]
      assert stored(ctx.input.id) == ctx.before
    end
  end

  describe "the comparison for a nullable field" do
    test "the nil-safe form passes a true retry and refuses a set field cleared", ctx do
      input = Map.put(ctx.input, :owner_id, Ash.UUID.generate())
      assert {:ok, _} = create(:open_retry, input)
      before = stored(input.id)

      assert {:ok, record} = create(:open_retry, input)
      assert statuses(record, :tigerbeetle_transfers) == [:exists]

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Changes.StaleRecord{}]}} =
               assert_tigerbeetle_calls([], fn ->
                 create(:open_retry, %{input | owner_id: nil})
               end)

      assert stored(input.id) == before
    end
  end

  describe "the upsert options passed on the call" do
    setup %{input: input} do
      assert {:ok, _} = create(:open, input)
      %{before: stored(input.id)}
    end

    test "with upsert_fields [] and the comparison: as on the action", ctx do
      # The same condition as :open_retry: every stored input, nil-safe for owner_id.
      condition =
        Ash.Expr.expr(
          id == upsert_conflict(:id) and
            account_id == upsert_conflict(:account_id) and
            ref == upsert_conflict(:ref) and
            ledger == upsert_conflict(:ledger) and
            amount == upsert_conflict(:amount) and
            note == upsert_conflict(:note) and
            ((is_nil(owner_id) and is_nil(upsert_conflict(:owner_id))) or
               owner_id == upsert_conflict(:owner_id))
        )

      opts = [upsert?: true, upsert_fields: [], upsert_condition: condition]

      assert {:ok, record} = create(:open, ctx.input, opts)
      assert statuses(record, :tigerbeetle_accounts) == [:exists]
      assert statuses(record, :tigerbeetle_transfers) == [:exists]
      assert stored(ctx.input.id) == ctx.before

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Changes.StaleRecord{}]}} =
               assert_tigerbeetle_calls([], fn ->
                 create(:open, %{ctx.input | note: "n2"}, opts)
               end)
    end

    test "a field missing from the comparison is not checked: its new value is dropped", ctx do
      # ids.md: a partial condition is the hazard, not a lighter form of the pattern.
      condition = Ash.Expr.expr(amount == upsert_conflict(:amount))
      opts = [upsert?: true, upsert_fields: [], upsert_condition: condition]

      assert {:ok, record} = create(:open, %{ctx.input | note: "n2"}, opts)
      assert statuses(record, :tigerbeetle_transfers) == [:exists]
      assert stored(ctx.input.id) == ctx.before
    end

    test "a plain upsert with no comparison overwrites a field TigerBeetle never sees", ctx do
      assert {:ok, record} = create(:open, %{ctx.input | note: "n2"}, upsert?: true)
      assert statuses(record, :tigerbeetle_transfers) == [:exists]
      assert row(ctx.input.id).note == "n2"
    end
  end

  describe "a create retried by another identity" do
    setup %{input: input} do
      assert {:ok, _} = create(:open_retry_by_ref, input)
      %{before: stored(input.id)}
    end

    test "the same input with the same ids gives exists, exists", ctx do
      assert {:ok, record} =
               assert_tigerbeetle_calls([create_accounts: 1, create_transfers: 1], fn ->
                 create(:open_retry_by_ref, ctx.input)
               end)

      assert statuses(record, :tigerbeetle_accounts) == [:exists]
      assert statuses(record, :tigerbeetle_transfers) == [:exists]
      assert stored(ctx.input.id) == ctx.before
    end

    test "the comparison of the ids refuses an omitted or a new id", ctx do
      for retry <- [
            Map.drop(ctx.input, [:id, :account_id]),
            %{ctx.input | id: ID.generate()}
          ] do
        assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Changes.StaleRecord{}]}} =
                 assert_tigerbeetle_calls([], fn -> create(:open_retry_by_ref, retry) end)

        assert stored(ctx.input.id) == ctx.before
      end
    end

    test "with no comparison, omitted ids keep the stored ids", ctx do
      # The defaults are not upsert fields (ash_postgres), so the row keeps its ids.
      assert {:ok, record} =
               create(:open_by_ref_plain, Map.drop(ctx.input, [:id, :account_id]))

      assert record.id == ctx.input.id
      assert statuses(record, :tigerbeetle_transfers) == [:exists]
      assert_account(ctx.input.account_id, credits_posted: 100)
    end

    test "with no comparison, a new id rewrites the key and moves the money twice", ctx do
      # The hazard ids.md documents: TigerBeetle deduplicates by id only.
      new_id = ID.generate()

      assert {:ok, record} = create(:open_by_ref_plain, %{ctx.input | id: new_id})
      assert statuses(record, :tigerbeetle_transfers) == [:created]
      assert [%{id: ^new_id}] = Ash.read!(RetryRow)
      assert_transfer(ctx.input.id, amount: 100)
      assert_transfer(new_id, amount: 100)
      assert_account(ctx.input.account_id, credits_posted: 200)
    end
  end

  describe "a first try that stored the Account but not the Transfer" do
    test "the retry with the same ids inserts the row: Account exists, Transfer created",
         ctx do
      other_ledger = account!(ctx.ledger + 1)

      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               create(:open_retry, %{ctx.input | from_account_id: other_ledger})

      assert %Error.CreateTransfer{status: :accounts_must_have_the_same_ledger} = error
      assert Ash.read!(RetryRow) == []
      assert_account(ctx.input.account_id, credits_posted: 0)

      assert {:ok, record} = create(:open_retry, ctx.input)
      assert statuses(record, :tigerbeetle_accounts) == [:exists]
      assert statuses(record, :tigerbeetle_transfers) == [:created]
      assert record.__metadata__.upsert_action == :insert

      assert {:ok, record} = create(:open_retry, ctx.input)
      assert statuses(record, :tigerbeetle_accounts) == [:exists]
      assert statuses(record, :tigerbeetle_transfers) == [:exists]
      assert record.__metadata__.upsert_action == :update
      assert_account(ctx.input.account_id, credits_posted: 100)
    end
  end

  describe "a linked chain retried after its row was saved" do
    test "exists for each event, one lookup (ADR 0007), and success", ctx do
      input = Map.put(ctx.input, :fee_transfer_id, ID.generate())
      assert {:ok, _} = create(:open_retry_chain, input)
      before = stored(input.id)

      assert {:ok, record} =
               assert_tigerbeetle_calls(
                 [create_accounts: 1, create_transfers: 1, lookup_transfers: 1],
                 fn -> create(:open_retry_chain, input) end
               )

      assert statuses(record, :tigerbeetle_transfers) == [:exists, :exists]
      assert stored(input.id) == before
      assert_account(input.account_id, credits_posted: 100, debits_posted: 1)
    end
  end

  describe "policies on the retry" do
    test "a simple check passes the retry, and a refused actor sends nothing", ctx do
      admin = %{id: Ash.UUID.generate(), admin: true}
      assert {:ok, _} = create(:open_retry_admin, ctx.input, actor: admin)

      assert {:ok, record} = create(:open_retry_admin, ctx.input, actor: admin)
      assert statuses(record, :tigerbeetle_transfers) == [:exists]

      assert {:error, %Ash.Error.Forbidden{errors: [%Ash.Error.Forbidden.Policy{}]}} =
               assert_tigerbeetle_calls([], fn ->
                 create(:open_retry_admin, ctx.input, actor: %{admin | admin: false})
               end)
    end

    test "a filter check that needs the row refuses even a first create, before any write (ADR 0005)",
         ctx do
      # No row exists yet: the action is refused before the data layer, so a retry is
      # refused the same way. As for a plain create (tracer_test.exs): Ash raises this.
      owner = %{id: Ash.UUID.generate()}
      input = Map.put(ctx.input, :owner_id, owner.id)

      error =
        assert_tigerbeetle_calls([], fn ->
          assert_raise(Ash.Error.Forbidden, fn ->
            create(:open_retry_owner, input, actor: owner)
          end)
        end)

      assert [%Ash.Error.Forbidden.CannotFilterCreates{}] = error.errors
      assert Ash.read!(RetryRow) == []
    end
  end

  describe "an update retried after it was committed" do
    setup ctx do
      assert {:ok, record} = create(:open, ctx.input)
      %{record: record}
    end

    test "a plain add is applied again while TigerBeetle answers exists", ctx do
      # The reason ids.md advises one row for each Transfer that moves money.
      args = %{transfer_id: ID.generate(), from_account_id: ctx.from, by: 5}
      assert {:ok, _} = update(row(ctx.record.id), :add, args)

      assert {:ok, record} =
               assert_tigerbeetle_calls([create_transfers: 1], fn ->
                 update(row(ctx.record.id), :add, args)
               end)

      assert statuses(record, :tigerbeetle_transfers) == [:exists]
      # The row and the ledger now disagree.
      assert row(ctx.record.id).amount == 110
      assert_account(ctx.input.account_id, credits_posted: 105)
    end

    test "the app's last-Transfer-id guard makes the immediate retry give exists", ctx do
      t = ID.generate()
      args = %{transfer_id: t, from_account_id: ctx.from, by: 5}
      assert {:ok, _} = update(row(ctx.record.id), :add_once, args)

      assert {:ok, record} = update(row(ctx.record.id), :add_once, args)
      assert statuses(record, :tigerbeetle_transfers) == [:exists]
      assert row(ctx.record.id).amount == 105

      # Other input reaches a Transfer field: TigerBeetle refuses and the action fails.
      # The guard keeps the row's values, so the row looks the same with or without the
      # rollback here; the rollback itself is tested in the create cases above.
      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               update(row(ctx.record.id), :add_once, %{args | by: 6})

      assert %Error.CreateTransfer{status: :exists_with_different_amount} = error
      assert row(ctx.record.id).amount == 105
      assert_account(ctx.input.account_id, credits_posted: 105)
    end

    test "the guard refuses other input for a field TigerBeetle never sees", ctx do
      args = %{transfer_id: ID.generate(), from_account_id: ctx.from, note: "a"}
      assert {:ok, _} = update(row(ctx.record.id), :set_note_once, args)

      assert {:ok, _} = update(row(ctx.record.id), :set_note_once, args)

      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               assert_tigerbeetle_calls([], fn ->
                 update(row(ctx.record.id), :set_note_once, %{args | note: "b"})
               end)

      assert %Ash.Error.Changes.InvalidArgument{field: :note} = error
      assert row(ctx.record.id).note == "a"
    end

    test "the guard covers only the immediate retry", ctx do
      t1 = %{transfer_id: ID.generate(), from_account_id: ctx.from, by: 5}
      t2 = %{transfer_id: ID.generate(), from_account_id: ctx.from, by: 7}
      assert {:ok, _} = update(row(ctx.record.id), :add_once, t1)
      assert {:ok, _} = update(row(ctx.record.id), :add_once, t2)

      assert {:ok, record} = update(row(ctx.record.id), :add_once, t1)
      assert statuses(record, :tigerbeetle_transfers) == [:exists]
      assert row(ctx.record.id).amount == 117
      assert_account(ctx.input.account_id, credits_posted: 112)
    end
  end
end
