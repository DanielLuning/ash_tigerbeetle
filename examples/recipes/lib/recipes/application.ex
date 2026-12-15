defmodule Recipes.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    # The client after the Repo, as the AshTigerBeetle.Client docs say.
    oban =
      AshOban.config(
        Application.fetch_env!(:recipes, :ash_domains),
        Application.fetch_env!(:recipes, Oban)
      )

    children = [Recipes.Repo, AshTigerBeetle.Client, {Oban, oban}]
    Supervisor.start_link(children, strategy: :one_for_one, name: Recipes.Supervisor)
  end
end
