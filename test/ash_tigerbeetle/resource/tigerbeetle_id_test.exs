defmodule AshTigerBeetle.Resource.TigerBeetleIdTest do
  # research-6je.32: the tigerbeetle_id helper in the attributes section. Compile only.
  use ExUnit.Case, async: true

  defp compile(attributes, actions \\ nil) do
    name = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

    actions =
      actions ||
        quote do
          defaults [:read]
        end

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
            unquote(attributes)
          end

          actions do
            unquote(actions)
          end
        end
      end
    )

    name
  end

  defp attribute(resource, name), do: Ash.Resource.Info.attribute(resource, name)

  defp without_metadata(attribute), do: %{attribute | __spark_metadata__: nil}

  test "the defaults: the id type, not nil, the generate default, public and writable" do
    resource =
      compile(
        quote do
          tigerbeetle_id :id, primary_key?: true
          tigerbeetle_id :account_id
        end
      )

    account_id = attribute(resource, :account_id)
    assert account_id.type == AshTigerBeetle.Type.ID
    assert account_id.allow_nil? == false
    assert account_id.default == (&AshTigerBeetle.ID.generate/0)
    assert account_id.public? == true
    assert account_id.writable? == true
    assert account_id.primary_key? == false

    assert attribute(resource, :id).primary_key? == true
    assert Ash.Resource.Info.primary_key(resource) == [:id]
  end

  test "the helper gives the same attribute as the hand-written form" do
    by_helper =
      compile(
        quote do
          tigerbeetle_id :id, primary_key?: true
          tigerbeetle_id :account_id
        end
      )

    by_hand =
      compile(
        quote do
          attribute :id, AshTigerBeetle.Type.ID,
            primary_key?: true,
            allow_nil?: false,
            default: &AshTigerBeetle.ID.generate/0,
            public?: true

          attribute :account_id, AshTigerBeetle.Type.ID,
            allow_nil?: false,
            default: &AshTigerBeetle.ID.generate/0,
            public?: true
        end
      )

    for name <- [:id, :account_id] do
      assert without_metadata(attribute(by_helper, name)) ==
               without_metadata(attribute(by_hand, name))
    end
  end

  test "the options of attribute override the defaults, also in a do block" do
    resource =
      compile(
        quote do
          tigerbeetle_id :id, primary_key?: true, default: &Ash.UUIDv7.generate/0

          tigerbeetle_id :account_id do
            public? false
            writable? false
            description "The Account of the row."
          end
        end
      )

    assert attribute(resource, :id).default == (&Ash.UUIDv7.generate/0)

    account_id = attribute(resource, :account_id)
    assert account_id.public? == false
    assert account_id.writable? == false
    assert account_id.description == "The Account of the row."
    assert account_id.type == AshTigerBeetle.Type.ID
  end

  test "the name can come from a variable, as in a for loop" do
    resource =
      compile(
        quote do
          tigerbeetle_id :id, primary_key?: true

          for name <- [:check_transfer_id, :void_transfer_id] do
            tigerbeetle_id name
          end
        end
      )

    assert attribute(resource, :check_transfer_id).type == AshTigerBeetle.Type.ID
    assert attribute(resource, :void_transfer_id).type == AshTigerBeetle.Type.ID
  end

  for {option, value} <- [allow_nil?: true, type: :uuid] do
    test "#{option} is not an option of tigerbeetle_id" do
      opts = [{unquote(option), unquote(value)}, primary_key?: true]

      attributes =
        quote do
          tigerbeetle_id :id, unquote(opts)
        end

      assert_raise Spark.Error.DslError,
                   ~r/unknown options \[:#{Regex.escape(to_string(unquote(option)))}\]/,
                   fn ->
                     compile(attributes)
                   end
    end
  end

  test "the changes accept helper attributes as id sources" do
    resource =
      compile(
        quote do
          tigerbeetle_id :id, primary_key?: true
          tigerbeetle_id :account_id
          attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
        end,
        quote do
          create :open do
            accept [:amount]
            argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

            change create_accounts(
                     accounts: [[id: {:attribute, :account_id}, ledger: 1, code: 1]]
                   )

            change create_transfers(
                     transfers: [
                       [
                         id: {:attribute, :id},
                         debit_account_id: {:argument, :from_account_id},
                         credit_account_id: {:attribute, :account_id},
                         amount: {:attribute, :amount},
                         ledger: 1,
                         code: 1
                       ]
                     ]
                   )
          end
        end
      )

    assert Ash.Resource.Info.action(resource, :open)
  end
end
