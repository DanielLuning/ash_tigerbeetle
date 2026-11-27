# Mix.shell is global: the dev cluster code prints through it, so keep it quiet in every test.
Mix.shell(Mix.Shell.Quiet)

{:ok, _} = AshTigerBeetle.Test.Repo.start_link()
Ecto.Adapters.SQL.Sandbox.mode(AshTigerBeetle.Test.Repo, :manual)

ExUnit.start(capture_log: true)
