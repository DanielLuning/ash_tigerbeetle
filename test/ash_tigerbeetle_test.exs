defmodule AshTigerBeetleTest do
  use ExUnit.Case
  doctest AshTigerBeetle

  test "greets the world" do
    assert AshTigerBeetle.hello() == :world
  end
end
