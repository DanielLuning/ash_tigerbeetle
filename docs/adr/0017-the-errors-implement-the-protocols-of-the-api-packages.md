# The errors implement the protocols of the API packages, behind optional dependencies

AshJsonApi, AshGraphql and AshPhoenix show an error only when the error implements their
protocol. Without one, AshJsonApi and AshGraphql answer "something went wrong" with an error id,
and an AshPhoenix form drops the error. A client then cannot tell a refused Transfer from a fault
of the server. Decided on 2026-12-14.

- **Optional dependencies, not test-only.** `ash_json_api`, `ash_graphql` and `ash_phoenix` are
  `optional: true`. Each implementation is inside `if Code.ensure_loaded?(<protocol>)`. Mix
  compiles a dependency with the code paths of its declared dependencies only, so with a
  test-only entry the guard is false in every application, also when Mix compiles the protocol
  package first (measured with a scratch library and application). An application without the
  packages does not fetch them, and the CI job `no-optional-deps` checks that the extension
  compiles without them. Outside the guarded implementations the extension calls no function of the packages (the
  AshJsonApi implementation builds `%AshJsonApi.Error{}` and calls
  `AshJsonApi.Error.class_to_status/1`, inside the guard); the decision record
  on the wire forms of the types still holds for the types.
- **Five errors, one table.** `Error.CreateTransfer`, `Error.CreateAccount`,
  `Error.AccountNotFound`, `Error.TenantCheck` and `Error.Client` implement the three protocols,
  through one module (`AshTigerBeetle.Error.Protocols`) that gives the code, the message, the
  fields and the vars of each. The code is stable: the TigerBeetle status for a refused event,
  else `account_not_found`, `tenant_check` and `tigerbeetle_request_failed`. The application
  translates the code, not the message, which is for a developer.
- **The client sees no detail of the server.** `Error.Client` gives no reason and no results:
  the message says that a retry with the same ids is safe. `Error.TenantCheck` gives a fixed
  text, with no reason and no resource module: the author of a check often writes the reason
  for a log, and on a read it can name the ledgers of another tenant. An application that wants
  its own text uses the error handler of AshJsonApi or AshGraphql. No message has the bread
  crumbs of Ash, which name the module of the action.
- **`Error.BulkNotSupported` implements none.** It is a fault of the application's code, and a
  client cannot correct it.
- **The limits of the packages stay visible.** AshGraphql looks for the protocol only inside the
  `invalid` and `forbidden` error classes, so `Error.Client` (class `framework`) is "something
  went wrong" in GraphQL. AshPhoenix builds no nested form for a list of typed structs, so a
  form does not show the error of a list element. The extension does not implement a protocol
  for an Ash module to work around them: an implementation for a module of another package
  would conflict with that package's own. Each limit has a test that fails when the package
  changes.
