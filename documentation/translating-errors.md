# Translating status messages with Gettext

When TigerBeetle does not create an Account or a Transfer, a row action fails with
`AshTigerBeetle.Error.CreateAccount` or `AshTigerBeetle.Error.CreateTransfer`. A generic
create action returns the same error as the result of that event, in its list of results
(see "Many events without a row" in the creating guide). The field
`status` holds TigerBeetle's status, for example `:exceeds_credits`, and `vars` hold
`status`, `index` and `operation`. AshTigerBeetle ships no texts for people: the words your
users see are yours, in your languages.

The message of the error is for a developer, not for a user. It names the operation, the
position of the event in the request, and the status:
`create_transfers[0]: debit_account_not_found`. For an event of a linked chain it also
gives the range of the chain: `create_transfers[1] (chain 0..2): exceeds_credits`. Do not
use the message as a message id.

The [glossary](glossary.md) defines the TigerBeetle terms and the Ash terms that this guide
uses.

## Messages in a Gettext domain

Use the status as the message id:

```elixir
def tigerbeetle_message(%AshTigerBeetle.Error.CreateTransfer{} = error) do
  Gettext.dgettext(MyAppWeb.Gettext, "tigerbeetle", to_string(error.status), error.vars)
end
```

```po
# priv/gettext/en/LC_MESSAGES/tigerbeetle.po
msgid "exceeds_credits"
msgstr "There is not enough money in the account."

msgid "debit_account_not_found"
msgstr "The account to take the money from does not exist."
```

`mix gettext.extract` cannot find these ids in your code, because they come from
TigerBeetle. Write the entries by hand. The list of statuses is in TigerBeetle's
reference for `create_accounts` and `create_transfers`; a status without an entry shows
its id.

## Which field

`error.fields` names the Ash inputs (attributes or arguments) that supplied the fields of
the status, so you can show the message next to the right form field. It is empty when a
constant or a function supplied the field, or when the status names no field.
For an element of a list argument (`transfers: {:argument, name}`), `error.fields` holds
the struct field names and `error.path` is `[name, index]`, the form Ash uses for its own
errors on nested input. An AshPhoenix form does not show such an error: it has no nested
form for a list of typed structs (see the guide "JSON:API and GraphQL", section "Errors").
`AshTigerBeetle.Error.fields_for_status/2` gives the TigerBeetle fields of any status.

## In an AshPhoenix form, a JSON:API response and a GraphQL response

The three packages show the error through its protocol (the guide "JSON:API and GraphQL",
section "Errors"). The message there is the message for a developer, so translate the status:

* in a form, each error is `{message, vars}`, and `vars[:status]` is the status as a string.
  Match it in the function that translates the errors of your forms, and give the other
  errors to your usual translation:

  ```elixir
  def translate_error({_message, opts} = error) do
    case opts[:status] do
      # The body that `mix phx.new` generated for translate_error/1, moved to a function.
      nil -> generated_translate_error(error)
      status -> Gettext.dgettext(MyAppWeb.Gettext, "tigerbeetle", status, opts)
    end
  end
  ```

* in JSON:API and GraphQL, the `code` of the error is the status; the client translates it.
