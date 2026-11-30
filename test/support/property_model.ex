defmodule AshTigerBeetle.Test.PropertyModel do
  @moduledoc false
  # The model-based property suite (design.md section 13, item 15; build plan S6,
  # research-6je.6). PropEr generates command sequences; each command goes through Ash on
  # the Wallet test resource. After each command, the records that the command touched are
  # read back with a raw tigerbeetlex connection (no AshTigerBeetle.Client), so a read-path
  # defect cannot hide a write-path defect.
  #
  # The checks:
  #
  #   * Each reply entry (id, status, timestamp) agrees with the raw lookup: `created` only
  #     for an id that the model did not store, `exists` only for one that it did, with the
  #     stored timestamp.
  #   * An event that an error names (its index, or its chain range) is not stored when its
  #     id was new; a stored record never changes.
  #   * The events of a failed request that no error names were stored (the request went
  #     out), and events of a request that was never sent are not stored.
  #   * A Postgres row exists, with its deposit, only when its action succeeded.
  #   * After the run, the balances of each Account agree with the model's Transfers.
  #   * Chain retries and id reuse are predicted exactly (design.md section 6, item 10;
  #     ADR 0007). The oracle is TigerBeetle itself, never AshTigerBeetle.Exists: each
  #     stored event of the retry is sent alone through raw tigerbeetlex (a linked event
  #     with a dummy terminator that cannot be created), and TigerBeetle's status for it is
  #     the expected one. A raw send of a stored id creates nothing.
  #
  # Ids, the ledger and every amount that depends on the state are made when a command
  # runs, not in the generator: the replica keeps its data across runs and shrinks, so a
  # generated id would be sent again by a shrink. Commands name earlier objects by index;
  # an index is taken modulo the list it names, and a command with nothing to name is
  # skipped (and counted as skipped).
  #
  # Not in the model, by decision (research-6je.6, 2026-11-30): Ash bulk support (bulk is
  # refused, ADR 0008; research-6je.26), the retry of a saved row through a create action
  # (research-6je.29), and the prediction of the statuses of new events (only their
  # consistency with the database is checked).

  use PropCheck
  use PropCheck.StateM

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.Test.Ledger.Wallet
  alias AshTigerBeetle.Type.ID
  alias TigerBeetlex.Connection

  require Ash.Query

  @key :ash_tigerbeetle_property
  @amount_max Bitwise.bsl(1, 128) - 1
  @zero <<0::128>>

  # The outcomes that must each occur in some run, so no rule goes untested.
  @required [
    :accounts_created,
    :account_chain_created,
    :account_retry_exists,
    :account_retry_changed,
    :wallet_opened,
    :wallet_open_refused,
    :hold_opened,
    :topped_up,
    :top_up_retry_refused,
    :closed,
    :posted_hold,
    :voided_hold,
    :hold_resolution_refused,
    :list_stored,
    :list_partly_refused,
    :chain_stored,
    :chain_failed,
    :chain_open,
    :retry_exists,
    :retry_changed_first,
    :retry_changed_later,
    :retry_reused_id,
    :retry_cause_in_middle,
    :retry_with_post_max,
    :retry_with_void_zero,
    :retry_after_post,
    :later_amount_changed,
    :later_post_max_same,
    :later_post_max_changed,
    :later_void_zero_same,
    :later_void_zero_changed,
    :bulk_create_refused,
    :bulk_update_refused
  ]

  def required, do: @required

  ## Run state (process dictionary; reset before each run)

  def reset(conn) do
    Process.put(@key, %{
      conn: conn,
      ledger: Enum.random(1_000..4_000_000_000),
      plain: [],
      limited: [],
      account_batches: [],
      holds: [],
      wallets: %{},
      wallet_order: [],
      batches: [],
      stored: %{},
      outcomes: [],
      problems: []
    })
  end

  def run_state, do: Process.get(@key)
  defp update(fun), do: Process.put(@key, fun.(run_state()))
  defp outcome(name), do: update(&%{&1 | outcomes: [name | &1.outcomes]})

  defp problem(text) do
    update(&%{&1 | problems: [text | &1.problems]})
    false
  end

  ## The state machine (generator side: counts only)

  def initial_state, do: %{accounts: 0, transfers: 0}

  def command(%{accounts: n}) when n < 2,
    do: {:call, __MODULE__, :open_accounts, [account_specs(), boolean()]}

  def command(_state) do
    frequency([
      {2, {:call, __MODULE__, :open_accounts, [account_specs(), boolean()]}},
      {2, {:call, __MODULE__, :retry_accounts, [nat(), account_variant()]}},
      {3,
       {:call, __MODULE__, :open_wallet, [nat(), amount(), frequency([{5, false}, {1, true}])]}},
      {3, {:call, __MODULE__, :hold_wallet, [nat(), amount()]}},
      {3,
       {:call, __MODULE__, :top_up, [nat(), nat(), amount(), frequency([{1, false}, {1, true}])]}},
      {2, {:call, __MODULE__, :close, [nat(), nat()]}},
      {3, {:call, __MODULE__, :post_hold, [nat(), post_amount()]}},
      {2, {:call, __MODULE__, :void_hold, [nat()]}},
      {6,
       {:call, __MODULE__, :transfers, [path(), groups(), frequency([{6, false}, {1, true}])]}},
      # A list of plain single events: each one alone, all valid.
      {2, {:call, __MODULE__, :transfers, [path(), plain_singles(), false]}},
      {6, {:call, __MODULE__, :retry, [nat(), path(), variant(), field()]}},
      {6,
       {:call, __MODULE__, :chain_retry,
        [
          oneof([:plain, :post_max, :void_zero, :pending_posted]),
          frequency([{3, :same}, {3, :change_later}, {1, variant()}]),
          frequency([{3, :amount}, {1, field()}]),
          path()
        ]}},
      {2, {:call, __MODULE__, :bulk, [oneof([:create, :update]), nat()]}}
    ])
  end

  def precondition(_state, _call), do: true

  def next_state(state, _result, {:call, _, :open_accounts, _}),
    do: %{state | accounts: state.accounts + 1}

  def next_state(state, _result, {:call, _, :transfers, _}),
    do: %{state | transfers: state.transfers + 1}

  def next_state(state, _result, _call), do: state

  # Each command checked what it did; a problem fails the step, so the history shows it.
  def postcondition(_state, _call, result), do: result == :ok

  ## Generators

  defp account_specs, do: non_empty(list(frequency([{4, :plain}, {1, :limited}])))
  defp account_variant, do: oneof([:same, :code, :user_data_64, :user_data_32, :ledger, :flags])
  defp amount, do: integer(1, 50)
  defp path, do: oneof([:generic, :fund_many])

  defp post_amount, do: oneof([:max, :exact, :partial, :too_much])

  defp groups, do: let(gs <- non_empty(list(group())), do: Enum.take(gs, 5))

  defp group do
    frequency([
      {2, let(e <- plain_event(), do: [e])},
      {3, let(es <- non_empty(list(event())), do: Enum.take(es, 4))}
    ])
  end

  defp plain_event, do: {:plain, nat(), nat(), amount(), :plain}

  defp plain_singles, do: let(es <- vector(3, plain_event()), do: Enum.map(es, &[&1]))

  defp event do
    frequency([
      {6, {:plain, nat(), nat(), amount(), oneof([:plain, :to_limited, :from_limited])}},
      {3, {:pending, nat(), nat(), amount()}},
      {3, {:post, nat(), post_amount()}},
      {2, {:void, nat(), oneof([:zero, :exact])}},
      {1, {:bad, oneof([:missing_debit, :missing_credit, :same_accounts, :missing_pending])}}
    ])
  end

  defp variant,
    do:
      frequency([
        {3, :same},
        {2, :change_first},
        {3, :change_later},
        {2, :reuse_first},
        {2, :prepend}
      ])

  defp field,
    do:
      oneof([
        :amount,
        :user_data_128,
        :user_data_64,
        :user_data_32,
        :code,
        :ledger,
        :timeout,
        :debit_account_id
      ])

  ## Commands: Accounts

  def open_accounts(specs, linked?) do
    s = run_state()

    accounts =
      specs
      |> Enum.with_index()
      |> Enum.map(fn {spec, i} ->
        linked = linked? and i < length(specs) - 1

        %{
          id: AshTigerBeetle.ID.generate(),
          ledger: s.ledger,
          code: 1,
          user_data_64: i,
          flags:
            if(spec == :limited, do: [:debits_must_not_exceed_credits], else: []) ++
              if(linked, do: [:linked], else: [])
        }
      end)

    reply =
      send_and_check(:generic, [{:account, accounts}], fn ->
        run_generic(:create_accounts, :accounts, accounts)
      end)

    if match?({:ok, _}, reply) do
      for {spec, a} <- Enum.zip(specs, accounts) do
        key = if spec == :limited, do: :limited, else: :plain
        update(&Map.update!(&1, key, fn list -> list ++ [a.id] end))
      end

      update(&%{&1 | account_batches: &1.account_batches ++ [accounts]})
      outcome(:accounts_created)
      if linked? and length(specs) > 1, do: outcome(:account_chain_created)
    end

    done()
  end

  def retry_accounts(i, variant) do
    case pick(run_state().account_batches, i) do
      nil ->
        skipped(:retry_accounts)

      accounts ->
        changed =
          if variant == :same,
            do: accounts,
            else: List.update_at(accounts, -1, &change_account(&1, variant))

        prediction = predict(:account, changed)

        send_and_check(
          :generic,
          [{:account, changed}],
          fn -> run_generic(:create_accounts, :accounts, changed) end,
          prediction
        )

        if variant == :same,
          do: outcome(:account_retry_exists),
          else: outcome(:account_retry_changed)

        done()
    end
  end

  defp change_account(a, :code), do: %{a | code: 2}
  defp change_account(a, :user_data_64), do: %{a | user_data_64: a.user_data_64 + 100}
  defp change_account(a, :user_data_32), do: Map.put(a, :user_data_32, 9)
  defp change_account(a, :ledger), do: %{a | ledger: a.ledger + 1}

  defp change_account(a, :flags) do
    if :credits_must_not_exceed_debits in a.flags,
      do: %{a | flags: a.flags -- [:credits_must_not_exceed_debits]},
      else: %{a | flags: a.flags ++ [:credits_must_not_exceed_debits]}
  end

  ## Commands: Wallet rows (the changes on create, update and destroy actions)

  def open_wallet(from, deposit, missing_from?) do
    case pick(run_state().plain, from) do
      nil ->
        skipped(:open_wallet)

      from_id ->
        from_id = if missing_from?, do: AshTigerBeetle.ID.generate(), else: from_id
        s = run_state()

        changeset =
          Ash.Changeset.for_create(Wallet, :open, %{
            ledger: s.ledger,
            deposit: deposit,
            from_account_id: from_id
          })
          |> Ash.Changeset.force_change_attributes(%{
            id: AshTigerBeetle.ID.generate(),
            account_id: AshTigerBeetle.ID.generate()
          })

        %{id: id, account_id: account_id} = changeset.attributes

        account = %{id: account_id, ledger: s.ledger, code: 10, flags: []}

        transfer = %{
          id: id,
          debit_account_id: from_id,
          credit_account_id: account_id,
          amount: deposit,
          ledger: s.ledger,
          code: 1,
          user_data_64: 42
        }

        reply =
          send_and_check(:row, [{:account, [account]}, {:transfer, [transfer]}], fn ->
            Ash.create(changeset)
          end)

        row_after(id, reply, %{deposit: deposit, account_id: account_id, hold: false})

        if missing_from?,
          do: expect_error(reply, :wallet_open_refused),
          else: expect_ok(reply, :wallet_opened)

        done()
    end
  end

  def hold_wallet(from, deposit) do
    case pick(run_state().plain, from) do
      nil ->
        skipped(:hold_wallet)

      from_id ->
        s = run_state()

        changeset =
          Ash.Changeset.for_create(Wallet, :hold, %{
            ledger: s.ledger,
            deposit: deposit,
            from_account_id: from_id
          })
          |> Ash.Changeset.force_change_attributes(%{
            id: AshTigerBeetle.ID.generate(),
            account_id: AshTigerBeetle.ID.generate()
          })

        %{id: id, account_id: account_id} = changeset.attributes
        account = %{id: account_id, ledger: s.ledger, code: 10, flags: []}

        transfer = %{
          id: id,
          debit_account_id: from_id,
          credit_account_id: account_id,
          amount: deposit,
          ledger: s.ledger,
          code: 2,
          flags: [:pending],
          timeout: 3600,
          user_data_128: account_id,
          user_data_32: 5
        }

        reply =
          send_and_check(:row, [{:account, [account]}, {:transfer, [transfer]}], fn ->
            Ash.create(changeset)
          end)

        row_after(id, reply, %{deposit: deposit, account_id: account_id, hold: true})

        if match?({:ok, _}, reply) do
          update(&%{&1 | holds: &1.holds ++ [id]})
          outcome(:hold_opened)
        end

        done()
    end
  end

  def top_up(w, from, amount, reuse?) do
    s = run_state()

    # A reuse needs a wallet with a top-up to reuse.
    filter = if reuse?, do: &(&1[:top_ups] not in [nil, []]), else: & &1

    with %{} = wallet <- pick_wallet(w, filter),
         from_id when not is_nil(from_id) <- pick(s.plain, from) do
      {transfer_id, retry?} =
        case {reuse?, wallet[:top_ups]} do
          {true, [last | _]} -> {last, true}
          _ -> {AshTigerBeetle.ID.generate(), false}
        end

      new_deposit = wallet.deposit + amount

      transfer = %{
        id: transfer_id,
        debit_account_id: from_id,
        credit_account_id: wallet.account_id,
        amount: amount,
        ledger: s.ledger,
        code: 3,
        user_data_64: new_deposit
      }

      record = wallet_record(wallet.id)

      reply =
        send_and_check(:row, [{:transfer, [transfer]}], fn ->
          record
          |> Ash.Changeset.for_update(:top_up, %{
            transfer_id: transfer_id,
            from_account_id: from_id,
            amount: amount
          })
          |> Ash.update()
        end)

      case reply do
        {:ok, _} ->
          update_wallet(
            wallet.id,
            &Map.merge(&1, %{deposit: new_deposit, top_ups: [transfer_id | &1[:top_ups] || []]})
          )

          if retry?,
            do: problem("a top-up retry with a new deposit succeeded"),
            else: outcome(:topped_up)

        {:error, _} ->
          if retry?, do: outcome(:top_up_retry_refused)
      end

      check_row(wallet.id)
      done()
    else
      _ -> skipped(:top_up)
    end
  end

  def close(w, to) do
    s = run_state()

    with %{} = wallet <- pick_wallet(w, &(not &1.hold)),
         to_id when not is_nil(to_id) <- pick(s.plain, to) do
      transfer_id = AshTigerBeetle.ID.generate()

      transfer = %{
        id: transfer_id,
        debit_account_id: wallet.account_id,
        credit_account_id: to_id,
        amount: wallet.deposit,
        ledger: s.ledger,
        code: 4
      }

      record = wallet_record(wallet.id)

      reply =
        send_and_check(:row, [{:transfer, [transfer]}], fn ->
          record
          |> Ash.Changeset.for_destroy(:close, %{transfer_id: transfer_id, to_account_id: to_id})
          |> Ash.destroy(return_destroyed?: true)
        end)

      if match?({:ok, _}, reply) do
        update(fn st ->
          %{
            st
            | wallets: Map.delete(st.wallets, wallet.id),
              wallet_order: st.wallet_order -- [wallet.id]
          }
        end)

        outcome(:closed)
      end

      check_row(wallet.id)
      done()
    else
      _ -> skipped(:close)
    end
  end

  def post_hold(w, amount_kind) do
    with %{} = wallet <- pick_wallet(w, & &1.hold) do
      amount =
        case amount_kind do
          :max -> @amount_max
          :exact -> wallet.deposit
          :partial -> max(wallet.deposit - 1, 0)
          :too_much -> wallet.deposit + 1
        end

      post = %{
        id: AshTigerBeetle.ID.generate(),
        pending_id: wallet.id,
        amount: amount,
        flags: [:post_pending_transfer]
      }

      record = wallet_record(wallet.id)

      reply =
        send_and_check(:row, [{:transfer, [post]}], fn ->
          record
          |> Ash.Changeset.for_update(:post_hold, %{post_id: post.id, amount: amount})
          |> Ash.update()
        end)

      if match?({:ok, _}, reply),
        do: outcome(:posted_hold),
        else: outcome(:hold_resolution_refused)

      check_row(wallet.id)
      done()
    else
      _ -> skipped(:post_hold)
    end
  end

  def void_hold(w) do
    with %{} = wallet <- pick_wallet(w, & &1.hold) do
      void = %{
        id: AshTigerBeetle.ID.generate(),
        pending_id: wallet.id,
        amount: 0,
        flags: [:void_pending_transfer]
      }

      record = wallet_record(wallet.id)

      reply =
        send_and_check(:row, [{:transfer, [void]}], fn ->
          record
          |> Ash.Changeset.for_update(:void_hold, %{void_id: void.id})
          |> Ash.update()
        end)

      if match?({:ok, _}, reply),
        do: outcome(:voided_hold),
        else: outcome(:hold_resolution_refused)

      check_row(wallet.id)
      done()
    else
      _ -> skipped(:void_hold)
    end
  end

  ## Commands: lists and chains

  def transfers(path, groups, open?) do
    s = run_state()

    if s.plain == [] do
      skipped(:transfers)
    else
      events =
        groups
        |> Enum.with_index()
        |> Enum.flat_map(fn {group, gi} ->
          last_group? = gi == length(groups) - 1

          group
          |> Enum.map(&build_event(&1, s))
          |> Enum.with_index()
          |> Enum.map(fn {event, i} ->
            linked? = i < length(group) - 1 or (open? and last_group?)
            if linked?, do: Map.update(event, :flags, [:linked], &[:linked | &1]), else: event
          end)
        end)

      reply = send_transfers(path, events)

      for e <- events,
          :pending in (e[:flags] || []),
          stored?(:transfer, e.id),
          do: update(&%{&1 | holds: &1.holds ++ [e.id]})

      if Enum.any?(groups, &(length(&1) > 1)) or open? do
        case reply do
          {:ok, _} -> outcome(:chain_stored)
          {:error, errors} -> chain_outcomes(errors)
        end
      end

      # A list: two or more events that are not linked; each succeeds or fails alone.
      singles = for {e, i} <- Enum.with_index(events), single?(events, i), do: e

      if length(singles) >= 2 do
        case reply do
          {:ok, _} ->
            outcome(:list_stored)

          {:error, _} ->
            if Enum.any?(singles, &stored?(:transfer, &1.id)), do: outcome(:list_partly_refused)
        end
      end

      update(&%{&1 | batches: &1.batches ++ [events]})
      done()
    end
  end

  # Event i is a group of its own: it is not linked, and the event before it is not linked.
  defp single?(events, i) do
    linked? = fn e -> :linked in (e[:flags] || []) end
    not linked?.(Enum.at(events, i)) and (i == 0 or not linked?.(Enum.at(events, i - 1)))
  end

  defp chain_outcomes(errors) do
    if Enum.any?(errors, &(&1.status == :linked_event_chain_open)), do: outcome(:chain_open)
    if Enum.any?(errors, &(&1.chain != nil)), do: outcome(:chain_failed)
  end

  def retry(i, path, variant, field) do
    s = run_state()

    # Only batches with a stored event: a retry of a batch that stored nothing predicts nothing.
    stored_batches =
      Enum.filter(s.batches, fn events -> Enum.any?(events, &stored?(:transfer, &1.id)) end)

    case pick(stored_batches, i) do
      nil ->
        skipped(:retry)

      events ->
        events = vary(events, variant, field, s)
        prediction = predict(:transfer, events)
        send_transfers(path, events, prediction)
        retry_outcomes(events, variant, prediction)
        done()
    end
  end

  # A valid two-event chain, sent and then retried at once with a variant. The second event
  # (after the cause) is a plain Transfer, a post with AMOUNT_MAX or a void with amount 0:
  # the rules of the lookup apply only after the cause, and a random batch reaches these
  # cases too rarely (break check, research-6je.6.7).
  def chain_retry(tail, variant, field, path) do
    s = run_state()

    with true <- length(s.plain) >= 2,
         {:ok, last} <- chain_tail(tail, s) do
      chain = [Map.put(fresh_plain(s), :flags, [:linked]), last]

      case send_transfers(path, chain) do
        {:ok, _} ->
          update(&%{&1 | batches: &1.batches ++ [chain]})
          outcome(:chain_stored)
          if tail == :pending_posted, do: post_pending(last)
          events = vary(chain, variant, field, s)
          prediction = predict(:transfer, events)
          send_transfers(path, events, prediction)
          retry_outcomes(events, variant, prediction)

          case {tail, variant, field} do
            {:plain, :change_later, :amount} -> outcome(:later_amount_changed)
            {:post_max, :same, _} -> outcome(:later_post_max_same)
            {:post_max, :change_later, :amount} -> outcome(:later_post_max_changed)
            {:void_zero, :same, _} -> outcome(:later_void_zero_same)
            {:void_zero, :change_later, :amount} -> outcome(:later_void_zero_changed)
            _ -> :ok
          end

        {:error, _} ->
          outcome({:skipped, :chain_retry_refused})
      end

      done()
    else
      _ -> skipped(:chain_retry)
    end
  end

  defp post_pending(pending) do
    post = %{
      id: AshTigerBeetle.ID.generate(),
      pending_id: pending.id,
      amount: @amount_max,
      flags: [:post_pending_transfer]
    }

    send_transfers(:generic, [post])
  end

  defp chain_tail(:plain, s), do: {:ok, %{fresh_plain(s) | amount: 5}}

  # A pending Transfer in the chain itself; it is posted before the retry (a retry after
  # the state changed, design.md section 6, item 10).
  defp chain_tail(:pending_posted, s),
    do: {:ok, Map.merge(fresh_plain(s), %{amount: 9, code: 2, flags: [:pending]})}

  # A hold of its own, stored first, so the post or void is valid.
  defp chain_tail(kind, s) do
    hold = Map.merge(fresh_plain(s), %{amount: 9, code: 2, flags: [:pending], user_data_64: 11})

    case send_transfers(:generic, [hold]) do
      {:ok, _} ->
        update(&%{&1 | holds: &1.holds ++ [hold.id]})

        {:ok,
         if(kind == :post_max,
           do: %{
             id: AshTigerBeetle.ID.generate(),
             pending_id: hold.id,
             amount: @amount_max,
             flags: [:post_pending_transfer]
           },
           else: %{
             id: AshTigerBeetle.ID.generate(),
             pending_id: hold.id,
             amount: 0,
             flags: [:void_pending_transfer]
           }
         )}

      {:error, _} ->
        :error
    end
  end

  defp retry_outcomes(events, variant, prediction) do
    predicted = Enum.reject(prediction, &(&1.expect == :none))

    if predicted != [] do
      case variant do
        :same ->
          if Enum.any?(predicted, &match?({:entries, _}, &1.expect)), do: outcome(:retry_exists)

        :change_first ->
          if Enum.any?(predicted, &(&1.first_stored? and match?({:errors, _}, &1.expect))),
            do: outcome(:retry_changed_first)

        :change_later ->
          if Enum.any?(predicted, &changed_later?/1), do: outcome(:retry_changed_later)

        :reuse_first ->
          if Enum.any?(predicted, &reused?/1), do: outcome(:retry_reused_id)

        :prepend ->
          if Enum.any?(predicted, &(not &1.first_stored?)), do: outcome(:retry_cause_in_middle)
      end

      stored_events = for g <- predicted, idx <- g.range, do: Enum.at(events, idx)

      if Enum.any?(
           stored_events,
           &(post?(&1) and &1.amount == @amount_max and stored?(:transfer, &1.id))
         ),
         do: outcome(:retry_with_post_max)

      if Enum.any?(stored_events, &(void?(&1) and &1.amount == 0 and stored?(:transfer, &1.id))),
        do: outcome(:retry_with_void_zero)

      if Enum.any?(stored_events, &pending_now_resolved?/1), do: outcome(:retry_after_post)
    end
  end

  defp changed_later?(g),
    do:
      match?({:errors, errors} when errors != [], g.expect) and
        Enum.any?(elem(g.expect, 1), &(&1.status not in [:linked_event_failed]))

  defp reused?(g),
    do:
      match?({:errors, _}, g.expect) and
        Enum.any?(elem(g.expect, 1), &(&1.status == :linked_event_failed))

  # A stored pending Transfer of the retried batch that a later command posted or voided.
  defp pending_now_resolved?(e) do
    :pending in (e[:flags] || []) and
      Enum.any?(run_state().stored, fn
        {{:transfer, _}, %{record: r}} -> r.pending_id == ID.to_wire(e.id)
        _ -> false
      end)
  end

  defp vary(events, :same, _field, _s), do: events

  defp vary(events, :change_first, field, s) do
    {first, rest} = first_chain(events)
    [change_event(hd(first), field, s) | tl(first)] ++ rest
  end

  defp vary(events, :change_later, field, s) do
    {first, rest} = first_chain(events)

    case first do
      [_] -> List.update_at(events, -1, &change_event(&1, field, s))
      _ -> List.update_at(first, -1, &change_event(&1, field, s)) ++ rest
    end
  end

  defp vary(events, :reuse_first, _field, s) do
    {first, rest} = first_chain(events)

    case first do
      [only] ->
        # One event: reuse its id at the head of a new chain.
        [Map.update(only, :flags, [:linked], &Enum.uniq([:linked | &1])), fresh_plain(s)] ++ rest

      [head | tail] ->
        fresh =
          Enum.map(tail, fn e ->
            Map.put(
              fresh_plain(s),
              :flags,
              if(:linked in (e[:flags] || []), do: [:linked], else: [])
            )
          end)

        [head | fresh] ++ rest
    end
  end

  defp vary(events, :prepend, _field, s) do
    [Map.put(fresh_plain(s), :flags, [:linked]) | events]
  end

  # The first group (a chain, or one event) and the rest of the batch.
  defp first_chain(events) do
    n = Enum.find_index(events, &(:linked not in (&1[:flags] || []))) || length(events) - 1
    Enum.split(events, n + 1)
  end

  defp change_event(e, :amount, _s), do: %{e | amount: change_amount(e.amount)}

  defp change_event(e, :user_data_128, _s),
    do: Map.put(e, :user_data_128, AshTigerBeetle.ID.generate())

  defp change_event(e, :user_data_64, _s), do: Map.put(e, :user_data_64, 7)
  defp change_event(e, :user_data_32, _s), do: Map.put(e, :user_data_32, 3)
  defp change_event(e, :code, _s), do: Map.put(e, :code, 99)
  defp change_event(e, :ledger, s), do: Map.put(e, :ledger, s.ledger + 1)
  defp change_event(e, :timeout, _s), do: Map.put(e, :timeout, 60)

  defp change_event(e, :debit_account_id, s) do
    case Enum.reject(s.plain, &(&1 == e[:debit_account_id])) do
      [] -> %{e | amount: change_amount(e.amount)}
      [other | _] -> Map.put(e, :debit_account_id, other)
    end
  end

  defp change_amount(@amount_max), do: 1
  defp change_amount(0), do: 1
  defp change_amount(a), do: a + 1

  defp fresh_plain(s) do
    [a, b | _] = rotate(s.plain)

    %{
      id: AshTigerBeetle.ID.generate(),
      debit_account_id: a,
      credit_account_id: b,
      amount: 1,
      ledger: s.ledger,
      code: 1
    }
  end

  defp rotate([single]), do: [single, single]
  defp rotate(list), do: list

  defp build_event({:plain, d, c, amount, shape}, s) do
    {debit, credit} =
      case {shape, s.limited} do
        {:to_limited, [_ | _]} -> {pick(s.plain, d), pick(s.limited, c)}
        {:from_limited, [_ | _]} -> {pick(s.limited, d), pick(s.plain, c)}
        _ -> two_different(s.plain, d, c)
      end

    %{
      id: AshTigerBeetle.ID.generate(),
      debit_account_id: debit,
      credit_account_id: credit,
      amount: amount,
      ledger: s.ledger,
      code: 1
    }
  end

  defp build_event({:pending, d, c, amount}, s) do
    {debit, credit} = two_different(s.plain, d, c)

    %{
      id: AshTigerBeetle.ID.generate(),
      debit_account_id: debit,
      credit_account_id: credit,
      amount: amount,
      ledger: s.ledger,
      code: 2,
      flags: [:pending]
    }
  end

  defp build_event({:post, h, kind}, s) do
    case pick(s.holds, h) do
      nil ->
        build_event({:bad, :missing_pending}, s)

      pending_id ->
        pending_amount = pending_amount(pending_id)

        amount =
          case kind do
            :max -> @amount_max
            :exact -> pending_amount
            :partial -> max(pending_amount - 1, 0)
            :too_much -> pending_amount + 1
          end

        %{
          id: AshTigerBeetle.ID.generate(),
          pending_id: pending_id,
          amount: amount,
          flags: [:post_pending_transfer]
        }
    end
  end

  defp build_event({:void, h, kind}, s) do
    case pick(s.holds, h) do
      nil ->
        build_event({:bad, :missing_pending}, s)

      pending_id ->
        amount = if kind == :zero, do: 0, else: pending_amount(pending_id)

        %{
          id: AshTigerBeetle.ID.generate(),
          pending_id: pending_id,
          amount: amount,
          flags: [:void_pending_transfer]
        }
    end
  end

  defp build_event({:bad, kind}, s) do
    [a | _] = s.plain

    base = %{
      id: AshTigerBeetle.ID.generate(),
      debit_account_id: a,
      credit_account_id: a,
      amount: 1,
      ledger: s.ledger,
      code: 1
    }

    case kind do
      :missing_debit ->
        %{base | debit_account_id: AshTigerBeetle.ID.generate(), credit_account_id: a}

      :missing_credit ->
        %{base | credit_account_id: AshTigerBeetle.ID.generate()}

      :same_accounts ->
        base

      :missing_pending ->
        %{
          id: base.id,
          pending_id: AshTigerBeetle.ID.generate(),
          amount: 1,
          flags: [:post_pending_transfer]
        }
    end
  end

  defp pending_amount(pending_id) do
    case run_state().stored[{:transfer, ID.to_wire(pending_id)}] do
      %{record: r} -> r.amount
      nil -> 1
    end
  end

  defp two_different([only], _d, _c), do: {only, only}

  defp two_different(list, d, c) do
    a = pick(list, d)
    b = pick(list -- [a], c)
    {a, b}
  end

  defp send_transfers(path, events, prediction \\ []) do
    case path do
      :generic ->
        send_and_check(
          :generic,
          [{:transfer, events}],
          fn -> run_generic(:create_transfers, :transfers, events) end,
          prediction
        )

      :fund_many ->
        s = run_state()

        changeset =
          Ash.Changeset.for_create(Wallet, :fund_many, %{
            ledger: s.ledger,
            deposit: 1,
            transfers: events
          })
          |> Ash.Changeset.force_change_attributes(%{
            id: AshTigerBeetle.ID.generate(),
            account_id: AshTigerBeetle.ID.generate()
          })

        id = changeset.attributes.id

        reply =
          send_and_check(:row, [{:transfer, events}], fn -> Ash.create(changeset) end, prediction)

        row_after(id, reply, %{
          deposit: 1,
          account_id: changeset.attributes.account_id,
          hold: false,
          list: true
        })

        reply
    end
  end

  ## Commands: Ash bulk (refused, ADR 0008)

  def bulk(:create, from) do
    case pick(run_state().plain, from) do
      nil ->
        skipped(:bulk)

      from_id ->
        s = run_state()
        inputs = for d <- 1..2, do: %{ledger: s.ledger, deposit: d, from_account_id: from_id}
        before = rows_on_ledger(s.ledger)
        result = Ash.bulk_create(inputs, Wallet, :open, return_errors?: true)

        cond do
          not bulk_refused?(result) -> problem("bulk create was not refused: #{inspect(result)}")
          rows_on_ledger(s.ledger) != before -> problem("a refused bulk create wrote rows")
          true -> outcome(:bulk_create_refused)
        end

        done()
    end
  end

  def bulk(:update, w) do
    s = run_state()

    with %{} = wallet <- pick_wallet(w, & &1),
         [from_id | _] <- s.plain do
      transfer_id = AshTigerBeetle.ID.generate()

      result =
        Wallet
        |> Ash.Query.filter(id == ^wallet.id)
        |> Ash.bulk_update(
          :top_up,
          %{transfer_id: transfer_id, from_account_id: from_id, amount: 1},
          return_errors?: true,
          strategy: [:atomic, :stream]
        )

      cond do
        not bulk_refused?(result) ->
          problem("bulk update was not refused: #{inspect(result)}")

        raw_lookup(:transfer, transfer_id) != nil ->
          problem("a refused bulk update stored its Transfer")

        true ->
          outcome(:bulk_update_refused)
      end

      check_row(wallet.id)
      done()
    else
      _ -> skipped(:bulk)
    end
  end

  defp bulk_refused?(%Ash.BulkResult{status: :error, errors: [_ | _] = errors}),
    do:
      Enum.all?(errors, fn e ->
        flatten(e) |> Enum.any?(&match?(%Error.BulkNotSupported{}, &1))
      end)

  defp bulk_refused?(_), do: false

  ## The shared check of one command

  defp run_generic(action, argument, events) do
    Wallet |> Ash.ActionInput.for_action(action, %{argument => events}) |> Ash.run_action()
  end

  # `requests`: the requests the command can send, in hook order. `fun` runs the action.
  # Returns the reply as {:ok, %{kind => entries}} or {:error, [tb errors]}.
  defp send_and_check(shape, requests, fun, prediction \\ []) do
    before =
      MapSet.new(
        for {kind, events} <- requests, e <- events, stored?(kind, e.id), do: {kind, e.id}
      )

    reply =
      case {shape, fun.()} do
        {:generic, {:ok, entries}} ->
          [{kind, _}] = requests
          {:ok, %{kind => entries}}

        {:row, {:ok, record}} ->
          {:ok,
           %{
             account: record.__metadata__[:tigerbeetle_accounts] || [],
             transfer: record.__metadata__[:tigerbeetle_transfers] || []
           }}

        {_, {:error, error}} ->
          {:error, flatten(error)}
      end

    case reply do
      {:ok, by_kind} ->
        for {kind, events} <- requests, do: check_entries(kind, events, by_kind[kind], before)

      {:error, errors} ->
        check_errors(requests, errors, before)
    end

    if shape == :row, do: check_no_orphans(requests, reply, before)

    check_prediction(prediction, reply)

    case reply do
      {:ok, by_kind} -> {:ok, by_kind}
      {:error, errors} -> {:error, Enum.filter(errors, &tb_error?/1)}
    end
  end

  # The wanted behaviour (Daniel, 2026-11-30; research-6je.43): a row action never leaves a
  # stored event without its row. If the action returned an error (its row rolled back), it
  # stored no new event. Today the extension breaks this for an unlinked list argument with a
  # refused event, and for two changes on one action where the second is refused.
  defp check_no_orphans(requests, {:error, _}, before) do
    orphans =
      for {kind, events} <- requests,
          e <- events,
          not MapSet.member?(before, {kind, e.id}),
          stored?(kind, e.id),
          do: {kind, e.id}

    if orphans != [],
      do: problem("the row rolled back, but these new events are stored: #{inspect(orphans)}")
  end

  defp check_no_orphans(_requests, {:ok, _}, _before), do: :ok

  defp check_entries(kind, events, entries, before) do
    if length(entries) != length(events) do
      problem(
        "#{kind}: #{length(events)} events, #{length(entries)} entries: #{inspect(entries)}"
      )
    else
      for {e, entry} <- Enum.zip(events, entries) do
        cond do
          entry.id != e.id ->
            problem("entry #{inspect(entry)} for event #{inspect(e.id)}")

          entry.status == :created and MapSet.member?(before, {kind, e.id}) ->
            problem("#{kind} #{inspect(e.id)}: created, but it was stored before")

          entry.status == :created ->
            learn(kind, e, entry.timestamp)

          entry.status == :exists and not MapSet.member?(before, {kind, e.id}) ->
            problem("#{kind} #{inspect(e.id)}: exists, but the model never stored it")

          entry.status == :exists ->
            stored = run_state().stored[{kind, ID.to_wire(e.id)}]

            if entry.timestamp != stored.timestamp,
              do:
                problem(
                  "#{kind} #{inspect(e.id)}: exists with timestamp #{entry.timestamp}, stored #{stored.timestamp}"
                )

            unchanged(kind, e.id)

          true ->
            problem("#{kind} #{inspect(e.id)}: unknown entry status #{inspect(entry)}")
        end
      end
    end
  end

  defp check_errors(requests, errors, before) do
    tb = Enum.filter(errors, &tb_error?/1)
    failed_kind = tb |> Enum.map(&error_kind/1) |> Enum.uniq()

    failed_at =
      case failed_kind do
        [kind] -> Enum.find_index(requests, fn {k, _} -> k == kind end)
        [] -> -1
        _ -> problem("errors of two kinds in one action: #{inspect(tb)}")
      end

    for {{kind, events}, r} <- Enum.with_index(requests) do
      covered =
        if r == failed_at,
          do: tb |> Enum.flat_map(&Enum.to_list(&1.chain || &1.index..&1.index)) |> MapSet.new(),
          else: MapSet.new()

      for {e, i} <- Enum.with_index(events) do
        was = MapSet.member?(before, {kind, e.id})

        cond do
          was -> unchanged(kind, e.id)
          failed_at == -1 or r > failed_at or MapSet.member?(covered, i) -> absent(kind, e.id)
          true -> learn(kind, e, nil)
        end
      end
    end
  end

  # A newly stored event: it must be in TigerBeetle with the fields it was sent with.
  defp learn(kind, e, timestamp) do
    case raw_lookup(kind, e.id) do
      nil ->
        problem("#{kind} #{inspect(e.id)} reported stored, but TigerBeetle does not have it")

      record ->
        if timestamp && record.timestamp != timestamp,
          do:
            problem(
              "#{kind} #{inspect(e.id)}: entry timestamp #{timestamp}, stored #{record.timestamp}"
            )

        case field_mismatch(kind, to_raw(kind, e), record) do
          [] ->
            :ok

          fields ->
            problem("#{kind} #{inspect(e.id)} stored with other fields #{inspect(fields)}")
        end

        update(
          &put_in(&1, [:stored, {kind, ID.to_wire(e.id)}], %{
            record: record,
            timestamp: record.timestamp
          })
        )
    end
  end

  defp unchanged(kind, id) do
    %{record: model} = run_state().stored[{kind, ID.to_wire(id)}]

    case raw_lookup(kind, id) do
      nil ->
        problem("#{kind} #{inspect(id)} disappeared")

      ^model ->
        :ok

      other when kind == :account ->
        if strip_balances(other) == strip_balances(model),
          do: :ok,
          else: problem("account #{inspect(id)} changed")

      other ->
        problem("#{kind} #{inspect(id)} changed: #{inspect(other)}")
    end
  end

  defp absent(kind, id) do
    if raw_lookup(kind, id) != nil,
      do: problem("#{kind} #{inspect(id)} was refused or not sent, but TigerBeetle has it")
  end

  defp strip_balances(a),
    do: %{a | debits_pending: 0, debits_posted: 0, credits_pending: 0, credits_posted: 0}

  # The fields of the stored record that differ from the input. A post or void takes a
  # zero field from its pending Transfer; its amount follows the AMOUNT_MAX and void rules.
  defp field_mismatch(:account, input, stored) do
    for f <- [:id, :ledger, :code, :user_data_128, :user_data_64, :user_data_32, :flags],
        Map.fetch!(input, f) != Map.fetch!(stored, f),
        do: f
  end

  defp field_mismatch(:transfer, input, stored) do
    if input.flags.post_pending_transfer or input.flags.void_pending_transfer do
      %{record: pending} = run_state().stored[{:transfer, input.pending_id}] || %{record: nil}

      if pending == nil do
        [:pending_id]
      else
        inherited =
          for f <- [
                :debit_account_id,
                :credit_account_id,
                :ledger,
                :code,
                :user_data_128,
                :user_data_64,
                :user_data_32
              ],
              expected =
                if(zero?(Map.fetch!(input, f)),
                  do: Map.fetch!(pending, f),
                  else: Map.fetch!(input, f)
                ),
              expected != Map.fetch!(stored, f),
              do: f

        expected_amount =
          cond do
            input.flags.void_pending_transfer -> pending.amount
            input.amount == @amount_max -> pending.amount
            true -> input.amount
          end

        own =
          for f <- [:id, :pending_id, :flags, :timeout],
              Map.fetch!(input, f) != Map.fetch!(stored, f),
              do: f

        own ++ inherited ++ if(expected_amount != stored.amount, do: [:amount], else: [])
      end
    else
      for f <- [
            :id,
            :debit_account_id,
            :credit_account_id,
            :amount,
            :pending_id,
            :user_data_128,
            :user_data_64,
            :user_data_32,
            :timeout,
            :ledger,
            :code,
            :flags
          ],
          Map.fetch!(input, f) != Map.fetch!(stored, f),
          do: f
    end
  end

  defp zero?(v), do: v in [0, @zero]

  ## Predictions for retries (TigerBeetle as the oracle)

  # For each group of the batch whose first or second event is stored, the expected result
  # of the extension (design.md section 6, item 10; ADR 0007):
  #   * the cause is the first stored event (TigerBeetle reaches it first; earlier events of
  #     a predicted group are new, valid plain Transfers between plain Accounts, so they
  #     would be created and do not fail on their own);
  #   * a cause whose own status is not `exists` gives one error, the cause, with the range;
  #   * a cause `exists` is settled by the lookup: the events before it are
  #     linked_event_failed; each later event is linked_event_failed when not stored, and
  #     TigerBeetle's own status for it otherwise. All `exists` with the cause first is a
  #     success: every event `exists`, with its stored timestamp.
  defp predict(kind, events) do
    events
    |> Enum.with_index()
    |> groups_of()
    |> Enum.map(fn group ->
      range = elem(hd(group), 1)..elem(List.last(group), 1)
      stored_at = Enum.find_index(group, fn {e, _} -> stored?(kind, e.id) end)
      first_stored? = stored_at == 0
      base = %{range: range, first_stored?: first_stored?}

      cond do
        stored_at == nil ->
          Map.put(base, :expect, :none)

        stored_at > 0 and
            not Enum.all?(Enum.take(group, stored_at), fn {e, _} -> new_valid_plain?(kind, e) end) ->
          Map.put(base, :expect, :none)

        length(group) == 1 ->
          [{e, i}] = group
          status = oracle(kind, e)

          expect =
            if status == :exists,
              do: {:entries, [{i, stored_timestamp(kind, e.id)}]},
              else: {:errors, [%{index: i, status: status, chain: nil}]}

          Map.put(base, :expect, expect)

        true ->
          {cause, cause_i} = Enum.at(group, stored_at)
          cause_status = oracle(kind, cause)

          expect =
            if cause_status != :exists do
              {:errors, [%{index: cause_i, status: cause_status, chain: range}]}
            else
              verdicts =
                Enum.map(group, fn {e, i} ->
                  cond do
                    i < cause_i -> {i, :linked_event_failed}
                    i == cause_i -> {i, :exists}
                    not stored?(kind, e.id) -> {i, :linked_event_failed}
                    true -> {i, oracle(kind, e)}
                  end
                end)

              if first_stored? and Enum.all?(verdicts, &(elem(&1, 1) == :exists)) do
                {:entries, for({e, i} <- group, do: {i, stored_timestamp(kind, e.id)})}
              else
                {:errors,
                 for(
                   {i, st} <- verdicts,
                   st != :exists,
                   do: %{index: i, status: st, chain: range}
                 )}
              end
            end

          Map.put(base, :expect, expect)
      end
    end)
  end

  defp groups_of(indexed) do
    {groups, current} =
      Enum.reduce(indexed, {[], []}, fn {e, _} = item, {groups, current} ->
        current = [item | current]

        if :linked in (e[:flags] || []),
          do: {groups, current},
          else: {[Enum.reverse(current) | groups], []}
      end)

    groups = if current == [], do: groups, else: [Enum.reverse(current) | groups]
    Enum.reverse(groups)
  end

  defp new_valid_plain?(:transfer, e) do
    s = run_state()

    not stored?(:transfer, e.id) and e[:debit_account_id] in s.plain and
      e[:credit_account_id] in s.plain and
      e.debit_account_id != e.credit_account_id and e.amount > 0 and
      (e[:flags] || []) -- [:linked] == [] and e[:ledger] == s.ledger
  end

  defp new_valid_plain?(:account, _e), do: false

  defp stored_timestamp(kind, id), do: run_state().stored[{kind, ID.to_wire(id)}].timestamp

  # TigerBeetle's status for a stored event sent alone. A linked event goes first in a
  # two-event chain whose terminator cannot be created (debit = credit, an unknown id);
  # the chain fails on the stored event, so nothing is created.
  defp oracle(kind, e) do
    raw = to_raw(kind, e)
    conn = run_state().conn

    if raw_lookup(kind, e.id) == nil,
      do: raise("oracle on an event that is not stored: #{inspect(e)}")

    batch =
      if raw.flags.linked,
        do: [raw, terminator(kind)],
        else: [raw]

    {:ok, [%{status: status} | _]} =
      case kind do
        :transfer -> Connection.create_transfers(conn, batch)
        :account -> Connection.create_accounts(conn, batch)
      end

    status
  end

  defp terminator(:transfer) do
    [a | _] = run_state().plain
    a = ID.to_wire(a)

    %TigerBeetlex.Transfer{
      id: TigerBeetlex.ID.generate(),
      debit_account_id: a,
      credit_account_id: a,
      amount: 1,
      ledger: run_state().ledger,
      code: 1
    }
  end

  # An Account with ledger 0 cannot be created (ledger_must_not_be_zero).
  defp terminator(:account),
    do: %TigerBeetlex.Account{id: TigerBeetlex.ID.generate(), ledger: 0, code: 1}

  defp check_prediction(prediction, reply) do
    for %{expect: expect, range: range} <- prediction, expect != :none do
      case {expect, reply} do
        {{:entries, expected}, {:ok, by_kind}} ->
          entries = by_kind |> Map.values() |> Enum.find(&(&1 != []))

          for {i, ts} <- expected do
            case Enum.at(entries || [], i) do
              %{status: :exists, timestamp: ^ts} ->
                :ok

              other ->
                problem(
                  "event #{i}: predicted exists with the stored timestamp #{ts}, got #{inspect(other)}"
                )
            end
          end

        {{:entries, _}, {:error, errors}} ->
          case in_range(errors, range) do
            [] ->
              :ok

            got ->
              problem(
                "group #{inspect(range)}: predicted a success (a true retry), got #{inspect(summary(got))}"
              )
          end

        {{:errors, expected}, {:ok, _}} ->
          problem("group #{inspect(range)}: predicted #{inspect(expected)}, got a success")

        {{:errors, expected}, {:error, errors}} ->
          got = errors |> in_range(range) |> summary()

          if Enum.sort_by(got, & &1.index) != Enum.sort_by(expected, & &1.index),
            do:
              problem(
                "group #{inspect(range)}: predicted #{inspect(expected)}, got #{inspect(got)}"
              )
      end
    end
  end

  defp in_range(errors, range), do: Enum.filter(errors, &(tb_error?(&1) and &1.index in range))

  defp summary(errors),
    do: Enum.map(errors, &%{index: &1.index, status: &1.status, chain: &1.chain})

  ## Rows

  defp row_after(id, reply, wallet) do
    case reply do
      {:ok, _} ->
        update(fn st ->
          wallets = Map.put(st.wallets, id, Map.put(wallet, :id, id))
          order = if wallet[:list], do: st.wallet_order, else: st.wallet_order ++ [id]
          %{st | wallets: wallets, wallet_order: order}
        end)

      {:error, _} ->
        :ok
    end

    check_row(id)
  end

  defp check_row(id) do
    expected = run_state().wallets[id]

    case {Wallet |> Ash.Query.filter(id == ^id) |> Ash.read!(), expected} do
      {[], nil} ->
        :ok

      {[row], %{deposit: d}} when row.deposit == d ->
        :ok

      {rows, exp} ->
        problem("row #{inspect(id)}: expected #{inspect(exp)}, found #{inspect(rows)}")
    end
  end

  defp rows_on_ledger(ledger), do: Wallet |> Ash.Query.filter(ledger == ^ledger) |> Ash.count!()

  defp wallet_record(id), do: Wallet |> Ash.Query.filter(id == ^id) |> Ash.read_one!()

  defp pick_wallet(i, filter) do
    s = run_state()
    candidates = Enum.filter(s.wallet_order, &filter.(s.wallets[&1]))
    if id = pick(candidates, i), do: s.wallets[id]
  end

  defp update_wallet(id, fun), do: update(&%{&1 | wallets: Map.update!(&1.wallets, id, fun)})

  ## After the run: balances

  def check_balances do
    s = run_state()
    accounts = for {{:account, id}, _} <- s.stored, do: id

    expected =
      Map.new(
        accounts,
        &{&1, %{debits_pending: 0, debits_posted: 0, credits_pending: 0, credits_posted: 0}}
      )

    expected =
      s.stored
      |> Enum.filter(&match?({{:transfer, _}, _}, &1))
      |> Enum.sort_by(fn {_, %{timestamp: ts}} -> ts end)
      |> Enum.reduce(expected, fn {_, %{record: t}}, acc -> apply_transfer(t, acc, s.stored) end)

    {:ok, records} = Connection.lookup_accounts(s.conn, accounts)

    for r <- records do
      got = Map.take(r, [:debits_pending, :debits_posted, :credits_pending, :credits_posted])
      want = expected[r.id]

      if got != want,
        do:
          problem(
            "account #{inspect(ID.from_wire(r.id))}: balances #{inspect(got)}, model #{inspect(want)}"
          )
    end

    if length(records) != length(accounts),
      do: problem("#{length(accounts) - length(records)} accounts missing")

    run_state().problems
  end

  defp apply_transfer(t, acc, stored) do
    cond do
      t.flags.post_pending_transfer or t.flags.void_pending_transfer ->
        %{record: p} = stored[{:transfer, t.pending_id}]
        posted = if t.flags.post_pending_transfer, do: t.amount, else: 0

        acc
        |> add(t.debit_account_id, :debits_pending, -p.amount)
        |> add(t.credit_account_id, :credits_pending, -p.amount)
        |> add(t.debit_account_id, :debits_posted, posted)
        |> add(t.credit_account_id, :credits_posted, posted)

      t.flags.pending ->
        acc
        |> add(t.debit_account_id, :debits_pending, t.amount)
        |> add(t.credit_account_id, :credits_pending, t.amount)

      true ->
        acc
        |> add(t.debit_account_id, :debits_posted, t.amount)
        |> add(t.credit_account_id, :credits_posted, t.amount)
    end
  end

  defp add(acc, id, field, amount),
    do: Map.update!(acc, id, &Map.update!(&1, field, fn v -> v + amount end))

  ## Building blocks

  defp done do
    case run_state().problems do
      [] -> :ok
      problems -> {:problems, Enum.reverse(problems)}
    end
  end

  defp skipped(name) do
    outcome({:skipped, name})
    done()
  end

  defp expect_ok({:ok, _}, name), do: outcome(name)

  defp expect_ok({:error, errors}, name),
    do: problem("#{name}: expected a success, got #{inspect(summary(errors))}")

  defp expect_error({:error, _}, name), do: outcome(name)
  defp expect_error({:ok, _}, name), do: problem("#{name}: expected an error, got a success")

  defp pick([], _i), do: nil
  defp pick(list, i), do: Enum.at(list, rem(i, length(list)))

  defp stored?(kind, id), do: Map.has_key?(run_state().stored, {kind, ID.to_wire(id)})

  defp raw_lookup(kind, id) do
    conn = run_state().conn

    reply =
      case kind do
        :transfer -> Connection.lookup_transfers(conn, [ID.to_wire(id)])
        :account -> Connection.lookup_accounts(conn, [ID.to_wire(id)])
      end

    case reply do
      {:ok, [record]} -> record
      {:ok, []} -> nil
    end
  end

  defp post?(e), do: :post_pending_transfer in (e[:flags] || [])
  defp void?(e), do: :void_pending_transfer in (e[:flags] || [])

  defp tb_error?(e), do: match?(%Error.CreateTransfer{}, e) or match?(%Error.CreateAccount{}, e)
  defp error_kind(%Error.CreateTransfer{}), do: :transfer
  defp error_kind(%Error.CreateAccount{}), do: :account

  defp flatten(%{errors: errors}) when is_list(errors), do: Enum.flat_map(errors, &flatten/1)
  defp flatten(error), do: [error]

  # The tigerbeetlex struct of an input map, as TigerBeetle reads it (a missing field is 0).
  defp to_raw(:transfer, e) do
    %TigerBeetlex.Transfer{
      id: ID.to_wire(e.id),
      debit_account_id: ID.to_wire(e[:debit_account_id]),
      credit_account_id: ID.to_wire(e[:credit_account_id]),
      amount: e.amount,
      pending_id: ID.to_wire(e[:pending_id]),
      user_data_128: ID.to_wire(e[:user_data_128]),
      user_data_64: e[:user_data_64] || 0,
      user_data_32: e[:user_data_32] || 0,
      timeout: e[:timeout] || 0,
      ledger: e[:ledger] || 0,
      code: e[:code] || 0,
      flags: struct(TigerBeetlex.TransferFlags, Enum.map(e[:flags] || [], &{&1, true}))
    }
  end

  defp to_raw(:account, e) do
    %TigerBeetlex.Account{
      id: ID.to_wire(e.id),
      user_data_128: ID.to_wire(e[:user_data_128]),
      user_data_64: e[:user_data_64] || 0,
      user_data_32: e[:user_data_32] || 0,
      ledger: e.ledger,
      code: e.code,
      flags: struct(TigerBeetlex.AccountFlags, Enum.map(e[:flags] || [], &{&1, true}))
    }
  end
end
