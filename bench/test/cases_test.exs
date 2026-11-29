defmodule Bench.CasesTest do
  use ExUnit.Case, async: true

  test "consecutive timestamps form one inferred request" do
    assert Bench.Cases.inferred_groups([10, 11, 12, 20, 30, 31]) ==
             %{requests: 3, events: 6, median_events: 2, max_events: 3}

    assert Bench.Cases.inferred_groups([5, 3, 4]) ==
             %{requests: 1, events: 3, median_events: 3, max_events: 3}

    assert Bench.Cases.inferred_groups([]) == %{requests: 0}
  end
end
