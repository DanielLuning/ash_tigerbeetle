defmodule AshTigerBeetle.Client.Options do
  @moduledoc false

  @max_u128 Bitwise.bsl(1, 128) - 1

  @schema NimbleOptions.new!(
            name: [
              type: :atom,
              default: AshTigerBeetle.Client,
              doc: "The registered name. Calls take it as `name:`; tests use their own."
            ],
            cluster_id: [
              type: {:custom, __MODULE__, :validate_cluster_id, []},
              required: true,
              doc: "The TigerBeetle cluster id, an integer from 0 to 2^128 - 1."
            ],
            addresses: [
              type: {:custom, __MODULE__, :validate_addresses, []},
              required: true,
              doc: ~s(The replica addresses, for example `["127.0.0.1:3000"]`.)
            ],
            partitions: [
              type: :pos_integer,
              doc: "The number of tigerbeetlex receiver processes (its default if not set)."
            ],
            release_poll: [
              type: :keyword_list,
              default: [],
              doc: false
            ]
          )

  def schema, do: @schema

  @doc "Merges the app config under the given options and validates them."
  def validate!(opts) when is_list(opts) do
    config =
      :ash_tigerbeetle
      |> Application.get_all_env()
      |> Keyword.take([:cluster_id, :addresses, :partitions])

    NimbleOptions.validate!(Keyword.merge(config, opts), @schema)
  end

  def validate_cluster_id(id) when is_integer(id) and id >= 0 and id <= @max_u128,
    do: {:ok, id}

  def validate_cluster_id(other),
    do: {:error, "expected an integer from 0 to 2^128 - 1, got: #{inspect(other)}"}

  def validate_addresses([_ | _] = list) do
    if Enum.all?(list, &is_binary/1),
      do: {:ok, list},
      else: {:error, "expected a list of address strings, got: #{inspect(list)}"}
  end

  def validate_addresses(other),
    do: {:error, "expected a non-empty list of address strings, got: #{inspect(other)}"}
end
