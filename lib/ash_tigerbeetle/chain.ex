defmodule AshTigerBeetle.Chain do
  @moduledoc false
  # No hidden partial state (design.md section 4.1, item 4; research-6je.43): when a row
  # action fails and its row rolls back, no Transfer of that action stays stored. So a row
  # action sends several Transfers only as one linked chain, which TigerBeetle stores all or
  # nothing: every event has `linked` except the last. An empty list sends nothing and is
  # allowed. The generic actions write no row and are not checked.
  #
  # The rule is checked as early as the flags are known:
  #
  #   * at compile time, for static specs whose flags are literal lists (the transformer);
  #   * in `change/3` and `atomic/3`, before the row is written, for a list argument and
  #     for static flags from an argument or a filled template;
  #   * in the `after_action` hook, before the request, for every case (flags from an
  #     attribute or a function are known only there).

  alias AshTigerBeetle.Plan

  @message "the Transfers of a row action must be one linked chain: set :linked on every " <>
             "Transfer except the last. A failed row action must not leave a stored Transfer " <>
             "behind its rolled-back row (design.md section 4.1, item 4). Send independent " <>
             "Transfers through AshTigerBeetle.Actions.CreateTransfers, which writes no row"

  @doc "The text of every refusal."
  def message, do: @message

  @doc "True when `links` (the `linked` flag of each event, in order) form one chain or none."
  def one_chain?([]), do: true

  def one_chain?(links) do
    {init, [last]} = Enum.split(links, -1)
    Enum.all?(init) and not last
  end

  @doc """
  The `linked` flag of each static event when all are known at compile time (literal flag
  lists or no flags), else `:unknown`.
  """
  def static_links(events) do
    Enum.reduce_while(events, {:ok, []}, fn event, {:ok, acc} ->
      case Keyword.get(event, :flags) do
        nil -> {:cont, {:ok, [false | acc]}}
        {:constant, flags} when is_list(flags) -> {:cont, {:ok, [:linked in flags | acc]}}
        _ -> {:halt, :unknown}
      end
    end)
    |> case do
      {:ok, links} -> {:ok, Enum.reverse(links)}
      :unknown -> :unknown
    end
  end

  @doc """
  The check before the row is written: `:ok`, or `{:error, error}` when the flags known in
  `change/3` already break the rule. Flags from an attribute or a function wait for the
  `after_action` hook.
  """
  def check_early(%Plan{kind: :transfer, events: nil, list: name}, changeset) do
    case Ash.Changeset.get_argument(changeset, name) do
      list when is_list(list) ->
        if one_chain?(Enum.map(list, &(:linked in (&1.flags || [])))),
          do: :ok,
          else:
            {:error, Ash.Error.Changes.InvalidArgument.exception(field: name, message: @message)}

      _nil ->
        :ok
    end
  end

  def check_early(%Plan{kind: :transfer, events: events}, changeset) when is_list(events) do
    events
    |> Enum.reduce_while({:ok, []}, fn event, {:ok, acc} ->
      case early_flags(Keyword.get(event, :flags), changeset) do
        {:ok, flags} -> {:cont, {:ok, [:linked in flags | acc]}}
        :later -> {:halt, :later}
      end
    end)
    |> case do
      {:ok, links} -> if one_chain?(Enum.reverse(links)), do: :ok, else: static_error()
      :later -> :ok
    end
  end

  def check_early(%Plan{kind: :account}, _changeset), do: :ok

  @doc "The check in the `after_action` hook, on the built tigerbeetlex Transfers."
  def check_built(:transfer, events) do
    links = Enum.map(events, fn {struct, _sources, _path} -> struct.flags.linked end)
    if one_chain?(links), do: :ok, else: static_error()
  end

  def check_built(:account, _events), do: :ok

  defp early_flags(nil, _changeset), do: {:ok, []}
  defp early_flags({:constant, flags}, _changeset) when is_list(flags), do: {:ok, flags}

  defp early_flags({:argument, name}, changeset) do
    case Ash.Changeset.get_argument(changeset, name) do
      flags when is_list(flags) -> {:ok, flags}
      nil -> {:ok, []}
      _other -> :later
    end
  end

  defp early_flags(_source, _changeset), do: :later

  defp static_error,
    do: {:error, Ash.Error.Changes.InvalidChanges.exception(fields: [:flags], message: @message)}
end
