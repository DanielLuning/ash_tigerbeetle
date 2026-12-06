defmodule AshTigerBeetle.ReadTest do
  # The read form of AshTigerBeetle.Account, AshTigerBeetle.Transfer and
  # AshTigerBeetle.AccountBalance: ids as UUID strings, a zero pending_id, user_data_128,
  # ledger or code as nil, flags as a list. A record that is read and sent again gives the
  # same event, so TigerBeetle answers exists.
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.{Account, AccountBalance, Client, ID, Read, Transfer}
  alias AshTigerBeetle.Test.Ledger.Wallet
  alias AshTigerBeetle.Type.ID, as: IDType

  defp run(action, args),
    do: Wallet |> Ash.ActionInput.for_action(action, args) |> Ash.run_action()

  defp read_transfer(id) do
    {:ok, [record]} = Client.lookup_transfers([IDType.to_wire(id)])
    Read.transfer(record)
  end

  defp read_account(id) do
    {:ok, [record]} = Client.lookup_accounts([IDType.to_wire(id)])
    Read.account(record)
  end

  test "an Account reads with ids as strings, flags as a list and zero as nil" do
    ledger = fresh_ledger()
    id = ID.generate()

    # The flags are given out of TigerBeetle's order; linked needs a next event.
    {:ok, [%{status: :created}, %{status: :created}]} =
      run(:create_accounts, %{
        accounts: [
          %{id: id, ledger: ledger, code: 7, user_data_64: 0, flags: [:history, :linked]},
          %{id: ID.generate(), ledger: ledger, code: 7}
        ]
      })

    assert %Account{
             id: ^id,
             ledger: ^ledger,
             code: 7,
             user_data_128: nil,
             user_data_64: 0,
             user_data_32: 0,
             debits_posted: 0,
             flags: [:linked, :history],
             timestamp: timestamp
           } = read_account(id)

    assert timestamp > 0
  end

  test "a Transfer reads with every field; a missing pending_id and user_data_128 are nil" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)
    id = ID.generate()
    data = ID.generate()

    {:ok, [%{status: :created}]} =
      run(:create_transfers, %{
        transfers: [
          %{
            id: id,
            debit_account_id: a,
            credit_account_id: b,
            amount: 5,
            ledger: ledger,
            code: 3,
            user_data_128: data,
            user_data_64: 64,
            user_data_32: 32
          }
        ]
      })

    assert %Transfer{
             id: ^id,
             debit_account_id: ^a,
             credit_account_id: ^b,
             amount: 5,
             pending_id: nil,
             user_data_128: ^data,
             user_data_64: 64,
             user_data_32: 32,
             timeout: 0,
             ledger: ^ledger,
             code: 3,
             flags: []
           } = read_transfer(id)

    plain = ID.generate()

    {:ok, [%{status: :created}]} =
      run(:create_transfers, %{
        transfers: [
          %{
            id: plain,
            debit_account_id: a,
            credit_account_id: b,
            amount: 1,
            ledger: ledger,
            code: 3
          }
        ]
      })

    assert %Transfer{user_data_128: nil, pending_id: nil} = read_transfer(plain)
  end

  test "a read Transfer with timestamp nil, sent again, gives exists; also a post" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)
    pending = ID.generate()
    post = ID.generate()

    {:ok, [%{status: :created}, %{status: :created}]} =
      run(:create_transfers, %{
        transfers: [
          %{
            id: pending,
            debit_account_id: a,
            credit_account_id: b,
            amount: 4,
            ledger: ledger,
            code: 2,
            flags: [:pending],
            timeout: 3600
          },
          %{id: post, pending_id: pending, amount: 4, flags: [:post_pending_transfer]}
        ]
      })

    read = [read_transfer(pending), read_transfer(post)]
    assert [%Transfer{pending_id: nil}, %Transfer{pending_id: ^pending}] = read

    # Unchanged, the stored timestamp is refused before TigerBeetle looks at the id.
    assert {:ok, [%{status: :timestamp_must_be_zero}, %{status: :timestamp_must_be_zero}]} =
             run(:create_transfers, %{transfers: read})
             |> then(fn {:ok, results} -> {:ok, Enum.map(results, &Map.take(&1, [:status]))} end)

    # With timestamp nil, the read records pass the list argument and match the stored ones.
    again = Enum.map(read, &%{&1 | timestamp: nil})

    assert {:ok, [%{status: :exists}, %{status: :exists}]} =
             run(:create_transfers, %{transfers: again})
  end

  test "a read Account with timestamp nil, sent again, gives exists; balances do not matter" do
    ledger = fresh_ledger()
    id = account!(ledger)
    other = account!(ledger)

    {:ok, [%{status: :created}]} =
      run(:create_transfers, %{
        transfers: [
          %{
            id: ID.generate(),
            debit_account_id: other,
            credit_account_id: id,
            amount: 2,
            ledger: ledger,
            code: 1
          }
        ]
      })

    read = read_account(id)
    assert %Account{credits_posted: 2} = read

    assert {:ok, [%{status: :timestamp_must_be_zero}]} =
             run(:create_accounts, %{accounts: [read]})

    # TigerBeetle finds the stored Account before it checks the balances, so the read
    # balances pass. A new id with a balance gets credits_posted_must_be_zero.
    assert {:ok, [%{status: :exists}]} =
             run(:create_accounts, %{accounts: [%{read | timestamp: nil}]})

    assert {:ok, [%{status: :credits_posted_must_be_zero}]} =
             run(:create_accounts, %{accounts: [%{read | timestamp: nil, id: ID.generate()}]})
  end

  test "an AccountBalance reads the four balances and the timestamp" do
    ledger = fresh_ledger()
    a = account!(ledger, %TigerBeetlex.AccountFlags{history: true})
    b = account!(ledger)

    {:ok, [%{status: :created, timestamp: timestamp}]} =
      run(:create_transfers, %{
        transfers: [
          %{
            id: ID.generate(),
            debit_account_id: a,
            credit_account_id: b,
            amount: 9,
            ledger: ledger,
            code: 1
          }
        ]
      })

    {:ok, [balance]} =
      Client.get_account_balances(%TigerBeetlex.AccountFilter{
        account_id: IDType.to_wire(a),
        limit: 10,
        flags: %TigerBeetlex.AccountFilterFlags{debits: true, credits: true}
      })

    assert %AccountBalance{
             debits_pending: 0,
             debits_posted: 9,
             credits_pending: 0,
             credits_posted: 0,
             timestamp: ^timestamp
           } = Read.account_balance(balance)
  end
end
