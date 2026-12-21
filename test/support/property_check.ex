defmodule AshTigerBeetle.Test.PropertyCheck do
  @moduledoc false
  # PropCheck.quickcheck/2 adds :verbose to the options, so PropEr prints its progress and
  # statistics on every run, also when the property passes. The suite shows that output
  # only for a failure: the counterexample and the report of when_fail are in the message
  # of the failed assertion.

  import ExUnit.Assertions

  def assert_quickcheck(property, opts) do
    {result, output} = ExUnit.CaptureIO.with_io(fn -> PropCheck.quickcheck(property, opts) end)
    assert result == true, "the property failed:\n" <> output
  end
end
