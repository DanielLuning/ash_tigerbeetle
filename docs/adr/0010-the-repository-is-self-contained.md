# The repository is self-contained

The code, the tests, the guides and these decision records are complete without any other
source. A tracked text does not name a ticket, a document outside this repository, or a
decision record by its number. Where a text needs a reason, it gives the reason in words,
in the place where a reader needs it. The rule has two exceptions: a decision record can
refer to another record by its number, and the file `AGENTS.md` is outside the rule while
it exists. Decided on 2026-12-02.

On the date of the decision, the repository does not obey the rule: many tracked files
name a ticket, a design document or a record number. The clean-up of those files and the
check below are work that follows this decision. A new text obeys the rule from this date.

We chose this because the design work and the ticket tracker are in a private place that
a user or a contributor cannot open. A pointer such as "(ADR 0002)" in an error message, or
a ticket id in a test name, tells that reader nothing. The maintainer's rule is also more
general: a ticket is a bad place for information that the code depends on, because a
ticket can go away while the code stays.

## What follows from it

- **Decision records.** Their master is this folder, `docs/adr/`. They are files for a
  developer and are not pages of the published documentation. Each record states its
  reason, the numbers from a measurement and the date. A record can refer to another
  record by its number; no other text does.
- **Glossary.** Its master is `documentation/glossary.md`, a page of the published
  documentation. It explains each term in its own words, so a guide can link to it.
- **Code and tests.** A comment, a message, a test name or a module document gives the
  reason and not a pointer.
- **A check.** A test in the suite will read each tracked file and fail on a ticket id, a
  decision-record number outside this folder, or the name of a design document. The
  clean-up is complete when that test finds nothing.

## Update 2026-12-03: the clean-up is done, and the check is wider

The clean-up removed each pointer from the tracked files, and the check is the test
`test/ash_tigerbeetle/self_contained_test.exs`. The check also fails on two kinds of pointer
that the decision did not name, because they point into the same private documents:

- a step label of the plan of the build: a capital letter and a number;
- a section number or an item number of the design, also when the text does not name the
  design document.

The check reads the decision records too: a record can name another record, but it cannot
name a ticket, a design document or a step. A value that looks like a step label (an
Account name of a TigerBeetle recipe) gets another name in the text. A real word that
cannot get another name goes into an allow list in the test, which is empty on this date.
The check also reads the tracked paths and the module names, because a migration took its
file name and its module name from the step that generated it. The migrations now have names
in words; each keeps its version number, which is the only part that Ecto stores. The record of the
recipe reviews (`examples/recipes/REVIEW.md`) left the repository, because it was a record
of the build and not a document for a user or a contributor.

## Considered options

- **Remove the pointers only from the text that a user reads** (messages, public module
  documents, guides), and keep them in comments. Rejected: a contributor reads the comments,
  and a comment with a pointer is incomplete for that reader.
- **Publish the decision records with the user documentation**, so that a pointer to a
  record works. Rejected: the records are development documents. The user documentation
  must explain a behaviour by itself.
- **Keep two copies of the records**, one here and one with the design work. Rejected: one
  copy becomes stale.

## Consequences

- The file `AGENTS.md` tells a developer where the tracker and the design work are during
  the build. The maintainer removes the file when the repository becomes public, and the
  check does not read it.
- A commit message can name a ticket. It is history, not code, and the message explains
  the change in words.
- When a fact exists only in a ticket, the fact comes into the repository in words before
  the text that needs it is written.
