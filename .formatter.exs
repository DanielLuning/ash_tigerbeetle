# Used by "mix format"
# research-6je.32: tigerbeetle_id is an entity added to Ash's attributes section; export it,
# so a project with import_deps: [:ash_tigerbeetle] writes it without parens.
locals_without_parens = [tigerbeetle_id: 1, tigerbeetle_id: 2]

[
  import_deps: [:ash, :ash_postgres, :spark, :stream_data],
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"],
  locals_without_parens: locals_without_parens,
  export: [locals_without_parens: locals_without_parens]
]
