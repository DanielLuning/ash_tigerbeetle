# The style and design check of `mix ci` (Credo --strict, with the checks of ExSlop).
%{
  configs: [
    %{
      name: "default",
      plugins: [{ExSlop, []}],
      checks: %{
        extra: [
          # An exact count in a test assertion is what the test checks, so the whole list is
          # counted anyway. A small count is a pattern match (`assert [_, _] = rows`), which
          # shows the list when it fails. The model and the helpers in test/support stay
          # checked.
          {ExSlop.Check.Refactor.LengthComparison, files: %{excluded: [~r"_test\.exs$"]}}
        ],
        disabled: [
          # Credo 1.7.19 crashes in this check on Elixir 1.20 (it cannot read the token of an
          # interpolated string), and the crash stops the whole run. `mix format` keeps the
          # spaces around operators.
          {Credo.Check.Consistency.SpaceAroundOperators, []}
        ]
      }
    }
  ]
}
