defmodule AshTigerBeetle.TestHelpersTest do
  use ExUnit.Case, async: true

  import AshTigerBeetle.Test

  alias AshTigerBeetle.ID

  @zero_id "00000000-0000-0000-0000-000000000000"

  defp ledger, do: Enum.random(1_000..4_000_000_000)

  test "ensure_replica!/0 passes against the test replica" do
    assert ensure_replica!() == :ok
  end

  test "create_accounts!/1 and create_transfers!/1 take keyword lists and need every id" do
    l = ledger()
    [a, b, t] = [ID.generate(), ID.generate(), ID.generate()]

    create_accounts!([
      [id: a, ledger: l, code: 1],
      [id: b, ledger: l, code: 1, flags: [:history]]
    ])

    create_transfers!([
      [id: t, debit_account_id: a, credit_account_id: b, amount: 9, ledger: l, code: 2]
    ])

    p = ID.generate()

    create_transfers!([
      [
        id: p,
        debit_account_id: a,
        credit_account_id: b,
        amount: 1,
        ledger: l,
        code: 2,
        flags: [:pending],
        timeout: 60
      ]
    ])

    assert_transfer(p, flags: [:pending], timeout: 60)

    assert_account(b, credits_posted: 9, flags: [:history], ledger: l)

    assert_transfer(t,
      amount: 9,
      debit_account_id: a,
      credit_account_id: b,
      pending_id: @zero_id
    )

    assert_raise ArgumentError, ~r/needs an id/, fn ->
      create_accounts!([[ledger: l, code: 1]])
    end

    assert_raise ArgumentError, ~r/every transfer needs an amount/, fn ->
      create_transfers!([
        [id: ID.generate(), debit_account_id: a, credit_account_id: b, ledger: l, code: 2]
      ])
    end

    z = ID.generate()

    create_transfers!([
      [id: z, debit_account_id: a, credit_account_id: b, amount: 0, ledger: l, code: 2]
    ])

    assert_transfer(z, amount: 0)

    assert_raise RuntimeError, ~r/did not create every account: \[\{0, :exists\}\]/, fn ->
      create_accounts!([[id: a, ledger: l, code: 1]])
    end
  end

  test "assert_account/2 fails with a diff, and when the Account does not exist" do
    l = ledger()
    a = ID.generate()
    create_accounts!([[id: a, ledger: l, code: 1]])

    error = assert_raise ExUnit.AssertionError, fn -> assert_account(a, code: 2, ledger: l) end
    assert error.left == %{code: 1, ledger: l}
    assert error.right == %{code: 2, ledger: l}

    assert_raise ExUnit.AssertionError, ~r/does not exist/, fn ->
      assert_account(ID.generate(), code: 1)
    end
  end

  test "refute_account/1 and refute_transfer/1" do
    l = ledger()
    a = ID.generate()
    refute_account(a)
    refute_transfer(a)
    create_accounts!([[id: a, ledger: l, code: 1]])

    assert_raise ExUnit.AssertionError, ~r/expected no TigerBeetle account/, fn ->
      refute_account(a)
    end
  end

  test "assert_tigerbeetle_calls/2 counts this process and its tasks, and returns the result" do
    l = ledger()
    a = ID.generate()

    result =
      assert_tigerbeetle_calls(
        [create_accounts: 1, lookup_accounts: 2, lookup_transfers: 1],
        fn ->
          create_accounts!([[id: a, ledger: l, code: 1]])
          Task.async(fn -> assert_account(a, code: 1) end) |> Task.await()
          refute_transfer(ID.generate())
          assert_account(a, ledger: l)
          :done
        end
      )

    assert result == :done
  end

  test "assert_tigerbeetle_calls/2 ignores unrelated processes and fails on a mismatch" do
    assert_tigerbeetle_calls([], fn ->
      wire = AshTigerBeetle.Type.ID.to_wire(ID.generate())
      spawn(fn -> AshTigerBeetle.Client.lookup_accounts([wire]) end)
      Process.sleep(100)
    end)

    error =
      assert_raise ExUnit.AssertionError, fn ->
        assert_tigerbeetle_calls([create_accounts: 1], fn -> refute_account(ID.generate()) end)
      end

    assert error.left == %{lookup_accounts: 1}
    assert error.right == %{create_accounts: 1}

    # The message says which side is which.
    assert error.message =~ "The calls that ran (left): %{lookup_accounts: 1}"
    assert error.message =~ "The expected calls (right): %{create_accounts: 1}"
  end

  test "assert_tigerbeetle_calls/2 refuses a name that is no operation, before the block runs" do
    assert_raise ArgumentError, ~r/\[:lookup_account\] is no TigerBeetle operation/, fn ->
      assert_tigerbeetle_calls([lookup_account: 1], fn -> flunk("the block ran") end)
    end

    # A count of 0 with a wrong name is refused too.
    assert_raise ArgumentError, ~r/\[:create_transfer\] is no TigerBeetle operation/, fn ->
      assert_tigerbeetle_calls([create_transfer: 0], fn -> :ok end)
    end
  end
end
