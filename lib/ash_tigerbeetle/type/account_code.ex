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

  ## In a change

  Write the name in the spec of the change with `integer!/1`:

      change create_accounts(accounts: [[id: {:attribute, :id}, code: MyApp.AccountCode.integer!(:customer)]])

  The call runs when the resource compiles, so the integer is in the plan, an unknown name
  stops the build with the list of the names, and the resource compiles again when the
  integers of the type change. An attribute or an argument that has this type works as a
  source too (`{:attribute, :account_code}`): the extension asks the type for the integer.
  The type must be the one of the field: the compile step refuses a Account code type for another
  field.

  ## Functions of the module

    * `mappings/0` - the names and the integers, as a keyword list;
    * `names/0` - the names;
    * `kind/0` - `:account_code`;
    * `integer!/1` - the integer of a name, or of an integer in range, and a raise for
      a name that does not exist. Write it in a spec of a change (see below);
    * `fetch_integer/1` - `{:ok, integer}` for a name, or for an integer in range; else
      `:error`;
    * `from_integer/1` - the name of an integer, or the integer when it has no name.

  The module also has the functions that AshJsonApi and AshGraphql call:

    * AshJsonApi (`json_schema/1`): a name is a JSON string and an integer that has no name is
      a JSON number. The schema of the OpenAPI document, which also checks a request body,
      lists the names, an integer in range, and the string of an integer;
    * AshGraphql (`graphql_type/1` and `graphql_input_type/1`): the type is `String`, for a
      name and for an integer, so an integer that has no name is the string `"77"`.
  """

  defmacro __using__(opts) do
    quote do
      use AshTigerBeetle.Type.Named, unquote(Keyword.put(opts, :kind, :account_code))
    end
  end
end
