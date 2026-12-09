defmodule AshTigerBeetle.Type.AccountCode do
  @moduledoc """
  Names for the integers of an Account code field (u16). You declare the type in a module of your
  own:

      defmodule MyApp.AccountCode do
        use AshTigerBeetle.Type.AccountCode, values: [customer: 1, liquidity: 2]
      end

  Use the module as the type of an attribute or of an argument:

      attribute :account_code, MyApp.AccountCode, public?: true

  The value is a name or an integer. Ash holds the name, and the database holds the integer
  (the model of `Ecto.Enum`). An integer that has no name is valid too, and it stays an
  integer when you read it: a read never fails on a value that TigerBeetle accepted.

  ## Input

    * a name (`:customer`), or the string of a name (`"customer"`);
    * an integer from 1 to 65,535, or a string of decimal digits for it (`"77"`); an integer
      that has a name becomes the name;
    * `nil`.

  ## Checks at compile time

  The macro stops the compile of your module when:

    * a name or an integer is given more than once;
    * an integer is not from 1 to 65,535 (0 is not a value, because TigerBeetle reads 0 as
      "not set");
    * a name looks like an integer, for example `:"77"`: on the JSON:API and GraphQL wire,
      the string `"77"` is the integer, so it cannot be a name too;
    * a name is `nil`, `true` or `false`.

  An Account `code` is the category of the Account, and a Transfer `code` is the reason of a
  Transfer. So the extension has two types, `AshTigerBeetle.Type.AccountCode` and
  `AshTigerBeetle.Type.TransferCode`: one integer means two things in the two fields.

  ## Functions of the module

    * `mappings/0` - the names and the integers, as a keyword list;
    * `names/0` - the names;
    * `fetch_integer/1` - `{:ok, integer}` for a name, or for an integer in range; else
      `:error`;
    * `from_integer/1` - the name of an integer, or the integer when it has no name.

  The module also has the functions that AshJsonApi (`json_schema/1`, the OpenAPI schema:
  the names as a string enum, or an integer in range) and AshGraphql (`graphql_type/1` and
  `graphql_input_type/1`: `String`, for a name and for an integer) call.
  """

  defmacro __using__(opts) do
    quote do
      use AshTigerBeetle.Type.Named, unquote(Keyword.put(opts, :kind, :account_code))
    end
  end
end
