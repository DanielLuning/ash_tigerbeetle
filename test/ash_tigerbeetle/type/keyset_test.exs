defmodule AshTigerBeetle.Type.KeysetTest do
  # A keyset is the sort values of a record. With no `config :ash, :keyset_signing_secret`,
  # Ash writes a keyset as JSON, and only for a sort on types that cast their embedded form
  # back from untrusted input (the callback `cast_from_untrusted_embedded/2`). For any other
  # type the keyset is nil: a keyset page cannot go on, and a stream by keyset reads its
  # first batch again and again. Each type of the extension implements the callback, and
  # accepts there only its embedded form, because the client can send any keyset back.
  use AshTigerBeetle.Test.DataCase, async: true

  require Ash.Query

  alias AshTigerBeetle.Test.Ledger.{NamedWallet, Wallet}
  alias AshTigerBeetle.Test.Names
  alias AshTigerBeetle.Type.{Amount, ID, Unsigned32, Unsigned64}

  # Every page of the query, two records at a time, each page after the keyset of the last
  # record of the page before.
  defp read_all_pages(query, page \\ [], read \\ []) do
    %{results: results, more?: more?} = Ash.read!(query, page: [limit: 2] ++ page)
    read = read ++ results

    if more?,
      do: read_all_pages(query, [after: List.last(results).__metadata__.keyset], read),
      else: read
  end

  defp open_wallet!(ledger, from, deposit) do
    Wallet
    |> Ash.Changeset.for_create(:open, %{ledger: ledger, deposit: deposit, from_account_id: from})
    |> Ash.create!()
  end

  describe "a keyset page" do
    test "goes on by the id" do
      ledger = fresh_ledger()
      from = account!(ledger)
      ids = for deposit <- 1..5, do: open_wallet!(ledger, from, deposit).id

      read =
        Wallet
        |> Ash.Query.filter(id in ^ids)
        |> Ash.Query.sort(:id)
        |> read_all_pages()

      assert Enum.map(read, & &1.id) == Enum.sort(ids)
    end

    test "goes on by an amount" do
      ledger = fresh_ledger()
      from = account!(ledger)
      # The keyset holds an amount as a string: these sort differently as strings.
      ids = for deposit <- [100, 9, 2, 11, 10], do: open_wallet!(ledger, from, deposit).id

      read =
        Wallet
        |> Ash.Query.filter(id in ^ids)
        |> Ash.Query.sort([:deposit, :id])
        |> read_all_pages()

      assert Enum.map(read, & &1.deposit) == [2, 9, 10, 11, 100]
    end

    test "goes on by a named type" do
      ids =
        for ledger <- [:usd, :sek, :eur, :usd, :eur] do
          from = account!(Names.Ledger.integer!(ledger))

          NamedWallet
          |> Ash.Changeset.for_create(:open, %{ledger: ledger, deposit: 1, from_account_id: from})
          |> Ash.create!()
          |> Map.fetch!(:id)
        end

      read =
        NamedWallet
        |> Ash.Query.filter(id in ^ids)
        |> Ash.Query.sort([:ledger, :id])
        |> read_all_pages()

      # The sort is by the integer in the column: eur 901, usd 902, sek 903.
      assert Enum.map(read, & &1.ledger) == [:eur, :eur, :usd, :usd, :sek]
    end
  end

  describe "the cast of a keyset value" do
    test "an id is only the string of 36 characters" do
      id = AshTigerBeetle.ID.generate()

      assert Ash.Type.cast_from_untrusted_embedded(ID, id, []) == {:ok, id}
      assert Ash.Type.cast_from_untrusted_embedded(ID, String.upcase(id), []) == {:ok, id}

      for value <- [1, ID.to_integer(id), String.duplicate("z", 36), "", true, [id], %{}] do
        refute match?({:ok, _}, Ash.Type.cast_from_untrusted_embedded(ID, value, []))
      end
    end

    test "an amount is only a string of decimal digits in range" do
      assert Ash.Type.cast_from_untrusted_embedded(Amount, "5", []) == {:ok, 5}

      for value <- [5, 5.0, "-1", "1.0", " 5", "", String.duplicate("9", 40), [], %{}] do
        refute match?({:ok, _}, Ash.Type.cast_from_untrusted_embedded(Amount, value, []))
      end
    end

    test "a named type is only an integer in range, never a name" do
      assert Ash.Type.cast_from_untrusted_embedded(Names.Ledger, 901, []) == {:ok, :eur}
      assert Ash.Type.cast_from_untrusted_embedded(Names.Ledger, 77, []) == {:ok, 77}

      for value <- [0, -1, 4_294_967_296, "eur", "901", 901.0, [], %{}] do
        refute match?({:ok, _}, Ash.Type.cast_from_untrusted_embedded(Names.Ledger, value, []))
      end
    end

    test "an unsigned integer is only an integer in range" do
      for {type, max} <- [{Unsigned32, 4_294_967_295}, {Unsigned64, 18_446_744_073_709_551_615}] do
        assert Ash.Type.cast_from_untrusted_embedded(type, 0, []) == {:ok, 0}
        assert Ash.Type.cast_from_untrusted_embedded(type, max, []) == {:ok, max}

        for value <- [-1, max + 1, "1", 1.0, [], %{}] do
          refute match?({:ok, _}, Ash.Type.cast_from_untrusted_embedded(type, value, []))
        end
      end
    end
  end
end
