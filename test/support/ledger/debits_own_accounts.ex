defmodule AshTigerBeetle.Test.Ledger.DebitsOwnAccounts do
  @moduledoc false
  # A check that limits which Accounts an actor may debit: the actor has a list `account_ids`,
  # and every Transfer of the action input debits one of them. The extension ships no such
  # check, because which Accounts an actor may use is the application's rule. The check reads
  # the input before the action runs, so a refused actor sends no request.
  use Ash.Policy.SimpleCheck

  alias AshTigerBeetle.Type.ID

  @impl true
  def describe(_opts), do: "every Transfer debits an Account of the actor"

  @impl true
  def match?(%{account_ids: owned}, %{subject: %Ash.ActionInput{} = input}, _opts) do
    owned = MapSet.new(owned, &ID.to_wire/1)

    case Ash.ActionInput.get_argument(input, :transfers) do
      [_ | _] = transfers ->
        Enum.all?(
          transfers,
          &(&1.debit_account_id != nil and
              MapSet.member?(owned, ID.to_wire(&1.debit_account_id)))
        )

      _ ->
        false
    end
  end

  def match?(_actor, _context, _opts), do: false
end
