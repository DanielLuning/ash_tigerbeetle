defmodule AshTigerBeetle.WireFormsTest do
  # How AshJsonApi and AshGraphql show the types of the extension: the id, the Amount, the
  # u32 and u64 fields, the Account calculation, and the generic actions that take and return
  # the typed structs. Each request goes through the real router or the real schema, on a
  # ledger above 2^31 and with values above 2^53, where a wrong wire form shows.
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.{WireNote, WireWallet}
  alias AshTigerBeetle.Test.{DigitAdapter, WireRouter, WireSchema}

  @u64_max 18_446_744_073_709_551_615
  @amount 2 ** 100 + 1
  @above_2_53 9_007_199_254_740_993

  # A ledger above 2^31 that no Account is on: GraphQL `Int` would refuse it.
  defp big_ledger do
    ledger = Enum.random(2_200_000_000..4_000_000_000)

    if :ets.insert_new(:fresh_ledgers, {ledger}) and unused_ledger?(ledger),
      do: ledger,
      else: big_ledger()
  end

  setup do
    ledger = big_ledger()
    a = account!(ledger)
    b = account!(ledger)

    wallet =
      Ash.Seed.seed!(WireWallet, %{
        id: ID.generate(),
        account_id: a,
        ledger: ledger,
        deposit: @amount
      })

    %{ledger: ledger, a: a, b: b, wallet: wallet}
  end

  defp transfer(a, b, ledger, extra \\ %{}) do
    Map.merge(
      %{
        id: ID.generate(),
        debit_account_id: a,
        credit_account_id: b,
        amount: 1,
        ledger: ledger,
        code: 1
      },
      extra
    )
  end

  # The Transfers that the extension stores, with no API in the way.
  defp send_transfers!(transfers) do
    WireWallet
    |> Ash.ActionInput.for_action(:create_transfers, %{transfers: transfers})
    |> Ash.run_action!()
  end

  describe "AshJsonApi" do
    defp json_api(method, path, body \\ nil) do
      conn =
        method
        |> Plug.Test.conn(path, body && Jason.encode!(body))
        |> Plug.Conn.put_req_header("content-type", "application/vnd.api+json")
        |> Plug.Conn.put_req_header("accept", "application/vnd.api+json")
        |> WireRouter.call(WireRouter.init([]))

      {conn.status, conn.resp_body}
    end

    test "a read: an id is a string, an Amount and the u64 fields are exact JSON numbers", ctx do
      [%{status: :created}] =
        send_transfers!([
          transfer(ctx.a, ctx.b, ctx.ledger, %{amount: @above_2_53, user_data_64: @u64_max})
        ])

      account_timestamp = lookup(:account, ctx.a).timestamp
      assert account_timestamp > @above_2_53

      assert {200, body} =
               json_api(
                 :get,
                 "/wire_wallets/#{ctx.wallet.id}?fields[wire_wallet]=deposit,deposit_text,account"
               )

      # The body is not decoded: a decoded number is an Elixir integer, which is always exact.
      assert body =~ ~s("deposit":#{@amount},)
      assert body =~ ~s("deposit_text":"#{@amount}")
      assert body =~ ~s("debits_posted":#{@above_2_53},)
      assert body =~ ~s("timestamp":#{account_timestamp},)
      assert body =~ ~s("ledger":#{ctx.ledger},)
      assert body =~ ~s("id":"#{ctx.a}")
    end

    test "a write takes a number or a string of digits for each u32, u64 and Amount field", ctx do
      numbers = transfer(ctx.a, ctx.b, ctx.ledger, %{amount: @above_2_53, user_data_64: @u64_max})

      strings =
        transfer(ctx.b, ctx.a, ctx.ledger, %{
          amount: Integer.to_string(@amount),
          user_data_64: Integer.to_string(@u64_max),
          user_data_32: "4294967295",
          ledger: Integer.to_string(ctx.ledger)
        })

      assert {201, body} =
               json_api(:post, "/wire_wallets/create_transfers", %{
                 "data" => %{"transfers" => [numbers, strings]}
               })

      assert [%{"status" => "created"}, %{"status" => "created"}] = Jason.decode!(body)

      assert %{amount: @above_2_53, user_data_64: @u64_max} = lookup(:transfer, numbers.id)

      assert %{amount: @amount, user_data_64: @u64_max, user_data_32: 4_294_967_295} =
               lookup(:transfer, strings.id)
    end

    test "a write of an Amount attribute takes a number or a string of digits", ctx do
      for deposit <- [@amount, Integer.to_string(@amount)] do
        document = %{
          "data" => %{
            "type" => "wire_wallet",
            "attributes" => %{"account_id" => ctx.a, "ledger" => ctx.ledger, "deposit" => deposit}
          }
        }

        assert {201, body} = json_api(:post, "/wire_wallets", document)

        # The answer gives the Amount as a number.
        assert body =~ ~s("deposit":#{@amount},)
        assert %{"data" => %{"id" => id}} = Jason.decode!(body)
        assert Ash.get!(WireWallet, id).deposit == @amount
      end

      # A string with a sign or a fraction is not an Amount.
      for deposit <- ["-1", "1.5", "1e3", "abc"] do
        document = %{
          "data" => %{
            "type" => "wire_wallet",
            "attributes" => %{"account_id" => ctx.a, "ledger" => ctx.ledger, "deposit" => deposit}
          }
        }

        assert {400, _} = json_api(:post, "/wire_wallets", document), deposit
      end
    end

    test "a refused event shows its id and status, and no timestamp", ctx do
      stored = transfer(ctx.a, ctx.b, ctx.ledger)
      refused = transfer(ctx.a, ID.generate(), ctx.ledger)

      assert {201, body} =
               json_api(:post, "/wire_wallets/create_transfers", %{
                 "data" => %{"transfers" => [stored, refused]}
               })

      assert [
               %{"id" => stored_id, "status" => "created", "timestamp" => timestamp},
               %{"id" => refused_id, "status" => "credit_account_not_found"} = refusal
             ] = Jason.decode!(body)

      assert {stored_id, refused_id} == {stored.id, refused.id}
      assert is_integer(timestamp) and timestamp > @above_2_53
      assert body =~ ~s("timestamp":#{timestamp})
      refute Map.has_key?(refusal, "timestamp")
    end

    test "the balances of an Account: exact numbers, and a timestamp above 2^53", ctx do
      history = account!(ctx.ledger, %TigerBeetlex.AccountFlags{history: true})

      [%{status: :created}] =
        send_transfers!([transfer(history, ctx.b, ctx.ledger, %{amount: @above_2_53})])

      assert {201, body} =
               json_api(:post, "/wire_wallets/get_account_balances", %{
                 "data" => %{
                   "account_id" => history,
                   "limit" => 10,
                   "flags" => ["debits", "credits"]
                 }
               })

      assert [%{"debits_posted" => @above_2_53, "timestamp" => timestamp}] = Jason.decode!(body)
      assert timestamp > @above_2_53
      assert body =~ ~s("debits_posted":#{@above_2_53},)
      assert body =~ ~s("timestamp":#{timestamp}})
    end

    test "create_accounts: a refused Account has an id and a status, and no timestamp", ctx do
      stored = %{
        id: ID.generate(),
        ledger: ctx.ledger,
        code: 1,
        user_data_64: Integer.to_string(@u64_max)
      }

      refused = %{
        id: ID.generate(),
        ledger: Integer.to_string(ctx.ledger),
        code: 1,
        flags: ["linked"]
      }

      assert {201, body} =
               json_api(:post, "/wire_wallets/create_accounts", %{
                 "data" => %{"accounts" => [stored, refused]}
               })

      assert [
               %{"id" => stored_id, "status" => "created", "timestamp" => timestamp},
               %{"id" => refused_id, "status" => "linked_event_chain_open"} = refusal
             ] = Jason.decode!(body)

      assert {stored_id, refused_id} == {stored.id, refused.id}
      assert body =~ ~s("timestamp":#{timestamp})
      refute Map.has_key?(refusal, "timestamp")
      assert %{user_data_64: @u64_max} = lookup(:account, stored.id)
    end

    test "lookup_transfers: a missing id is null in the list", ctx do
      transfer = transfer(ctx.a, ctx.b, ctx.ledger, %{amount: @above_2_53})
      [%{status: :created}] = send_transfers!([transfer])

      assert {201, body} =
               json_api(:post, "/wire_wallets/lookup_transfers", %{
                 "data" => %{"ids" => [transfer.id, ID.generate()]}
               })

      assert [%{"id" => id, "amount" => @above_2_53}, nil] = Jason.decode!(body)
      assert id == transfer.id
      assert body =~ ~s("amount":#{@above_2_53},)
    end

    test "a read argument takes a string, and a page starts at the last timestamp + 1", ctx do
      [%{status: :created}, %{status: :created}] =
        send_transfers!([transfer(ctx.a, ctx.b, ctx.ledger), transfer(ctx.b, ctx.a, ctx.ledger)])

      query = fn timestamp_min ->
        assert {201, body} =
                 json_api(:post, "/wire_wallets/query_transfers", %{
                   "data" => %{
                     "ledger" => Integer.to_string(ctx.ledger),
                     "limit" => 1,
                     "timestamp_min" => timestamp_min
                   }
                 })

        assert [%{"timestamp" => timestamp}] = Jason.decode!(body)
        assert body =~ ~s("timestamp":#{timestamp})
        timestamp
      end

      first = query.("1")
      second = query.(Integer.to_string(first + 1))
      assert second > first
    end

    test "the OpenAPI document: a write takes a number or a string, a read gives a number",
         _ctx do
      assert {200, body} = json_api(:get, "/open_api")

      post =
        body |> Jason.decode!() |> get_in(["paths", "/wire_wallets/create_transfers", "post"])

      request =
        get_in(post, [
          "requestBody",
          "content",
          "application/vnd.api+json",
          "schema",
          "properties",
          "data",
          "properties",
          "transfers",
          "items",
          "properties"
        ])

      assert [
               %{"minimum" => 0, "type" => "integer"},
               %{"pattern" => "^[0-9]+$", "maxLength" => 39}
             ] =
               Enum.map(request["amount"]["anyOf"], &Map.drop(&1, ["description"]))

      assert %{"type" => "string", "pattern" => "^[0-9a-fA-F]{8}-" <> _} =
               request["id"] |> Map.take(["type", "pattern"])

      for field <- ["ledger", "user_data_32", "timeout"] do
        assert Enum.any?(
                 request[field]["anyOf"],
                 &match?(%{"type" => "integer", "maximum" => 4_294_967_295}, &1)
               ),
               field

        assert Enum.any?(
                 request[field]["anyOf"],
                 &match?(%{"pattern" => "^[0-9]+$", "maxLength" => 10}, &1)
               ),
               field
      end

      for field <- ["timestamp", "user_data_64"] do
        assert Enum.any?(
                 request[field]["anyOf"],
                 &match?(%{"type" => "integer", "minimum" => 0}, &1)
               ),
               field

        assert Enum.any?(
                 request[field]["anyOf"],
                 &match?(%{"pattern" => "^[0-9]+$", "maxLength" => 20}, &1)
               ),
               field
      end

      response =
        get_in(post, [
          "responses",
          "201",
          "content",
          "application/vnd.api+json",
          "schema",
          "items"
        ])

      # A refused event is in the same list: its status is a string of any value, and it has
      # no timestamp.
      assert response["required"] == ["id", "status"]
      assert response["properties"]["status"] == %{"type" => "string"}

      assert %{"anyOf" => [%{"type" => "integer", "minimum" => 0}, %{"type" => "null"}]} =
               Map.take(response["properties"]["timestamp"], ["anyOf"])
    end
  end

  describe "AshGraphql" do
    defp gql(query, variables \\ %{}, opts \\ []) do
      {:ok, result} = Absinthe.run(query, WireSchema, [variables: variables] ++ opts)
      result
    end

    # The type of each field of a GraphQL type, as text: `String`, `ID!`, `[String!]`.
    defp field_types(type_name, kind \\ "fields") do
      %{data: %{"__type" => %{^kind => fields}}} =
        gql("""
        { __type(name: "#{type_name}") { #{kind} { name type { ...T ofType { ...T ofType { ...T } } } } } }
        fragment T on __Type { kind name }
        """)

      Map.new(fields, fn %{"name" => name, "type" => type} -> {name, show(type)} end)
    end

    defp show(%{"kind" => "NON_NULL", "ofType" => type}), do: show(type) <> "!"
    defp show(%{"kind" => "LIST", "ofType" => type}), do: "[" <> show(type) <> "]"
    defp show(%{"name" => name}), do: name

    @create_transfers """
    mutation($transfers: [TigerBeetleTransferInput!]!) {
      createTransfers(input: {transfers: $transfers}) { id status timestamp }
    }
    """

    test "the types of the structs: a u32, a u64 and an Amount are strings, an id is an ID" do
      account = field_types("TigerBeetleAccount")

      for field <-
            ~w(ledger userData32 userData64 timestamp debitsPending debitsPosted creditsPending creditsPosted) do
        assert account[field] == "String", field
      end

      assert account["id"] == "ID!"
      assert account["userData128"] == "ID"
      assert account["code"] == "Int"

      transfer = field_types("TigerBeetleTransfer")
      assert %{"amount" => "String!", "timeout" => "String", "debitAccountId" => "ID"} = transfer

      input = field_types("TigerBeetleTransferInput", "inputFields")

      assert %{
               "amount" => "String!",
               "ledger" => "String",
               "userData64" => "String",
               "id" => "ID!"
             } = input

      # A refused event has no timestamp, so the field allows null in the type of a result.
      result = field_types("TigerBeetleCreateTransferResult")
      assert %{"id" => "ID!", "status" => "String!", "timestamp" => "String"} = result
      assert %{"timestamp" => "String"} = field_types("TigerBeetleCreateAccountResult")
    end

    test "a mutation takes strings and shows a stored and a refused event in one list", ctx do
      stored =
        transfer(ctx.a, ctx.b, ctx.ledger, %{
          amount: Integer.to_string(@above_2_53),
          ledger: Integer.to_string(ctx.ledger)
        })

      refused =
        transfer(ctx.a, ID.generate(), ctx.ledger, %{
          amount: "1",
          ledger: Integer.to_string(ctx.ledger)
        })

      stored =
        camelize(stored, %{
          debit_account_id: "debitAccountId",
          credit_account_id: "creditAccountId"
        })

      refused =
        camelize(refused, %{
          debit_account_id: "debitAccountId",
          credit_account_id: "creditAccountId"
        })

      assert %{data: %{"createTransfers" => [created, refusal]}} =
               gql(@create_transfers, %{"transfers" => [stored, refused]})

      assert %{"id" => id, "status" => "created", "timestamp" => timestamp} = created
      assert id == stored["id"]
      assert is_binary(timestamp) and String.to_integer(timestamp) > @above_2_53
      assert %{"status" => "credit_account_not_found", "timestamp" => nil} = refusal
      assert lookup(:transfer, id).amount == @above_2_53
    end

    defp camelize(map, names) do
      Map.new(map, fn {key, value} -> {Map.get(names, key, to_string(key)), value} end)
    end

    test "create_accounts: strings in, a refused Account with a null timestamp", ctx do
      accounts = [
        %{"id" => ID.generate(), "ledger" => Integer.to_string(ctx.ledger), "code" => 1},
        %{
          "id" => ID.generate(),
          "ledger" => Integer.to_string(ctx.ledger),
          "code" => 1,
          "flags" => ["linked"]
        }
      ]

      assert %{data: %{"createAccounts" => [created, refusal]}} =
               gql(
                 """
                 mutation($accounts: [TigerBeetleAccountInput!]!) {
                   createAccounts(input: {accounts: $accounts}) { id status timestamp }
                 }
                 """,
                 %{"accounts" => accounts}
               )

      assert %{"status" => "created", "timestamp" => timestamp} = created
      assert String.to_integer(timestamp) > @above_2_53
      assert %{"status" => "linked_event_chain_open", "timestamp" => nil} = refusal
      assert lookup(:account, hd(accounts)["id"]).ledger == ctx.ledger
    end

    test "the balances of an Account: strings, and the type of the answer", ctx do
      history = account!(ctx.ledger, %TigerBeetlex.AccountFlags{history: true})

      [%{status: :created}] =
        send_transfers!([transfer(history, ctx.b, ctx.ledger, %{amount: @above_2_53})])

      balance = field_types("TigerBeetleAccountBalance")

      for field <- ~w(debitsPending debitsPosted creditsPending creditsPosted timestamp) do
        assert balance[field] == "String!", field
      end

      assert %{
               data: %{
                 "getAccountBalances" => [%{"debitsPosted" => debits, "timestamp" => timestamp}]
               }
             } =
               gql(
                 """
                 query($id: ID!) {
                   getAccountBalances(accountId: $id, limit: 10, flags: ["debits", "credits"]) {
                     debitsPosted timestamp
                   }
                 }
                 """,
                 %{"id" => history}
               )

      assert debits == Integer.to_string(@above_2_53)
      assert String.to_integer(timestamp) > @above_2_53
    end

    test "lookup_transfers: a missing id is null in the list", ctx do
      transfer = transfer(ctx.a, ctx.b, ctx.ledger, %{amount: @above_2_53})
      [%{status: :created}] = send_transfers!([transfer])

      assert %{data: %{"lookupTransfers" => [%{"id" => id, "amount" => amount}, nil]}} =
               gql("query($ids: [ID!]!) { lookupTransfers(ids: $ids) { id amount } }", %{
                 "ids" => [transfer.id, ID.generate()]
               })

      assert id == transfer.id
      assert amount == Integer.to_string(@above_2_53)
    end

    test "an Account on two resources is one GraphQL type with exact strings", ctx do
      [%{status: :created}] =
        send_transfers!([transfer(ctx.a, ctx.b, ctx.ledger, %{amount: @above_2_53})])

      timestamp = lookup(:account, ctx.a).timestamp

      assert %{
               data: %{
                 "listWireWallets" => %{
                   "results" => [
                     %{"deposit" => deposit, "depositText" => deposit_text, "account" => account}
                   ]
                 }
               }
             } =
               gql(
                 "{ listWireWallets { results { deposit depositText account { id ledger timestamp debitsPosted } } } }"
               )

      assert deposit == Integer.to_string(@amount)
      assert deposit_text == Integer.to_string(@amount)

      assert account == %{
               "id" => ctx.a,
               "ledger" => Integer.to_string(ctx.ledger),
               "timestamp" => Integer.to_string(timestamp),
               "debitsPosted" => Integer.to_string(@above_2_53)
             }

      # A second resource, with the same Account calculation, on the same table: the schema
      # has one type for the Account, and both resources give it.
      note =
        Ash.Seed.seed!(WireNote, %{
          id: ID.generate(),
          account_id: ctx.a,
          ledger: ctx.ledger,
          deposit: 1
        })

      assert %{data: %{"listWireNotes" => %{"results" => notes}}} =
               gql("{ listWireNotes { results { id account { id } } } }")

      assert Enum.sort(Enum.map(notes, &{&1["id"], &1["account"]["id"]})) ==
               Enum.sort([{ctx.wallet.id, ctx.a}, {note.id, ctx.a}])
    end

    test "the fields user_data_32, user_data_64 and user_data_128 need the adapter of the guide",
         ctx do
      user_data = %{"id" => ID.generate(), "debitAccountId" => ctx.a, "creditAccountId" => ctx.b}

      user_data =
        Map.merge(user_data, %{
          "amount" => "1",
          "ledger" => Integer.to_string(ctx.ledger),
          "code" => 1
        })

      # Absinthe issue 601: the schema lists `userData64`, and the default adapter does not
      # take that name, as a field of an input or of a result. The snake case name works.
      refused = gql(@create_transfers, %{"transfers" => [Map.put(user_data, "userData64", "5")]})
      assert [%{message: message}] = refused.errors
      assert message =~ ~s(In field "userData64": Unknown field)

      assert [%{message: message}] =
               gql("{ listWireWallets { results { account { userData64 } } } }").errors

      assert message =~ ~s(Cannot query field "userData64")

      assert %{
               data: %{
                 "listWireWallets" => %{"results" => [%{"account" => %{"user_data_64" => "0"}}]}
               }
             } =
               gql("{ listWireWallets { results { account { user_data_64 } } } }")

      # With the adapter, the names of the schema work, in an input, in a result and in an
      # argument that `argument_names` renames.
      unsigned = Integer.to_string(@u64_max)
      link = ID.generate()

      with_user_data =
        Map.merge(user_data, %{
          "userData64" => unsigned,
          "userData32" => "7",
          "userData128" => link
        })

      assert %{data: %{"createTransfers" => [%{"status" => "created"}]}} =
               gql(
                 @create_transfers,
                 %{"transfers" => [with_user_data]},
                 adapter: DigitAdapter
               )

      # All three names, as a field of a result.
      assert %{
               data: %{
                 "queryTransfers" => [
                   %{"userData32" => "7", "userData64" => ^unsigned, "userData128" => ^link}
                 ]
               }
             } =
               gql(
                 """
                 query($ledger: String!, $userData128: ID!) {
                   queryTransfers(ledger: $ledger, limit: 10, userData128: $userData128) {
                     userData32 userData64 userData128
                   }
                 }
                 """,
                 %{"ledger" => Integer.to_string(ctx.ledger), "userData128" => link},
                 adapter: DigitAdapter
               )

      assert %{
               data: %{
                 "listWireWallets" => %{"results" => [%{"account" => %{"userData64" => "0"}}]}
               }
             } =
               gql("{ listWireWallets { results { account { userData64 } } } }", %{},
                 adapter: DigitAdapter
               )

      assert %{data: %{"queryTransfers" => [%{"userData64" => ^unsigned, "id" => id}]}} =
               gql(
                 """
                 query($ledger: String!, $userData64: String!) {
                   queryTransfers(ledger: $ledger, limit: 10, userData64: $userData64) { id userData64 }
                 }
                 """,
                 %{"ledger" => Integer.to_string(ctx.ledger), "userData64" => unsigned},
                 adapter: DigitAdapter
               )

      assert id == user_data["id"]
    end

    test "a page starts at the last timestamp + 1, as a string", ctx do
      [%{status: :created}, %{status: :created}] =
        send_transfers!([transfer(ctx.a, ctx.b, ctx.ledger), transfer(ctx.b, ctx.a, ctx.ledger)])

      query = """
      query($ledger: String!, $timestampMin: String!) {
        queryTransfers(ledger: $ledger, limit: 1, timestampMin: $timestampMin) { id timestamp }
      }
      """

      page = fn timestamp_min ->
        assert %{data: %{"queryTransfers" => [%{"timestamp" => timestamp}]}} =
                 gql(query, %{
                   "ledger" => Integer.to_string(ctx.ledger),
                   "timestampMin" => timestamp_min
                 })

        String.to_integer(timestamp)
      end

      first = page.("1")
      assert first > @above_2_53
      assert page.(Integer.to_string(first + 1)) > first
    end

    test "a value out of range is an error of the field, not a crash", ctx do
      too_large = transfer(ctx.a, ctx.b, ctx.ledger, %{ledger: "4294967296"})

      assert %{errors: [_ | _]} =
               gql(@create_transfers, %{
                 "transfers" => [
                   camelize(too_large, %{
                     debit_account_id: "debitAccountId",
                     credit_account_id: "creditAccountId"
                   })
                 ]
               })
    end
  end
end
