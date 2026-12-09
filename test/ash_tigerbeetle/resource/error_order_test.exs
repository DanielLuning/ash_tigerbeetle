defmodule AshTigerBeetle.Resource.ErrorOrderTest do
  # A resource with errors in several concerns at once reports one of them first. The
  # order is fixed: the change in the resource-level `changes` section, then the Account
  # calculation, then each action in the order of the DSL (a row action and a generic
  # action alike). This test holds that order, so that a change of the compile step cannot
  # move it without notice.
  use ExUnit.Case, async: true

  @transfer quote(
              do: [
                id: {:attribute, :id},
                debit_account_id: 1,
                credit_account_id: 2,
                amount: 1,
                ledger: 1,
                code: 1
              ]
            )

  # One defect for each concern, and the text of the error that it gives.
  defp defect(:global),
    do: quote(do: changes(do: change(create_transfers(transfers: [unquote(@transfer)]))))

  defp defect(:calc) do
    quote do
      calculations do
        calculate :account,
                  AshTigerBeetle.Account,
                  {AshTigerBeetle.Calculations.LookupAccount, account_id: :nope}
      end
    end
  end

  # The data layer of the resource is ETS, so a row action is refused.
  defp action(:row) do
    quote do
      create :pay do
        accept [:id]
        change create_transfers(transfers: [unquote(@transfer)])
      end
    end
  end

  # A generic create with no return type.
  defp action(:generic) do
    quote do
      action :send do
        argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
        run AshTigerBeetle.Actions.CreateTransfers
      end
    end
  end

  @reported %{
    global: "resource-level changes",
    row: "saves a row",
    generic: "return type",
    calc: "no attribute"
  }

  # Compiles a resource with the defects in this order and gives the first error.
  defp first_error(defects) do
    name = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")
    outside = for d <- defects, d in [:global, :calc], do: defect(d)
    actions = for d <- defects, d in [:row, :generic], do: action(d)

    body =
      quote do
        use Ash.Resource,
          data_layer: Ash.DataLayer.Ets,
          extensions: [AshTigerBeetle.Resource],
          domain: nil,
          validate_domain_inclusion?: false

        attributes do
          tigerbeetle_id :id, primary_key?: true
        end

        unquote_splicing(outside)

        actions do
          defaults [:read]
          unquote_splicing(actions)
        end
      end

    error =
      assert_raise Spark.Error.DslError, fn ->
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          Code.eval_quoted(quote(do: defmodule(unquote(name), do: unquote(body))))
        end)
      end

    message = Exception.message(error)
    [first] = for {defect, text} <- @reported, message =~ text, do: defect
    first
  end

  test "each defect alone is reported" do
    for defect <- [:global, :row, :generic, :calc], do: assert(first_error([defect]) == defect)
  end

  test "the resource-level change comes before everything" do
    for other <- [:row, :generic, :calc], do: assert(first_error([other, :global]) == :global)
    assert first_error([:row, :generic, :calc, :global]) == :global
  end

  test "the Account calculation comes before the actions" do
    assert first_error([:row, :calc]) == :calc
    assert first_error([:generic, :calc]) == :calc
    assert first_error([:row, :generic, :calc]) == :calc
  end

  test "the actions come in the order of the DSL, a row action and a generic action alike" do
    assert first_error([:row, :generic]) == :row
    assert first_error([:generic, :row]) == :generic
  end
end
