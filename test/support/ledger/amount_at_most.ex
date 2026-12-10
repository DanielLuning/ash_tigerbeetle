defmodule AshTigerBeetle.Test.Ledger.AmountAtMost do
  @moduledoc false
  # A check on the changeset: the `amount` that the create writes is at most `max`. It reads
  # the changeset, not the saved row, so Ash decides it before the write, and the Transfer
  # change runs only for an allowed amount. It is the rewrite of the policy
  # `expr(amount <= 1000)`, which Ash defers to after the insert and so refuses on an action
  # with the Transfer change.
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(opts), do: "the amount is at most #{opts[:max]}"

  @impl true
  def match?(_actor, %{subject: %Ash.Changeset{} = changeset}, opts) do
    case Ash.Changeset.get_attribute(changeset, :amount) do
      nil -> false
      amount -> amount <= opts[:max]
    end
  end

  def match?(_actor, _context, _opts), do: false
end
