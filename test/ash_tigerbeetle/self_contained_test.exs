defmodule AshTigerBeetle.SelfContainedTest do
  # The repository is self-contained: a reader finds the reason for the code in the
  # repository itself. The design and the build of the extension were tracked in a separate
  # repository that is not public, so no tracked text may point there. This test reads each
  # tracked text file and fails on such a pointer:
  #
  #   * a ticket id of the tracker of that repository;
  #   * the name of one of its documents, or "build plan";
  #   * a step label of the build plan (S2.5, R4, X1, A1, U1), also at the start of a module
  #     name (S1Tracer);
  #   * a section or item number of its design ("section 4.2", "item 4");
  #   * an architecture decision by its number, outside docs/adr/ (the decisions there may
  #     name each other).
  #
  # AGENTS.md is the one exception: it is for the agents that build the extension, and it
  # is removed before the repository becomes public. Write the reason in words, in the place
  # where a reader needs it. A value that looks like a step label (the Account "A1" of a
  # TigerBeetle recipe) gets another name in the text. A real word that cannot get another
  # name ("Amazon S3") goes into @allowed: the test removes each allowed word from a line
  # before it matches the line.
  #
  # A second test reads the tracked paths: a step label in a file name (a migration that
  # `mix ash.codegen s1_tracer` generated) fails too. Name a migration by what it does.
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)
  @exempt ["AGENTS.md", Path.relative_to(__ENV__.file, @root)]

  # Exact words that look like a pointer but are not one. Empty: no text needs one yet.
  @allowed []

  @research [
    {"a ticket id", ~r/\bresearch-[a-z0-9]{2,4}(\.[0-9]+)*/},
    {"a research document",
     ~r/\b([Dd]esign|build-plan|GLOSSARY|upstream-feedback)\.md\b|\b[Bb]uild plan\b/},
    {"a build step label", ~r/\b(S[0-9]{1,2}(\.[0-9]+)?|R[1-8]|X[1-3]|A[1-5]|U1)\b/},
    {"a build step label in a module name", ~r/\b[SRXAU][0-9]+(\.[0-9]+)?[A-Z][a-z]/},
    {"a design section or item number", ~r/\b([Ss]ections?|[Ii]tems?) [0-9]+(\.[0-9]+)*\b/}
  ]
  @decision {"a decision number", ~r/\bADR[\s-]*[0-9]{1,4}\b|docs\/adr\/[0-9]{4}/}

  test "no tracked text file points into the research repository" do
    hits =
      for path <- tracked_text_files(),
          {line, number} <- path |> File.read!() |> String.split("\n") |> Enum.with_index(1),
          {kind, pattern} <- patterns(path),
          Regex.match?(pattern, without_allowed(line)) do
        "#{path}:#{number}: #{kind}: #{String.trim(line)}"
      end

    assert hits == [], """
    #{length(hits)} line(s) point into the research repository. Write the reason in words \
    instead (see the comment at the top of #{Path.relative_to(__ENV__.file, @root)}):

    #{Enum.join(hits, "\n")}
    """
  end

  # The line test cannot see a decision number that a line break splits ("ADR" at the end of
  # one line, the number at the start of the next), so this test reads each whole file.
  test "no decision number is split over two lines" do
    hits =
      for path <- tracked_text_files(),
          not String.starts_with?(path, "docs/adr/"),
          Regex.match?(~r/\bADR[ \t-]*\n[ \t>*-]*[0-9]{1,4}\b/, File.read!(path)),
          do: path

    assert hits == [], """
    #{length(hits)} file(s) name a decision by its number over a line break. Write the \
    reason in words instead:

    #{Enum.join(hits, "\n")}
    """
  end

  test "no tracked path holds a build step label" do
    hits =
      for path <- tracked_paths(),
          Regex.match?(~r/(^|\/|_)[srxauSRXAU][0-9]+(\.[0-9]+)?(_|\.|\/|$)/, path),
          do: path

    assert hits == [], """
    #{length(hits)} tracked path(s) hold a build step label. Name the file by what it does:

    #{Enum.join(hits, "\n")}
    """
  end

  defp without_allowed(line), do: Enum.reduce(@allowed, line, &String.replace(&2, &1, ""))

  defp patterns("docs/adr/" <> _), do: @research
  defp patterns(_path), do: [@decision | @research]

  defp tracked_paths do
    {out, 0} = System.cmd("git", ["ls-files", "-z"], cd: @root)
    String.split(out, <<0>>, trim: true)
  end

  defp tracked_text_files do
    tracked_paths()
    |> Enum.reject(&(&1 in @exempt))
    |> Enum.map(&Path.join(@root, &1))
    |> Enum.filter(&(File.regular?(&1) and String.valid?(File.read!(&1))))
    |> Enum.map(&Path.relative_to(&1, @root))
  end
end
