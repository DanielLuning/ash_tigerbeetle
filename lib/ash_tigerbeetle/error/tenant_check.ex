defmodule AshTigerBeetle.Error.TenantCheck do
  @moduledoc """
  The tenant check of a resource refused a call: the function that the resource declares in
  its `tigerbeetle` section returned `{:error, reason}`.

  The call sent no request to TigerBeetle. See `AshTigerBeetle.TenantCheck`.

  Fields: `:resource`, the resource that declares the check, and `:reason`, the term that
  the function returned (a string, as a rule). The error class is `:forbidden`.

  AshJsonApi, AshGraphql and an AshPhoenix form show this error when the application has the
  package: see the guide "JSON:API and GraphQL", section "Errors".
  """

  use Splode.Error, fields: [:resource, :reason], class: :forbidden

  @impl true
  def message(%{resource: resource, reason: reason}) do
    "the tenant check of #{inspect(resource)} refused the call: #{reason_text(reason)}"
  end

  defp reason_text(reason) when is_binary(reason), do: reason
  defp reason_text(reason), do: inspect(reason)
end
