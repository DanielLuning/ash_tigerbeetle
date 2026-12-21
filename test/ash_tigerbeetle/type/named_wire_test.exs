defmodule AshTigerBeetle.Type.NamedWireTest do
  # How AshJsonApi and AshGraphql show the name types: a name is a string, an integer that
  # has no name is an integer (JSON:API) or the string of the integer (GraphQL), and the
  # input takes both. Each request goes through the real router or the real schema.
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.Test.Ledger.NamedRow
  alias AshTigerBeetle.Test.Repo
  alias AshTigerBeetle.Test.{WireRouter, WireSchema}

  @u32 Bitwise.bsl(1, 32) - 1

  defp insert!(attrs), do: Ash.create!(NamedRow, attrs)

  describe "AshJsonApi" do
    defp json_api(method, path, body \\ nil) do
      conn =
        method
        |> Plug.Test.conn(path, body && Jason.encode!(body))
        |> Plug.Conn.put_req_header("content-type", "application/vnd.api+json")
        |> Plug.Conn.put_req_header("accept", "application/vnd.api+json")
        |> WireRouter.call(WireRouter.init([]))

      {conn.status, Jason.decode!(conn.resp_body)}
    end

    defp document(attributes),
      do: %{"data" => %{"type" => "named_row", "attributes" => attributes}}

    test "a read gives a name as a string and an integer with no name as a number" do
      named = insert!(%{ledger: :eur, account_code: :customer, transfer_code: :deposit})
      unnamed = insert!(%{ledger: 77, account_code: 9, transfer_code: 5})

      assert {200, %{"data" => %{"attributes" => attributes}}} =
               json_api(:get, "/named_rows/#{named.id}")

      assert %{"ledger" => "eur", "account_code" => "customer", "transfer_code" => "deposit"} =
               attributes

      assert {200, %{"data" => %{"attributes" => attributes}}} =
               json_api(:get, "/named_rows/#{unnamed.id}")

      assert %{"ledger" => 77, "account_code" => 9, "transfer_code" => 5} = attributes
    end

    test "a write takes a name, an integer and a string of an integer" do
      for {input, output, stored} <- [
            {"eur", "eur", 901},
            {77, 77, 77},
            {"77", 77, 77},
            {"902", "usd", 902},
            {903, "sek", 903},
            {3_000_000_000, 3_000_000_000, 3_000_000_000}
          ] do
        assert {201, %{"data" => %{"id" => id, "attributes" => %{"ledger" => ^output}}}} =
                 json_api(:post, "/named_rows", document(%{"ledger" => input}))

        assert %{rows: [[^stored]]} =
                 Repo.query!("SELECT ledger FROM named_rows WHERE id = $1", [
                   Ecto.UUID.dump!(id)
                 ])
      end
    end

    test "a write of a value that the type refuses is a 400 with an error on the field" do
      for value <- ["gbp", 0, -1, @u32 + 1, "4294967296"] do
        assert {400, %{"errors" => [%{"source" => %{"pointer" => pointer}} | _]}} =
                 json_api(:post, "/named_rows", document(%{"ledger" => value}))

        assert pointer == "/data/attributes/ledger"
      end

      assert Ash.count!(NamedRow) == 0
    end

    test "a patch takes a name" do
      row = insert!(%{ledger: :eur})

      assert {200, %{"data" => %{"attributes" => %{"ledger" => "usd"}}}} =
               json_api(:patch, "/named_rows/#{row.id}", %{
                 "data" => %{
                   "type" => "named_row",
                   "id" => row.id,
                   "attributes" => %{"ledger" => "usd"}
                 }
               })
    end

    test "a filter takes a name and an integer" do
      eur = insert!(%{ledger: :eur})
      unnamed = insert!(%{ledger: 77})

      assert {200, %{"data" => [%{"id" => id}]}} =
               json_api(:get, "/named_rows?filter[ledger]=eur")

      assert id == eur.id

      assert {200, %{"data" => [%{"id" => id}]}} = json_api(:get, "/named_rows?filter[ledger]=77")
      assert id == unnamed.id

      assert {200, %{"data" => [%{"id" => id}]}} =
               json_api(:get, "/named_rows?filter[ledger]=901")

      assert id == eur.id
    end

    test "the OpenAPI schema lists the names, an integer in range, and the string of an integer" do
      assert {200, %{"components" => %{"schemas" => schemas}}} = json_api(:get, "/open_api")

      assert %{"anyOf" => alternatives} =
               schemas["named_row"]["properties"]["attributes"]["properties"]["ledger"]

      assert %{"type" => "null"} in alternatives
      assert %{"type" => "string", "enum" => ["eur", "usd", "sek"]} in alternatives
      assert %{"type" => "integer", "minimum" => 1, "maximum" => @u32} in alternatives

      assert %{"type" => "string", "pattern" => "^[0-9]+$", "maxLength" => 10} in alternatives
    end
  end

  describe "AshGraphql" do
    defp graphql(document) do
      {:ok, result} = Absinthe.run(document, WireSchema)
      result
    end

    test "the fields are strings" do
      result =
        graphql("""
        { __type(name: "NamedRow") { fields { name type { name kind ofType { name } } } } }
        """)

      assert %{data: %{"__type" => %{"fields" => fields}}} = result

      for name <- ["ledger", "accountCode", "transferCode"] do
        field = Enum.find(fields, &(&1["name"] == name))
        assert field["type"]["name"] == "String"
      end
    end

    test "a read gives a name, and the string of an integer with no name" do
      insert!(%{ledger: :eur, account_code: :customer, transfer_code: :deposit})
      insert!(%{ledger: 77, account_code: 9, transfer_code: 5})

      # One query holds a name and an integer with no name. An enum type made the whole
      # query raise for the integer with no name.
      result =
        graphql("""
        { listNamedRows { results { ledger accountCode transferCode } } }
        """)

      assert %{data: %{"listNamedRows" => %{"results" => rows}}} = result
      refute Map.has_key?(result, :errors)

      assert Enum.sort_by(rows, & &1["ledger"]) == [
               %{"ledger" => "77", "accountCode" => "9", "transferCode" => "5"},
               %{"ledger" => "eur", "accountCode" => "customer", "transferCode" => "deposit"}
             ]
    end

    test "a mutation takes a name and the string of an integer" do
      for {input, output} <- [
            {"eur", "eur"},
            {"77", "77"},
            {"902", "usd"},
            {"3000000000", "3000000000"}
          ] do
        result =
          graphql("""
          mutation { createNamedRow(input: {ledger: "#{input}"}) { result { ledger } errors { message } } }
          """)

        assert %{
                 data: %{
                   "createNamedRow" => %{"result" => %{"ledger" => ^output}, "errors" => []}
                 }
               } = result
      end
    end

    test "a mutation with a value that the type refuses gives an error" do
      for value <- ["gbp", "0", "4294967296"] do
        result =
          graphql("""
          mutation { createNamedRow(input: {ledger: "#{value}"}) { result { ledger } errors { message fields } } }
          """)

        assert %{
                 data: %{
                   "createNamedRow" => %{
                     "result" => nil,
                     "errors" => [%{"fields" => ["ledger"]} | _]
                   }
                 }
               } = result
      end

      assert Ash.count!(NamedRow) == 0
    end

    test "a filter takes a name and the string of an integer" do
      insert!(%{ledger: :eur})
      insert!(%{ledger: 77})
      insert!(%{ledger: 3_000_000_000})

      for {filter, expected} <- [
            {~s({eq: "eur"}), ["eur"]},
            {~s({eq: "77"}), ["77"]},
            {~s({eq: "3000000000"}), ["3000000000"]},
            {~s({eq: "901"}), ["eur"]},
            {~s({in: ["eur", "77"]}), ["77", "eur"]}
          ] do
        result =
          graphql("""
          { listNamedRows(filter: {ledger: #{filter}}) { results { ledger } } }
          """)

        assert %{data: %{"listNamedRows" => %{"results" => rows}}} = result
        assert rows |> Enum.map(& &1["ledger"]) |> Enum.sort() == expected
      end
    end
  end
end
