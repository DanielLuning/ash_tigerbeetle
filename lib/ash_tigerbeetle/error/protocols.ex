defmodule AshTigerBeetle.Error.Protocols do
  @moduledoc false
  # What a client of AshJsonApi or AshGraphql, and a form of AshPhoenix, sees of the
  # extension's errors. Each package shows an error only when the error implements its
  # protocol: AshJsonApi and AshGraphql show every other error as "something went wrong" with
  # an error id, and an AshPhoenix form drops it. The implementations at the end of this file
  # exist only when the application has the package (each one is an optional dependency).
  #
  # The code of an error is stable, and a client can match it: the TigerBeetle status for a
  # refused event, else a fixed name. The application translates the code, not the message
  # (the guide "Translating status messages with Gettext").
  #
  # Two errors keep the server's details from the client: Error.Client gives no reason and no
  # results (internals of the server, and the client can do nothing with them), and
  # Error.TenantCheck gives no reason and no resource module. Error.BulkNotSupported and
  # Error.DatedWrite have no implementation: each is a fault of the application's code, which
  # a client cannot correct, so it stays "something went wrong".

  alias AshTigerBeetle.Error

  @modules [
    Error.CreateTransfer,
    Error.CreateAccount,
    Error.AccountNotFound,
    Error.TenantCheck,
    Error.Client
  ]

  @doc false
  def modules, do: @modules

  @doc false
  def code(%Error.CreateTransfer{status: status}), do: Atom.to_string(status)
  def code(%Error.CreateAccount{status: status}), do: Atom.to_string(status)
  def code(%Error.AccountNotFound{}), do: "account_not_found"
  def code(%Error.TenantCheck{}), do: "tenant_check"
  def code(%Error.Client{}), do: "tigerbeetle_request_failed"

  @doc false
  def title(%module{}), do: module |> Module.split() |> List.last()

  @doc false
  # A fixed text: the reason is written by the author of the check, often for a log, and it
  # can name the ledgers of another tenant (a read checks the records that TigerBeetle
  # returned). The reason stays in the error, for the logs of the server.
  def message(%Error.TenantCheck{}), do: "the tenant check refused the call"

  def message(%Error.Client{}),
    do:
      "the TigerBeetle request failed. A retry with the same ids is safe: TigerBeetle " <>
        "stores an event with a given id once"

  # With no bread crumbs: Splode puts the action in front of the message ("Bread Crumbs: >
  # Error returned from: ..."), which names a module of the server.
  def message(error), do: Exception.message(%{error | bread_crumbs: []})

  @doc false
  # The Ash inputs that the client corrects. A refused event names the inputs that supplied
  # the TigerBeetle fields of its status; a status with two inputs gives two.
  def fields(%{__struct__: module, fields: fields})
      when module in [Error.CreateTransfer, Error.CreateAccount],
      do: fields

  def fields(%Error.AccountNotFound{field: field}), do: List.wrap(field)
  def fields(_error), do: []

  @doc false
  # Values that encode as JSON: strings, integers, lists and nil.
  def vars(%Error.CreateTransfer{} = error), do: event_vars(error, :create_transfers)
  def vars(%Error.CreateAccount{} = error), do: event_vars(error, :create_accounts)
  def vars(%Error.AccountNotFound{account_id: account_id}), do: %{account_id: account_id}
  def vars(%Error.Client{operation: operation}), do: %{operation: to_string(operation)}
  def vars(_error), do: %{}

  defp event_vars(error, operation) do
    %{
      status: Atom.to_string(error.status),
      index: error.index,
      operation: Atom.to_string(operation),
      id: error.id,
      chain: chain(error.chain)
    }
  end

  defp chain(%Range{first: first, last: last}), do: [first, last]
  defp chain(nil), do: nil

  @doc false
  # The errors of an AshPhoenix form: one for each input. An error with no input goes on the
  # form itself (`:_form`, the name that AshPhoenix uses for it).
  def form_errors(error) do
    message = message(error)
    vars = error |> vars() |> form_vars() |> Keyword.new()

    case fields(error) do
      [] -> [{:_form, message, vars}]
      fields -> Enum.map(fields, &{&1, message, vars})
    end
  end

  # AshPhoenix turns each var that is not an integer into a string with `to_string/1`, which
  # makes the list [0, 1] the binary <<0, 1>>: the chain goes as the text of the message.
  # (AshPhoenix also drops the var `index`, a name it keeps for itself; the message has it.)
  defp form_vars(%{chain: [first, last]} = vars), do: %{vars | chain: "#{first}..#{last}"}
  defp form_vars(vars), do: vars
end

if Code.ensure_loaded?(AshJsonApi.ToJsonApiError) do
  for module <- AshTigerBeetle.Error.Protocols.modules() do
    defimpl AshJsonApi.ToJsonApiError, for: module do
      # AshJsonApi gives each Ash input in the error's `fields` its own error object, with
      # the source pointer of that input.
      def to_json_api_error(error) do
        %AshJsonApi.Error{
          id: Ash.UUID.generate(),
          status_code: AshJsonApi.Error.class_to_status(error.class),
          code: AshTigerBeetle.Error.Protocols.code(error),
          title: AshTigerBeetle.Error.Protocols.title(error),
          detail: AshTigerBeetle.Error.Protocols.message(error),
          meta: AshTigerBeetle.Error.Protocols.vars(error)
        }
      end
    end
  end
end

if Code.ensure_loaded?(AshGraphql.Error) do
  for module <- AshTigerBeetle.Error.Protocols.modules() do
    defimpl AshGraphql.Error, for: module do
      def to_error(error) do
        message = AshTigerBeetle.Error.Protocols.message(error)

        %{
          message: message,
          short_message: message,
          code: AshTigerBeetle.Error.Protocols.code(error),
          fields: AshTigerBeetle.Error.Protocols.fields(error),
          vars: AshTigerBeetle.Error.Protocols.vars(error)
        }
      end
    end
  end
end

if Code.ensure_loaded?(AshPhoenix.FormData.Error) do
  for module <- AshTigerBeetle.Error.Protocols.modules() do
    defimpl AshPhoenix.FormData.Error, for: module do
      def to_form_error(error), do: AshTigerBeetle.Error.Protocols.form_errors(error)
    end
  end
end
