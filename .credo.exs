# The style and design check of `mix ci` (Credo --strict, with the checks of ExSlop).
%{
  configs: [
    %{
      name: "default",
      plugins: [{ExSlop, []}],
      checks: %{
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
