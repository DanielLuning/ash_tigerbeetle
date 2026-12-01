defmodule AshTigerBeetle.Test.Ledger.OwnsOrganization do
  @moduledoc false
  # A simple check that does its own lookup before the action (design.md section 4.8,
  # item 4): the actor owns the Organization named by the changeset's `organization_id`
  # attribute or the action input's `organization_id` argument. Ash decides it before any
  # write, so the Transfer change runs only for an allowed actor.
  use Ash.Policy.SimpleCheck

  alias AshTigerBeetle.Test.Ledger.Organization

  @impl true
  def describe(_opts), do: "the actor owns the organization"

  @impl true
  def match?(%{id: actor_id}, %{subject: subject}, _opts) do
    with id when not is_nil(id) <- organization_id(subject),
         {:ok, org} <- Ash.get(Organization, id, authorize?: false) do
      org.owner_id == actor_id
    else
      _ -> false
    end
  end

  def match?(_actor, _context, _opts), do: false

  defp organization_id(%Ash.Changeset{} = changeset),
    do: Ash.Changeset.get_attribute(changeset, :organization_id)

  defp organization_id(%Ash.ActionInput{} = input),
    do: Ash.ActionInput.get_argument(input, :organization_id)

  defp organization_id(_subject), do: nil
end
