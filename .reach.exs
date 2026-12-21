# The architecture policy of `mix reach.check --arch` (a step of `mix ci`). A module belongs
# to the first layer that it matches, so the test support layer comes before the library.
[
  layers: [
    test_support: "AshTigerBeetle.Test.*",
    bench: ["Bench", "Bench.*", "Mix.Tasks.Bench.*"],
    tasks: "Mix.Tasks.AshTigerbeetle.*",
    library: ["AshTigerBeetle", "AshTigerBeetle.*"]
  ],
  deps: [
    forbidden: [
      # The library ships without the test support, the benchmark and the Mix tasks.
      {:library, :test_support},
      {:library, :bench},
      {:library, :tasks},
      # The Mix tasks ship with the library.
      {:tasks, :test_support},
      {:tasks, :bench},
      # The benchmark and the test suite are separate projects of the library.
      {:bench, :test_support},
      {:test_support, :bench}
    ]
  ]
]
