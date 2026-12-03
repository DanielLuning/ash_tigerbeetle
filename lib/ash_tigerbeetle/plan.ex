defmodule AshTigerBeetle.Plan do
  @moduledoc false
  # The field plan of one Account change or one Transfer change: which events the change
  # sends, and the source of each field. `AshTigerBeetle.Plan.Compile` makes the plan when
  # the resource compiles, and `AshTigerBeetle.Plan.Build` reads it for each action call.
  #
  # A plan has one of two shapes:
  #
  #   * static specs: `events` is a list, one keyword list `[{field, source}, ...]` for each
  #     event, with the fields in the order the spec wrote them;
  #   * a list argument: `list` is the name of the argument, and `events` is nil.
  #
  # A source is one of `{:argument, name}`, `{:attribute, name}`, `{:constant, value}` and
  # `{:function, fun}`. A constant can be an Ash template (`actor/1`, `context/1`); the
  # compile step refuses `arg/1` and `tenant/0`.
  #
  # A plan has two forms. The code works with this struct. The options of the change hold a
  # plain map (`to_stored/1`), because Ash fills the templates in the options before the
  # change runs, and it fills them in a list, a tuple and a plain map but not in a struct. A
  # struct in the options would leave each template as it is. `put/2` and `fetch/1` are the
  # only code that knows the stored form.

  @enforce_keys [:kind]
  defstruct [:kind, :events, :list]

  @key :__plan__

  @doc "The key of the change options that holds the stored plan."
  def key, do: @key

  @doc "A plan of static specs."
  def static(kind, events) when kind in [:account, :transfer] and is_list(events),
    do: %__MODULE__{kind: kind, events: events}

  @doc "A plan of a list argument."
  def list(kind, name) when kind in [:account, :transfer] and is_atom(name) and name != nil,
    do: %__MODULE__{kind: kind, list: name}

  @doc "Puts the plan into the options of its change, in the stored form."
  def put(opts, %__MODULE__{} = plan), do: Keyword.put(opts, @key, to_stored(plan))

  @doc "Reads the plan from the options of a change: `{:ok, plan}`, or `:error` when none is stored."
  def fetch(opts) do
    case Keyword.fetch(opts, @key) do
      {:ok, stored} -> from_stored(stored)
      :error -> :error
    end
  end

  @doc "The stored form of a plan: a plain map, so that Ash fills the templates in it."
  def to_stored(%__MODULE__{kind: kind, events: events, list: nil}) when is_list(events),
    do: %{kind: kind, events: events}

  def to_stored(%__MODULE__{kind: kind, events: nil, list: name}) when name != nil,
    do: %{kind: kind, list: name}

  @doc "The plan of a stored form: `{:ok, plan}`, or `:error` for another value."
  def from_stored(%{kind: kind, events: events} = stored)
      when not is_struct(stored) and map_size(stored) == 2 and is_list(events),
      do: {:ok, static(kind, events)}

  def from_stored(%{kind: kind, list: name} = stored)
      when not is_struct(stored) and map_size(stored) == 2,
      do: {:ok, list(kind, name)}

  def from_stored(_other), do: :error
end
