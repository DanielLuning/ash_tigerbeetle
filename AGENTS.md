# ash_tigerbeetle

An Ash extension that writes TigerBeetle Accounts and Transfers from actions on
AshPostgres resources.

## Where the design lives

The design is not in this repository. It is in the research repository, in the folder
`/Users/daniel.luning/Documents/research_system/projects/ash-tigerbeetle-extension/`:

* `design.md` — what the extension does (by section);
* `build-plan.md` — the order of the build and the done criterion of each step.

Read the design sections that a ticket names before you change code. A departure from
`design.md` is written back into `design.md` before the step closes.

Two things have their master in this repository, not in the research repository:

* `docs/adr/` — the architecture decisions. Change an ADR in the same pull request as the
  code that it describes.
* `documentation/glossary.md` — the terms. It is a page of the published documentation.

## The repository is self-contained

No tracked text names a ticket, a research document (or "build plan"), a build step label
(`S2.5`, `R4`, `X1`), a design section or item number ("section 4.2", "item 4"), or an ADR
number (`docs/adr/0010`). Write the reason in words, in the place where a reader needs it.
This file is the one exception, and commit messages can name a ticket. An ADR can refer to
another ADR, but not to a ticket or a research document. The test
`test/ash_tigerbeetle/self_contained_test.exs` checks each tracked text file and each
tracked path. Name a migration by what it does (`mix ash.codegen retry_rows`), not by a
step.

<!-- Remove this file before the repository becomes public (decided on 2026-12-02; it
     replaces design.md section 11, item 6, which removed only the path above). -->

## Tracking

The build is tracked with `bw` in the research repository (epic `research-6je`). Every
commit here names its ticket id. There are no GitHub issues before the first release.

## Pinned versions

TigerBeetle and tigerbeetlex are pinned to 0.18.1 (design.md section 2, item 4). Do not
change the pin outside the move ticket (U1); a version change runs the TigerBeetle facts
suite first.

## Building on macOS

tigerbeetlex 0.18.1 builds its NIF with Zig 0.16.0, which `build_dot_zig` downloads into
`_build/`. It builds on macOS 26 with Xcode 27.1 with no workaround (checked 2026-12-16).
The `DEVELOPER_DIR=/nonexistent` workaround of tigerbeetlex issue #155 was for Zig 0.14.1
(tigerbeetlex 0.17.9); a branch that still pins 0.17.9 needs it.

## PostgreSQL

The test suite needs PostgreSQL 18 or later with `btree_gist`: the temporal test resource
has a primary key `WITHOUT OVERLAPS`. CI runs `postgres:18`.

Commits use the author email `daniel.luning@gmail.com` (set in this repository's local
git config).
