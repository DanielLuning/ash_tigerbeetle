# The duplication check of `mix ci` (ExDNA, with a budget of zero clones).
%{
  paths: ["lib/", "test/"],
  # The sections of a test resource. A test resource shows its whole definition in one
  # place, so a reader of a test sees every attribute and action of the resource that it
  # uses; two resources may repeat a block. The helper functions next to them are checked.
  excluded_macros: [
    :postgres,
    :attributes,
    :relationships,
    :calculations,
    :aggregates,
    :actions,
    :policies,
    :field_policies,
    :multitenancy,
    :tigerbeetle,
    :json_api,
    :graphql,
    :admin,
    :changes,
    :validations,
    :identities,
    :resources
  ]
}
