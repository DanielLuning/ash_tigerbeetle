defmodule AshTigerBeetle.ListCastTest do
  # A list argument of AshTigerBeetle.Transfer or AshTigerBeetle.Account is cast as one
  # list: each element once, field by field. Without that, Ash casts and checks each
  # element about five times, and a long list spends its time in garbage collection.
  # The list cast must give what Ash's cast of one element gives: the same structs, and
  # the same error (field and message) with the element's index in the path.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.{Account, Transfer}
  alias AshTigerBeetle.Test.Ledger.Wallet

  @transfer %{id: 1, debit_account_id: 2, credit_account_id: 3, amount: 10, ledger: 1, code: 1}
  @account %{id: 1, ledger: 1, code: 10}

  # The list path: Ash's own cast of the action argument.
  defp list_cast(action, argument, list) do
    input = Ash.ActionInput.for_action(Wallet, action, %{argument => list})

    if input.valid?,
      do: {:ok, input.arguments[argument]},
      else: {:error, input.errors}
  end

  # The element path: Ash's cast and check of one element, with initialised constraints.
  defp element_cast(type, item) do
    {:ok, constraints} = Spark.Options.validate([], Ash.Type.constraints(type))
    {:ok, constraints} = Ash.Type.init(type, constraints)

    with {:ok, value} <- Ash.Type.cast_input(type, item, constraints) do
      Ash.Type.apply_constraints(type, value, constraints)
    end
  end

  defp element_errors({:error, errors}), do: List.wrap(errors)

  # Two bad fields in one element give two errors; Ash's own list path reverses their
  # order, so the order has no meaning.
  # The element path gives a keyword list for a bad struct, and an exception otherwise.
  defp shape(errors) do
    errors
    |> Enum.map(fn
      error when is_list(error) -> {error[:field], error[:message]}
      error -> {error.field, error.message}
    end)
    |> Enum.sort()
  end

  defp compare(type, action, argument, good, cases) do
    for {label, item} <- cases do
      list = [good, item]

      case element_cast(type, item) do
        {:ok, value} ->
          {:ok, expected_good} = element_cast(type, good)

          assert list_cast(action, argument, list) == {:ok, [expected_good, value]},
                 "#{label}: the list cast differs from the element cast"

        error ->
          assert {:error, errors} = list_cast(action, argument, list), label

          assert shape(errors) == shape(element_errors(error)),
                 "#{label}: the list error differs from the element error"

          assert Enum.all?(errors, &(&1.path == [argument, 1])), label
      end
    end
  end

  test "a Transfer list casts each element as Ash casts one Transfer" do
    struct_good = struct(Transfer, @transfer)

    compare(Transfer, :create_transfers, :transfers, @transfer, [
      {"a valid map", Map.put(@transfer, :id, 99)},
      {"string keys", Map.new(@transfer, fn {k, v} -> {Atom.to_string(k), v} end)},
      {"a keyword list", Map.to_list(@transfer)},
      {"flags", Map.put(@transfer, :flags, [:linked, :pending])},
      {"every field",
       Map.merge(@transfer, %{
         pending_id: 4,
         user_data_128: 5,
         user_data_64: 6,
         user_data_32: 7,
         timeout: 8,
         timestamp: 9
       })},
      {"a UUID string id", Map.put(@transfer, :id, "00000000-0000-0000-0000-00000000002a")},
      {"a valid struct", struct_good},
      {"a JSON string", Jason.encode!(Map.put(@transfer, :id, 7))},
      {"a bad id", Map.put(@transfer, :id, "zz")},
      {"an id over u128", Map.put(@transfer, :id, Integer.pow(2, 128))},
      {"a code over u16", Map.put(@transfer, :code, 70_000)},
      {"a negative ledger", Map.put(@transfer, :ledger, -1)},
      {"no amount", Map.delete(@transfer, :amount)},
      {"no id", Map.delete(@transfer, :id)},
      {"an unknown key", Map.put(@transfer, :amout, 1)},
      {"an unknown string key", Map.put(@transfer, "amout", 1)},
      {"a bad flag", Map.put(@transfer, :flags, [:nope])},
      {"two bad fields", Map.merge(@transfer, %{code: 70_000, ledger: -1})},
      {"a struct with a bad code", %{struct_good | code: 70_000}},
      {"a struct without id", %{struct_good | id: nil}}
    ])
  end

  test "an Account list casts each element as Ash casts one Account" do
    compare(Account, :create_accounts, :accounts, @account, [
      {"a valid map", Map.put(@account, :id, 99)},
      {"a keyword list", Map.to_list(@account)},
      {"flags", Map.put(@account, :flags, [:linked, :history])},
      {"a valid struct", struct(Account, @account)},
      {"a code over u16", Map.put(@account, :code, 70_000)},
      {"no id", Map.delete(@account, :id)},
      {"an unknown key", Map.put(@account, :legder, 1)},
      {"a bad flag", Map.put(@account, :flags, [:pending])},
      {"a struct with a bad ledger", struct(Account, %{@account | ledger: -1})}
    ])
  end

  test "an element that is not a map is an error at its index, not a crash" do
    for item <- [5, :atom, [1, 2]] do
      assert {:error, [error]} = list_cast(:create_transfers, :transfers, [@transfer, item])
      # The path form of the other list errors; the message prints only the element.
      assert %Ash.Error.Changes.InvalidAttribute{path: [:transfers, 1], value: ^item} = error
      assert Exception.message(error) =~ "is invalid"
      refute Exception.message(error) =~ "debit_account_id"
    end
  end

  test "a range error keeps the value that was out of range" do
    assert {:error, [error]} =
             list_cast(:create_transfers, :transfers, [Map.put(@transfer, :code, 70_000)])

    assert %{field: :code, value: 70_000, path: [:transfers, 0]} = error
    assert Exception.message(error) =~ "Value: 70000"
  end

  test "only the first bad element gives an error" do
    list = [Map.put(@transfer, :code, 70_000), Map.delete(@transfer, :amount)]

    assert {:error, [%{field: :code, path: [:transfers, 0]}]} =
             list_cast(:create_transfers, :transfers, list)
  end

  test "a nil element is refused as before, and removed when the argument asks for that" do
    for item <- [nil, ""] do
      assert {:error, [%{field: :transfers, message: "no nil values"}]} =
               list_cast(:create_transfers, :transfers, [@transfer, item])
    end

    type = {:array, Transfer}
    {:ok, constraints} = Ash.Type.init(type, remove_nil_items?: true)
    {:ok, cast} = Ash.Type.cast_input(type, [@transfer, nil], constraints)
    assert {:ok, [%Transfer{}]} = Ash.Type.apply_constraints(type, cast, constraints)
  end

  test "with nil_items?: true a nil element passes the cast, as Ash's option says" do
    # The build step refuses it before any request: each element must be a Transfer.
    type = {:array, Transfer}
    {:ok, constraints} = Ash.Type.init(type, nil_items?: true)
    {:ok, cast} = Ash.Type.cast_input(type, [@transfer, nil], constraints)
    assert {:ok, [%Transfer{}, nil]} = Ash.Type.apply_constraints(type, cast, constraints)
  end

  test "a row action's list argument gives the same element path and value" do
    changeset = fn transfers ->
      Ash.Changeset.for_create(Wallet, :fund_many, %{ledger: 1, deposit: 0, transfers: transfers})
    end

    assert %{errors: [%Ash.Error.Changes.InvalidAttribute{path: [:transfers, 1], value: 5}]} =
             changeset.([@transfer, 5])

    assert %{errors: [%{field: :code, value: 70_000, path: [:transfers, 0]}]} =
             changeset.([Map.put(@transfer, :code, 70_000)])
  end

  test "a nil or empty list stays as it is" do
    assert list_cast(:create_transfers, :transfers, nil) == {:ok, nil}
    assert list_cast(:create_transfers, :transfers, []) == {:ok, []}
  end
