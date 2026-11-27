# Mix.shell is global: the dev cluster code prints through it, so keep it quiet in every test.
Mix.shell(Mix.Shell.Quiet)
ExUnit.start(capture_log: true)
