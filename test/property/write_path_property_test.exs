defmodule AshTigerBeetle.Property.WritePathTest do
  # The model-based property suite (design.md section 13, item 15; build plan S6). The
  # commands, the model and the checks are in AshTigerBeetle.Test.PropertyModel
  # (test/support/property_model.ex).
  #
  #     mix test --only property                 # PROPERTY_RUNS=500 for a longer run
  use AshTigerBeetle.Test.DataCase, async: false
  use PropCheck
  import PropCheck.StateM, only: [commands: 1, run_commands: 2, command_names: 1]

  alias AshTigerBeetle.Test.{Facts, PropertyModel}

  @moduletag :property
  @moduletag timeout: :infinity

  test "TigerBeetle and Postgres hold what the extension reported" do
    runs = String.to_integer(System.get_env("PROPERTY_RUNS", "100"))
    conn = Facts.connection!()
    seen = :ets.new(:outcomes, [:set, :public])

    property =
      forall cmds <- commands(PropertyModel) do
        PropertyModel.reset(conn)
        {history, _state, result} = run_commands(PropertyModel, cmds)
        problems = if result == :ok, do: PropertyModel.check_balances(), else: []
        outcomes = PropertyModel.run_state().outcomes
        for o <- outcomes, do: :ets.insert(seen, {o})

        (result == :ok and problems == [])
        |> when_fail(report(cmds, history, result, problems))
        |> aggregate(command_names(cmds))
      end

    assert PropCheck.quickcheck(property, numtests: runs, max_size: 40) == true

    # The model accepts any refusal of a new event, so a suite whose runs never reach a
    # rule passes without testing it: each outcome must occur in some run.
    never = Enum.reject(PropertyModel.required(), &:ets.member(seen, &1))
    assert never == [], "never reached in #{runs} runs: #{inspect(never)}"
  end

  defp report(cmds, history, result, problems) do
    IO.puts("""

    Commands:
    #{Enum.map_join(cmds, "\n", &inspect(&1, limit: :infinity))}

    Result: #{inspect(result, limit: :infinity)}
    History length: #{length(history)}
    Problems after the run:
    #{Enum.join(Enum.reverse(problems), "\n")}
    """)
  end
end