end

defmodule AshTigerBeetle.ListCastCostTest do
  # The cost goal of the list cast: each element is cast once. The count of id casts for a
  # list is the count for one new/1, times the length of the list. A call count is global
  # to the node, so this module does not run async.
  use ExUnit.Case, async: false

  alias AshTigerBeetle.Test.Ledger.Wallet

  @id_cast {AshTigerBeetle.Type.ID, :cast_input, 2}

  defp id_casts(fun) do
    :erlang.trace_pattern(@id_cast, true, [:call_count])
    :erlang.trace(self(), true, [:call])

    try do
      fun.()
      {:call_count, count} = :erlang.trace_info(@id_cast, :call_count)
      count
    after
      :erlang.trace(self(), false, [:call])
      :erlang.trace_pattern(@id_cast, false, [:call_count])
    end
  end

  test "a list of n Transfers casts the ids as n calls of new/1 do" do
    item = %{id: 1, debit_account_id: 2, credit_account_id: 3, amount: 10, ledger: 1, code: 1}
    n = 20

    one = id_casts(fn -> {:ok, _} = AshTigerBeetle.Transfer.new(item) end)

    list =
      id_casts(fn ->
        input =
          Ash.ActionInput.for_action(Wallet, :create_transfers, %{
            transfers: List.duplicate(item, n)
          })

        assert input.valid?
      end)

    assert one > 0
    assert list == n * one
  end
end
