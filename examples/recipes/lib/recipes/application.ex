defmodule Recipes.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    # The client after the Repo, as the AshTigerBeetle.Client docs say.
    children = [Recipes.Repo, AshTigerBeetle.Client]
    Supervisor.start_link(children, strategy: :one_for_one, name: Recipes.Supervisor)
  end
end
