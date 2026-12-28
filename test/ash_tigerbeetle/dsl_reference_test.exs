defmodule AshTigerBeetle.DslReferenceTest do
  # The DSL reference page is generated from the extension, which copies entities of Ash.
  # Ash's texts link to Ash's guides by their path in Ash's repository; on this package's
  # page such a link is broken, so the extension rewrites it. `mix docs` warns about a
  # broken link, but CI does not build the docs, so this test watches the page.
  use ExUnit.Case, async: true

  @page "documentation/dsls/DSL-AshTigerBeetle.Resource.md"

  test "the page has no link to a path of Ash's repository" do
    refute File.read!(@page) =~ "](/documentation/"
  end
end
