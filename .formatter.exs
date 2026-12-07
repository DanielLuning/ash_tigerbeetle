# Used by "mix format"
# tigerbeetle_id is an entity added to Ash's attributes section, and tigerbeetle_count ..
# tigerbeetle_list are entities added to Ash's aggregates section, with the arities of the
# Ash kinds; export them, so a project with import_deps: [:ash_tigerbeetle] writes them
# without parens.
locals_without_parens = [
  tigerbeetle_id: 1,
  tigerbeetle_id: 2,
  tigerbeetle_count: 2,
  tigerbeetle_count: 3,
  tigerbeetle_exists: 2,
  tigerbeetle_exists: 3,
  tigerbeetle_sum: 3,
  tigerbeetle_sum: 4,
  tigerbeetle_min: 3,
  tigerbeetle_min: 4,
  tigerbeetle_max: 3,
  tigerbeetle_max: 4,
  tigerbeetle_avg: 3,
  tigerbeetle_avg: 4,
  tigerbeetle_first: 3,
  tigerbeetle_first: 4,
  tigerbeetle_list: 3,
  tigerbeetle_list: 4
]

[
  import_deps: [:ash, :ash_postgres, :spark, :stream_data],
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"],
  locals_without_parens: locals_without_parens,
  export: [locals_without_parens: locals_without_parens]
]
