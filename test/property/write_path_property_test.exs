defmodule AshTigerBeetle.Property.WritePathTest do
  # The model-based property suite. The commands, the model and the checks are in
  # AshTigerBeetle.Test.PropertyModel (test/support/property_model.ex).
  #
  #     mix test --only property                 # PROPERTY_RUNS=500 for a longer run
  #
  # Not DataCase: each property run checks out its own sandbox connection, so no checkout
  # holds it past the ownership timeout (120 s) in a long property.
  use ExUnit.Case, async: false
  use PropCheck
  import PropCheck.StateM, only: [commands: 1, run_commands: 2, command_names: 1]
  import AshTigerBeetle.Test.PropertyCheck

  alias AshTigerBeetle.Test.{Facts, PropertyModel}
  alias Ecto.Adapters.SQL.Sandbox

  @moduletag :property
  @moduletag timeout: :infinity

  test "TigerBeetle and Postgres hold what the extension reported" do
    runs = String.to_integer(System.get_env("PROPERTY_RUNS", "100"))
    conn = Facts.connection!()
    seen = :ets.new(:outcomes, [:set, :public])

    property =
      forall cmds <- commands(PropertyModel) do
        PropertyModel.reset(conn)
        # checkin is synchronous, so the next run can check out at once.
        :ok = Sandbox.checkout(AshTigerBeetle.Test.Repo)

        {history, result, problems} =
          try do
            {history, _state, result} = run_commands(PropertyModel, cmds)

            problems =
              if result == :ok,
                do: PropertyModel.check_balances(),
                else: PropertyModel.run_state().problems

            {history, result, problems}
          after
            Sandbox.checkin(AshTigerBeetle.Test.Repo)
          end

        outcomes = PropertyModel.run_state().outcomes
        for o <- Enum.uniq(outcomes), do: :ets.update_counter(seen, o, 1, {o, 0})

        # Every skip, not one per run: a skipped draw is a command that tested nothing.
        for {:skipped, name} <- outcomes,
            do: :ets.update_counter(seen, {:skips, name}, 1, {{:skips, name}, 0})

        (result == :ok and problems == [])
        |> when_fail(report(cmds, history, result, problems))
        |> aggregate(command_names(cmds))
      end

    # max_shrinks: a long sequence shrinks slowly (PropEr's default is 500 steps; one
    # failure took 1.7 hours to shrink in the break check, and 100 steps up to 29 minutes).
    # CI sets PROPERTY_SHRINKS lower; shrink a CI counterexample fully on a local run.
    assert_quickcheck(property,
      numtests: runs,
      start_size: 20,
      max_size: 50,
      max_shrinks: String.to_integer(System.get_env("PROPERTY_SHRINKS", "100"))
    )

    # The model accepts any refusal of a new event, so a suite whose runs never reach a
    # rule passes without testing it: each outcome must occur in some run.
    if System.get_env("PROPERTY_STATS") do
      for o <- PropertyModel.required(),
          do: IO.puts("stat #{inspect(o)} #{:ets.lookup_element(seen, o, 2, 0)}")

      for [{{:skips, name}, n}] <-
            :ets.match(seen, :"$1") |> Enum.filter(&match?([{{:skips, _}, _}], &1)),
          do: IO.puts("skips #{inspect(name)} #{n}")
    end

    # PROPERTY_COVERAGE=0 skips this check (CI on push, 50 runs: the rarest outcomes occur
    # in about 9 of 100 runs, so 50 runs can miss one with no defect). On by default. At 100
    # runs the chance that some outcome is missed with no defect was 2.9e-4, from three
    # 500-run measurements pooled (target at most 1e-3; one sample alone gave 3.2e-4 to
    # 1.1e-3). A change to the weights in PropertyModel.command/1 changes this: measure
    # again with PROPERTY_STATS=1, more than once.
    if System.get_env("PROPERTY_COVERAGE") != "0" do
      never = Enum.reject(PropertyModel.required(), &:ets.member(seen, &1))
      assert never == [], "never reached in #{runs} runs: #{inspect(never)}"
    end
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
