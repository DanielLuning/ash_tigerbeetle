defmodule AshTigerBeetle.ErrorProtocolsTest do
  # How AshJsonApi, AshGraphql and an AshPhoenix form show the errors of the extension. Each
  # request goes through the real router, the real schema or a real form, so an error that
  # does not encode, or that lacks a protocol, shows as "something went wrong".
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.{WireCheck, WirePayment, WireWallet}
  alias AshTigerBeetle.Test.{WireRouter, WireSchema}

  setup do
    ledger = fresh_ledger()
    %{ledger: ledger, a: account!(ledger), b: account!(ledger)}
  end

  # A linked chain of two Transfers whose second debit Account does not exist.
  defp linked_input(ctx) do
    %{
      account_id: ID.generate(),
      ledger: ctx.ledger,
      deposit: 1,
      debit_account_id: ctx.a,
      credit_account_id: ctx.b,
      second_id: ID.generate(),
      second_debit_account_id: ID.generate()
    }
  end

  # A list argument with one Transfer whose debit Account does not exist.
  defp many_input(ctx) do
    %{
      account_id: ID.generate(),
      ledger: ctx.ledger,
      deposit: 1,
      transfers: [
        %{
          id: ID.generate(),
          debit_account_id: ID.generate(),
          credit_account_id: ctx.b,
          amount: 1,
          ledger: ctx.ledger,
          code: 1
        }
      ]
    }
  end

  # The input of a payment whose debit Account does not exist.
  defp missing_debit(ctx, extra \\ %{}) do
    Map.merge(
      %{
        account_id: ID.generate(),
        ledger: ctx.ledger,
        deposit: 1,
        debit_account_id: ID.generate(),
        credit_account_id: ctx.b
      },
      extra
    )
  end

  describe "AshJsonApi" do
    defp post(path, attributes) do
      body = %{data: %{type: "wire_payment", attributes: attributes}}
      request(:post, path, body)
    end

    defp request(method, path, body \\ nil) do
      conn =
        method
        |> Plug.Test.conn(path, body && Jason.encode!(body))
        |> Plug.Conn.put_req_header("content-type", "application/vnd.api+json")
        |> Plug.Conn.put_req_header("accept", "application/vnd.api+json")
        |> WireRouter.call(WireRouter.init([]))

      {conn.status, Jason.decode!(conn.resp_body)}
    end

    test "a refused event: the status as code, the input as pointer, the event in meta", ctx do
      input = missing_debit(ctx)
      assert {400, %{"errors" => [error]}} = post("/wire_payments", input)

      assert %{
               "code" => "debit_account_not_found",
               "status" => "400",
               "title" => "CreateTransfer",
               "detail" => "create_transfers[0]: debit_account_not_found",
               "source" => %{"pointer" => "/data/attributes/debit_account_id"},
               "meta" => %{
                 "status" => "debit_account_not_found",
                 "index" => 0,
                 "operation" => "create_transfers",
                 "id" => id,
                 "chain" => nil
               }
             } = error

      assert {:ok, ^id} = Ash.Type.cast_input(AshTigerBeetle.Type.ID, id)
    end

    test "a failed linked chain: one error on the cause, the chain in meta", ctx do
      assert {400, %{"errors" => [error]}} = post("/wire_payments/pay_linked", linked_input(ctx))

      assert %{
               "code" => "debit_account_not_found",
               "detail" => "create_transfers[1] (chain 0..1): debit_account_not_found",
               "source" => %{"pointer" => "/data/attributes/second_debit_account_id"},
               "meta" => %{"index" => 1, "chain" => [0, 1]}
             } = error
    end

    test "a list argument: the pointer names the element and the struct field", ctx do
      assert {400, %{"errors" => [error]}} = post("/wire_payments/pay_many", many_input(ctx))

      assert %{
               "code" => "debit_account_not_found",
               "source" => %{"pointer" => "/data/attributes/transfers/0/debit_account_id"},
               "meta" => %{"index" => 0}
             } = error
    end

    test "a status with two inputs gives two error objects", ctx do
      input = missing_debit(ctx, %{debit_account_id: ctx.a, credit_account_id: ctx.a})
      assert {400, %{"errors" => errors}} = post("/wire_payments", input)

      assert [
               %{"code" => "accounts_must_be_different", "source" => %{"pointer" => debit}},
               %{"code" => "accounts_must_be_different", "source" => %{"pointer" => credit}}
             ] = errors

      assert {debit, credit} ==
               {"/data/attributes/debit_account_id", "/data/attributes/credit_account_id"}
    end

    test "an attribute of the record as pointer", ctx do
      input = missing_debit(ctx, %{ledger: 0, debit_account_id: ctx.a})
      assert {400, %{"errors" => [error]}} = post("/wire_payments", input)

      assert %{
               "code" => "ledger_must_not_be_zero",
               "source" => %{"pointer" => "/data/attributes/ledger"}
             } = error
    end

    test "a status that names no input gives one error object with no pointer", ctx do
      input = missing_debit(ctx, %{debit_account_id: ctx.a})
      assert {400, %{"errors" => [error]}} = post("/wire_payments/pay_code_zero", input)
      assert %{"code" => "code_must_not_be_zero"} = error
      refute Map.has_key?(error, "source")
    end

    test "the tenant check: 403, a fixed text, not the reason of the application", ctx do
      input = missing_debit(ctx, %{ledger: WireCheck.refused_ledger()})
      assert {403, %{"errors" => [error]}} = post("/wire_payments", input)

      assert %{
               "code" => "tenant_check",
               "title" => "TenantCheck",
               "detail" => "the tenant check refused the call"
             } = error
    end

    test "the tenant check with a reason that is not a string: the same fixed text", ctx do
      input = missing_debit(ctx, %{ledger: WireCheck.refused_ledger() + 1})
      assert {403, %{"errors" => [error]}} = post("/wire_payments", input)
      assert %{"code" => "tenant_check", "detail" => detail} = error
      assert detail == "the tenant check refused the call"
    end

    test "a failed request: 500, the operation, no reason and no results" do
      assert {500, %{"errors" => [error]}} =
               request(:post, "/wire_payments/fail_request", %{data: %{}})

      assert %{
               "code" => "tigerbeetle_request_failed",
               "detail" => detail,
               "meta" => meta
             } = error

      assert meta == %{"operation" => "create_transfers"}
      assert detail =~ "A retry with the same ids is safe"
      refute detail =~ "client_evicted"
    end

    test "a missing Account on a read: the code, the attribute, the id", ctx do
      missing = ID.generate()

      Ash.Seed.seed!(WireWallet, %{
        id: ID.generate(),
        account_id: missing,
        ledger: ctx.ledger,
        deposit: 1
      })

      path = "/wire_wallets?filter[ledger]=#{ctx.ledger}&fields[wire_wallet]=account"
      assert {400, %{"errors" => [error]}} = request(:get, path)

      assert %{
               "code" => "account_not_found",
               "title" => "AccountNotFound",
               "meta" => %{"account_id" => ^missing}
             } = error
    end
  end

  describe "AshGraphql" do
    defp gql(query, variables) do
      {:ok, result} = Absinthe.run(query, WireSchema, variables: variables)
      result
    end

    @pay """
    mutation($input: PayWirePaymentInput!) {
      payWirePayment(input: $input) {
        result { id }
        errors { code message fields vars }
      }
    }
    """

    defp graphql_input(input) do
      input
      |> Map.new(fn {key, value} -> {camel(key), value} end)
      |> Map.update!("deposit", &to_string/1)
    end

    defp camel(key), do: key |> Atom.to_string() |> Macro.camelize() |> lower_first()

    defp lower_first(<<first::binary-size(1), rest::binary>>),
      do: String.downcase(first) <> rest

    test "a refused event: the status as code, the input as field, the event in vars", ctx do
      input = graphql_input(missing_debit(ctx))

      assert %{data: %{"payWirePayment" => %{"result" => nil, "errors" => [error]}}} =
               gql(@pay, %{"input" => input})

      assert %{
               "code" => "debit_account_not_found",
               "message" => "create_transfers[0]: debit_account_not_found",
               "fields" => ["debit_account_id"],
               "vars" => vars
             } = error

      # AshGraphql gives the field by its Ash name, as for its own errors.
      assert %{
               status: "debit_account_not_found",
               index: 0,
               operation: "create_transfers",
               chain: nil,
               id: id
             } = vars

      assert {:ok, ^id} = Ash.Type.cast_input(AshTigerBeetle.Type.ID, id)
    end

    test "a failed linked chain: the chain in vars", ctx do
      query = """
      mutation($input: PayWirePaymentLinkedInput!) {
        payWirePaymentLinked(input: $input) { errors { code fields vars } }
      }
      """

      assert %{data: %{"payWirePaymentLinked" => %{"errors" => [error]}}} =
               gql(query, %{"input" => graphql_input(linked_input(ctx))})

      assert %{
               "code" => "debit_account_not_found",
               "fields" => ["second_debit_account_id"],
               "vars" => %{index: 1, chain: [0, 1]}
             } = error
    end

    test "a list argument: the struct field, the path to the element", ctx do
      query = """
      mutation($input: PayWirePaymentManyInput!) {
        payWirePaymentMany(input: $input) { errors { code fields path } }
      }
      """

      input =
        ctx
        |> many_input()
        |> graphql_input()
        |> Map.update!("transfers", fn transfers ->
          Enum.map(transfers, fn transfer ->
            transfer
            |> Map.new(fn {key, value} -> {camel(key), value} end)
            |> Map.update!("amount", &to_string/1)
            |> Map.update!("ledger", &to_string/1)
          end)
        end)

      assert %{data: %{"payWirePaymentMany" => %{"errors" => [error]}}} =
               gql(query, %{"input" => input})

      assert %{"code" => "debit_account_not_found", "fields" => ["debit_account_id"]} = error
      assert error["path"] == ["input", "transfers", "0", "debitAccountId"]
    end

    test "the tenant check: a fixed text", ctx do
      input = graphql_input(missing_debit(ctx, %{ledger: WireCheck.refused_ledger()}))

      assert %{data: %{"payWirePayment" => %{"errors" => [error]}}} =
               gql(@pay, %{"input" => input})

      assert %{"code" => "tenant_check", "message" => "the tenant check refused the call"} =
               error
    end

    # AshGraphql unwraps only the Invalid and the Forbidden class (AshJsonApi unwraps every
    # class), so it never asks a framework error for its protocol: a failed request stays
    # "something went wrong". When AshGraphql unwraps the Framework class, this test fails,
    # and the implementation below shows.
    @tag capture_log: true
    test "a failed request: AshGraphql does not reach the error, the client gets no reason" do
      assert %{errors: [%{message: message}]} = gql("mutation { failRequest }", %{})
      assert message =~ "Something went wrong"
      refute message =~ "client_evicted"
    end

    test "a failed request: the implementation gives the code and the operation, no reason" do
      error =
        Error.Client.exception(operation: :create_transfers, reason: :client_evicted, events: 1)

      assert %{code: "tigerbeetle_request_failed", message: message, vars: vars} =
               AshGraphql.Error.to_error(error)

      assert vars == %{operation: "create_transfers"}
      refute message =~ "client_evicted"
    end
  end

  describe "AshPhoenix" do
    defp submit(action, params) do
      WirePayment
      |> AshPhoenix.Form.for_create(action)
      |> AshPhoenix.Form.submit(params: params)
    end

    defp params(input), do: Map.new(input, fn {key, value} -> {to_string(key), value} end)

    test "a refused event is an error on its input", ctx do
      assert {:error, form} = submit(:pay, params(missing_debit(ctx)))

      assert AshPhoenix.Form.errors(form) == [
               debit_account_id: "create_transfers[0]: debit_account_not_found"
             ]
    end

    test "a status with two inputs is an error on each", ctx do
      input = missing_debit(ctx, %{debit_account_id: ctx.a, credit_account_id: ctx.a})
      assert {:error, form} = submit(:pay, params(input))

      assert Keyword.keys(AshPhoenix.Form.errors(form)) == [
               :debit_account_id,
               :credit_account_id
             ]
    end

    test "a status that names no input is an error on the form", ctx do
      input = missing_debit(ctx, %{debit_account_id: ctx.a})
      assert {:error, form} = submit(:pay_code_zero, params(input))
      assert AshPhoenix.Form.errors(form) == [_form: "create_transfers[0]: code_must_not_be_zero"]
    end

    test "a failed linked chain: an error on the input of the cause, the chain in vars", ctx do
      assert {:error, form} = submit(:pay_linked, params(linked_input(ctx)))

      assert [second_debit_account_id: {message, vars}] =
               AshPhoenix.Form.errors(form, format: :raw)

      assert message == "create_transfers[1] (chain 0..1): debit_account_not_found"
      assert vars[:chain] == "0..1"

      assert AshPhoenix.Form.errors(form) == [second_debit_account_id: message]
    end

    # AshPhoenix keeps an error with a path only for a nested form at that path, and it
    # builds no nested form for a list of typed structs (`auto?: true` finds none). It filters
    # by path before it asks the protocol, so the form does not show the error. When AshPhoenix
    # shows it, this test fails, and the guide can say so.
    test "a list argument: the form does not show the error of an element", ctx do
      input = many_input(ctx)

      params =
        input
        |> params()
        |> Map.put("transfers", Enum.map(input.transfers, &params/1))

      form = AshPhoenix.Form.for_create(WirePayment, :pay_many, forms: [auto?: true])
      assert form.form_keys == []

      assert {:error, form} = AshPhoenix.Form.submit(form, params: params)
      assert AshPhoenix.Form.errors(form, for_path: :all) == %{}

      assert [%Error.CreateTransfer{path: [:transfers, 0], fields: [:debit_account_id]}] =
               AshPhoenix.Form.raw_errors(form)
    end

    test "the tenant check is an error on the form", ctx do
      input = missing_debit(ctx, %{ledger: WireCheck.refused_ledger()})
      assert {:error, form} = submit(:pay, params(input))
      assert AshPhoenix.Form.errors(form) == [_form: "the tenant check refused the call"]
    end

    test "the vars of a refused event are a keyword list for a translation", ctx do
      assert {:error, form} = submit(:pay, params(missing_debit(ctx)))

      assert [debit_account_id: {_message, vars}] =
               AshPhoenix.Form.errors(form, format: :raw)

      assert vars[:status] == "debit_account_not_found"
      assert vars[:operation] == "create_transfers"
    end
  end

  test "BulkNotSupported and DatedWrite implement none of the three protocols" do
    change = AshTigerBeetle.Changes.CreateTransfers

    for error <- [
          Error.BulkNotSupported.exception(change: change),
          Error.DatedWrite.exception(change: change, as_of: ~U[2020-01-01 00:00:00Z])
        ] do
      refute AshJsonApi.ToJsonApiError.impl_for(error)
      refute AshGraphql.Error.impl_for(error)
      refute AshPhoenix.FormData.Error.impl_for(error)
    end
  end
end
