defmodule AshTigerBeetle.Tenant do
  @moduledoc false
  # The one place that runs the tenant check of a resource (see AshTigerBeetle.TenantCheck).
  # The building blocks that send events call check/4 after they build the events and before
  # their first request. The building blocks that read call check_records/4 on what they got.

  alias Ash.Error.Changes.InvalidArgument
  alias Ash.Error.Changes.InvalidChanges
  alias AshTigerBeetle.Error
  alias Spark.Dsl.Extension

  @doc """
  `:ok`, or `{:error, errors}`. `events` are the built events, `{struct, sources, path}`;
  `kind` is `:account` or `:transfer`. Nothing runs when there are no events or when the
  resource declares no module.
  """
  def check(_resource, _tenant, _kind, []), do: :ok

  def check(resource, tenant, kind, events) do
    case hook(resource) do
      nil ->
        :ok

      module ->
        with :ok <- refuse_zero(resource, kind, events) do
          call(module, resource, tenant, pairs(kind, events))
        end
    end
  end

  @doc """
  The same check for what a read got from TigerBeetle: `records` are the raw records of
  TigerBeetle (`TigerBeetlex.Account` or `TigerBeetlex.Transfer`), and `nil` entries (an id
  that a lookup did not find) are skipped. They are raw so the function always sees the
  integers: the conversion to `AshTigerBeetle.Account` and `AshTigerBeetle.Transfer` turns
  ledger 0 and code 0 into `nil`. Nothing runs when there are no records or when the
  resource declares no module.
  """
  def check_records(resource, tenant, kind, records) do
    case Enum.reject(records, &is_nil/1) do
      [] ->
        :ok

      records ->
        case hook(resource) do
          nil -> :ok
          module -> call(module, resource, tenant, record_pairs(kind, records))
        end
    end
  end

  @doc "The module of the tenant check that the resource declares, or nil."
  def hook(resource),
    do: Extension.get_opt(resource, [:tigerbeetle], :tenant_check, nil)

  # The distinct {kind, ledger, code} of the events, in the order of the first event.
  defp pairs(kind, events) do
    events
    |> Enum.map(fn {event, _sources, _path} -> {kind, event.ledger, event.code} end)
    |> Enum.uniq()
  end

  defp record_pairs(kind, records) do
    records
    |> Enum.map(fn record -> {kind, record.ledger, record.code} end)
    |> Enum.uniq()
  end

  # A post or a void with ledger 0 or code 0 takes the value from the pending Transfer, which
  # the caller names by its id: the function cannot see which ledger the event reaches.
  defp refuse_zero(resource, :transfer, events) do
    errors =
      for {event, _sources, path} <- events,
          post_or_void?(event),
          event.ledger == 0 or event.code == 0,
          do: zero_error(resource, event, path)

    if errors == [], do: :ok, else: {:error, errors}
  end

  defp refuse_zero(_resource, :account, _events), do: :ok

  defp post_or_void?(%{flags: flags}),
    do: flags.post_pending_transfer or flags.void_pending_transfer

  defp zero_error(resource, event, path) do
    message =
      "a post or void Transfer has ledger #{event.ledger} and code #{event.code}, and " <>
        "#{inspect(resource)} has a tenant check. 0 means the same as the pending " <>
        "Transfer, and the check cannot see which ledger that is. Write the ledger and the " <>
        "code of the pending Transfer; TigerBeetle rejects a different value"

    case path do
      [name, _index] ->
        InvalidArgument.exception(field: name, path: path, message: message)

      _static ->
        InvalidChanges.exception(message: message)
    end
  end

  defp call(module, resource, tenant, pairs) do
    unless Code.ensure_loaded?(module) and function_exported?(module, :check, 2) do
      raise ArgumentError,
            "#{inspect(resource)} declares the tenant check #{inspect(module)}, but the " <>
              "module is not loaded or has no check/2; implement the behaviour " <>
              "AshTigerBeetle.TenantCheck"
    end

    case module.check(tenant, pairs) do
      :ok ->
        :ok

      {:error, reason} ->
        {:error, Error.TenantCheck.exception(resource: resource, reason: reason)}

      other ->
        raise ArgumentError,
              "#{inspect(module)}.check/2 must return :ok or {:error, reason}, got: " <>
                inspect(other)
    end
  end
end
