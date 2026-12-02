defmodule AshTigerBeetle.Test.PropertyModel do
  @moduledoc false
  # The model-based property suite (design.md section 13, item 15; build plan S6,
  # research-6je.6). PropEr generates command sequences; each command goes through Ash on
  # the Wallet test resource. After each command, the records that the command touched are
  # read back with a raw tigerbeetlex connection (no AshTigerBeetle.Client), so a read-path
  # defect cannot hide a write-path defect.
  #
  # The model encodes the DESIGNED behaviour, not today's code (Daniel, 2026-11-30): a
  # property that fails is a design gap or a bug and gets a ticket; the model is never bent
  # to fit the code. A check that fails because of an open ticket goes through `gap/2`,
  # which names the ticket. By default a gap fails the property (CI). With
  # PROPERTY_GAPS=report a gap is only counted, so the rest of the model can be exercised
  # while the ticket is open (development only).
  #
  # The checks:
  #
  #   * Each reply entry (id, status, timestamp) agrees with the raw lookup: `created` only
  #     for an id that the model did not store, `exists` only for one that it did, with the
  #     stored timestamp.
  #   * An error reply (design.md section 6, item 7): one Ash Invalid error that holds the
  #     TigerBeetle errors in index order; each error's id is the id of the event at its
  #     index; `chain` is the model's own group range for a linked event and nil otherwise;
  #     a list source gives the path [argument, index]; a group of new events gives at most
  #     one error; linked_event_chain_open sits on the last event, field flags.
  #   * Generic actions: the events that no error covers were stored (design.md section 6,
  #     item 7). Row actions: a failed action stored no new Transfer (research-6je.43; an
  #     Account left by a rolled-back row is allowed, design.md section 4.4, item 2).
  #   * No hidden partial state (Daniel, 2026-11-30; research-6je.43): a row action sends
  #     several Transfers only as one linked chain, so an unlinked list on a row action is
  #     refused before any request. This is the extension's own requirement; what the app
  #     builds is not modelled.
  #   * A stored record never changes; a refused new event is not stored.
  #   * A Postgres row exists, with its deposit, only when its action succeeded.
  #   * Commands whose input is valid by construction succeed; refusals that the model
  #     builds on purpose come from TigerBeetle and name the event.
  #   * Input that cannot reach its field (a nil amount, a value out of range) is an error
  #     before any request (design.md section 4.2; section 16).
  #   * A resend of a saved row action (its reply was lost) gives TigerBeetle's answer for
  #     the events it sends: `exists` is a success with the stored result, a different
  #     field is an error that names the event and rolls the row back. Whether the resend
  #     is identical, and what it does to the row, is the app's business (Daniel,
  #     2026-11-30; research-6je.29); the test plays the app with `upsert?: true`.
  #   * Chain retries, id reuse and retries of refused events are predicted exactly
  #     (design.md section 6, item 10; ADR 0007; design.md section 9, item 14). The oracle is
  #     TigerBeetle itself, never AshTigerBeetle.Exists: each stored event of the retry is
  #     sent alone through raw tigerbeetlex (a linked event with a dummy terminator that
  #     cannot be created). A raw send of a stored id creates nothing. A refused event is
  #     never sent raw: a transient status gives id_already_failed (the TigerBeetle docs,
  #     research/tigerbeetle/references/tigerbeetle-create-transfers-errors.md#id_already_failed),
  #     a validation status gives the same status again.
  #   * The requests of a retry are counted: one create request, and one lookup only when a
  #     chain's cause is `exists` (ADR 0007).
  #   * Policies (design.md section 4.8; ADR 0005): with an actor on the Payment resource, a
  #     policy refusal is Ash.Error.Forbidden before any request, with no event stored and
  #     no row written; a policy that needs the inserted row refuses every actor with
  #     CannotFilterCreates, and no actor with Forbidden.Policy (Ash 3.38.1); an allowed actor's action is checked like any other.
  #   * After the run, the balances of each Account agree with the model's Transfers.
  #
  # Ids, the ledger and every amount that depends on the state are made when a command
  # runs, not in the generator: the replica keeps its data across runs and shrinks, so a
  # generated id would be sent again by a shrink. Commands name earlier objects by index;
  # an index is taken modulo the list it names, and a command with nothing to name is
  # skipped (and counted as skipped).
  #
  # Not in the model, by decision: Ash bulk support (bulk is refused, ADR 0008;
  # research-6je.26), concurrency (research-6je.47), and the statuses of new
  # events (only their consistency with the database is checked).

  use PropCheck
  use PropCheck.StateM

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.Test.Ledger.{Organization, Payment, Wallet}
  alias AshTigerBeetle.Type.ID
  alias TigerBeetlex.Connection

  require Ash.Query

  @key :ash_tigerbeetle_property
  @amount_max Bitwise.bsl(1, 128) - 1
  @zero <<0::128>>
  # A --development replica takes at most 253 events in one request.
  @lookup_chunk 200

  # TigerBeetle 0.17.9: a later transfer with the same id gets id_already_failed.
  @transient [
    :debit_account_not_found,
    :credit_account_not_found,
    :pending_transfer_not_found,
    :exceeds_credits,
    :exceeds_debits,
    :debit_account_already_closed,
    :credit_account_already_closed
  ]

  # Statuses that depend only on the event itself, not on the state: the identical event
  # fails the same way again (no id is burned).
  @input_only [
    :accounts_must_be_different,
    :ledger_must_not_be_zero,
    :code_must_not_be_zero,
    :id_must_not_be_zero,
    :pending_id_must_be_zero,
    :pending_id_must_not_be_zero,
    :pending_id_must_be_different,
    :timeout_reserved_for_pending_transfer,
    :closing_transfer_must_be_pending,
    :flags_are_mutually_exclusive
  ]

  # The outcomes that must each occur in some run, so no rule goes untested. Each is
  # counted only after the reply confirmed it.
  @required [
    :accounts_created,
    :account_chain_created,
    :account_chain_retry_exists,
    :account_chain_retry_changed,
    :wallet_opened,
    :wallet_open_refused,
    :hold_opened,
    :row_retry_exists,
    :row_retry_changed_refused,
    :topped_up,
    :top_up_retry_refused,
    :closed,
    :close_refused,
    :posted_hold,
    :voided_hold,
    :hold_resolution_refused,
    :list_stored,
    :list_partly_refused,
    :row_list_refused,
    :row_chain_stored,
    :chain_stored,
    :chain_failed,
    :chain_open,
    :retry_exists,
    :retry_changed_first,
    :retry_changed_later,
    :retry_reused_id,
    :retry_cause_in_middle,
    :retry_id_already_failed,
    :retry_validation_again,
    :lookup_post_max,
    :lookup_void_zero,
    :lookup_after_post,
    :lookup_partial_post_max,
    :lookup_post_zero,
    :lookup_post_user_data_zero,
    :lookup_two_fields,
    :lookup_balancing_up,
    :lookup_balancing_down,
    :retry_after_close,
    :imported_retried,
    :amount_zero_stored,
    :input_nil_amount_refused,
    :input_out_of_range_refused,
    :empty_list,
    :bulk_create_refused,
    :bulk_update_refused,
    :policy_row_check_refused,
    :policy_paid,
    :policy_pay_refused,
    :policy_adjusted,
    :policy_adjust_refused,
    :policy_generic_paid,
    :policy_generic_refused
  ]

  # Outcomes that need an open ticket: excluded from the coverage check only when gaps are
  # reported (PROPERTY_GAPS=report).
  @gap_outcomes %{}

  def required do
    if report_gaps?(),
      do: Enum.reject(@required, &Map.has_key?(@gap_outcomes, &1)),
      else: @required
  end

  defp report_gaps?, do: System.get_env("PROPERTY_GAPS") == "report"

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
      org: nil,
      payments: %{},
      payment_order: [],
      batches: [],
      stored: %{},
      failures: %{},
      outcomes: [],
      gaps: [],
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

  # A check that fails because of an open ticket.
  defp gap(ticket, text) do
    if report_gaps?() do
      update(&%{&1 | gaps: [{ticket, text} | &1.gaps]})
      false
    else
      problem("[#{ticket}] #{text}")
    end
  end

  ## The state machine (generator side: counts only)

  # The counts are of calls, not of stored rows: a call that fails still counts (except an
  # open_wallet from a missing Account, which is always refused), and the command it
  # unlocks then records a skip, as before. They only keep the generator from drawing a
  # command whose input cannot exist yet (research-6je.51): a skipped draw tests nothing,
  # and the rare outcomes need the draws. `lists` counts only :transfers calls, although a
  # chain_retry adds a batch too; so :retry can wait a little longer than it must. The
  # measured rates (write_path_property_test.exs) include this.
  def initial_state,
    do: %{accounts: 0, paid: 0, wallets: 0, plain_wallets: 0, holds: 0, top_ups: 0, lists: 0}

  def command(%{accounts: n}) when n < 2,
    do: {:call, __MODULE__, :open_accounts, [account_specs(), boolean()]}

  def command(state) do
    frequency([
      {2, {:call, __MODULE__, :open_accounts, [account_specs(), boolean()]}},
      {2, {:call, __MODULE__, :retry_accounts, [nat(), account_variant()]}},
      {5,
       {:call, __MODULE__, :open_wallet, [nat(), amount(), frequency([{5, false}, {1, true}])]}},
      {4, {:call, __MODULE__, :hold_wallet, [nat(), amount()]}},
      {on(state.wallets, 3), {:call, __MODULE__, :retry_row, [nat(), boolean()]}},
      {on(state.wallets, 6),
       {:call, __MODULE__, :top_up, [nat(), nat(), amount(), top_up_mode(state)]}},
      # The refused close (a missing target Account) is 2 of 5 closes: :close_refused was
      # among the rarest outcomes at 1 of 5.
      {on(state.plain_wallets, 3),
       {:call, __MODULE__, :close, [nat(), nat(), frequency([{3, false}, {2, true}])]}},
      {on(state.holds, 3), {:call, __MODULE__, :post_hold, [nat(), post_amount()]}},
      {on(state.holds, 2), {:call, __MODULE__, :void_hold, [nat()]}},
      {5,
       {:call, __MODULE__, :transfers, [path(), groups(), frequency([{4, false}, {1, true}])]}},
      # A list of plain single events: each one alone, all valid.
      {2, {:call, __MODULE__, :transfers, [path(), plain_singles(), false]}},
      # One chain: the only list shape a row action may send.
      {2, {:call, __MODULE__, :transfers, [path(), one_chain(), false]}},
      {on(state.lists, 5), {:call, __MODULE__, :retry, [nat(), path(), variant(), field()]}},
      {11, {:call, __MODULE__, :chain_retry, [scenario(), path()]}},
      {3,
       {:call, __MODULE__, :failed_retry, [oneof([:transient, :validation]), boolean(), path()]}},
      {2, {:call, __MODULE__, :invalid_input, [oneof([:nil_amount, :out_of_range]), path()]}},
      {1, {:call, __MODULE__, :empty_list, [path()]}},
      {4, {:call, __MODULE__, :bulk, [bulk_kind(state), nat()]}},
      {3,
       {:call, __MODULE__, :pay, [oneof([:pay, :pay_checked]), actor(), nat(), nat(), amount()]}},
      # :adjust needs a stored Payment, which only an owner :pay_checked stores. The
      # generator counts those calls (state.paid) and offers :adjust only after one. The
      # fixed-owner :pay_checked is there so that the two-step outcomes (:policy_adjusted,
      # :policy_adjust_refused) occur in enough runs (research-6je.51); it models no domain.
      {2, {:call, __MODULE__, :pay, [:pay_checked, :owner, nat(), nat(), amount()]}},
      {on(state.paid, 6), {:call, __MODULE__, :adjust, [actor(), nat(), nat(), nat(), amount()]}},
      {2, {:call, __MODULE__, :pay_many, [actor(), nat(), nat(), amount()]}}
    ])
  end

  # PropEr drops an entry of weight 0 (proper_types.erl, weighted_union/1).
  defp on(count, weight), do: if(count > 0, do: weight, else: 0)

  defp top_up_mode(%{top_ups: 0}), do: :new
  defp top_up_mode(_state), do: oneof([:new, :retry_same, :retry_changed])

  defp bulk_kind(%{plain_wallets: 0}), do: :create
  defp bulk_kind(_state), do: oneof([:create, :update])

  def precondition(_state, _call), do: true

  def next_state(state, _result, {:call, _, :open_accounts, _}),
    do: %{state | accounts: state.accounts + 1}

  def next_state(state, _result, {:call, _, :pay, [:pay_checked, :owner | _]}),
    do: %{state | paid: state.paid + 1}

  # A wallet opened from a missing Account is refused, so it does not count.
  def next_state(state, _result, {:call, _, :open_wallet, [_, _, false]}),
    do: %{state | wallets: state.wallets + 1, plain_wallets: state.plain_wallets + 1}

  def next_state(state, _result, {:call, _, :hold_wallet, _}),
    do: %{state | wallets: state.wallets + 1, holds: state.holds + 1}

  def next_state(state, _result, {:call, _, :top_up, [_, _, _, :new]}),
    do: %{state | top_ups: state.top_ups + 1}

  def next_state(state, _result, {:call, _, :transfers, _}),
    do: %{state | lists: state.lists + 1}

  def next_state(state, _result, _call), do: state

  # Each command checked what it did; a problem fails the step, so the history shows it.
  def postcondition(_state, _call, result), do: result == :ok

  ## Generators

  defp account_specs,
    do: let(s <- non_empty(list(frequency([{4, :plain}, {1, :limited}]))), do: Enum.take(s, 6))

  # :same is 3 of 8: :account_chain_retry_exists needs it and a chain (research-6je.51).
  defp account_variant,
    do:
      frequency([
        {3, :same},
        {1, :code},
        {1, :user_data_64},
        {1, :user_data_32},
        {1, :ledger},
        {1, :flags}
      ])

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

  defp plain_event, do: {:plain, nat(), nat(), plain_amount(), :plain}
  defp plain_amount, do: frequency([{12, amount()}, {1, 0}])
  defp plain_singles, do: let(es <- vector(3, plain_event()), do: Enum.map(es, &[&1]))
  defp one_chain, do: let(es <- vector(3, plain_event()), do: [es])

  defp event do
    frequency([
      {6, {:plain, nat(), nat(), plain_amount(), oneof([:plain, :to_limited, :from_limited])}},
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
        {3, :change_first},
        {3, :change_later},
        {3, :reuse_first},
        {3, :prepend}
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

  # The (tail, variant, field) combinations where a lookup rule and its nearest wrong
  # variant give different answers (design.md section 9, item 14), and random ones.
  defp scenario do
    frequency([
      {6,
       oneof([
         {:post_max, :same, :amount},
         {:void_zero, :same, :amount},
         {:pending_posted, :same, :amount},
         {:post_partial, :change_later, :amount_max},
         {:post_full, :change_later, :amount_zero},
         {:post_partial, :change_later, :user_data_zero},
         {:plain, :change_later, :two_fields},
         {:plain, :change_later, :amount},
         {:balancing, :change_later, :amount},
         {:balancing, :change_later, :amount_down},
         {:closing, :same, :amount},
         {:imported, :same, :amount},
         {:imported, :change_later, :amount}
       ])},
      {2,
       {oneof([
          :plain,
          :post_max,
          :void_zero,
          :pending_posted,
          :post_partial,
          :post_full,
          :balancing,
          :closing,
          :imported
        ]), frequency([{3, :same}, {4, :change_later}, {1, variant()}]), chain_field()}}
    ])
  end

  defp chain_field,
    do:
      frequency([
        {4, :amount},
        {2, :amount_max},
        {2, :amount_zero},
        {2, :amount_down},
        {2, :user_data_zero},
        {2, :two_fields},
        {2, field()}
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

    {reply, _calls} =
      send_and_check(:generic, :accounts, [{:account, accounts}], fn ->
        run_generic(:create_accounts, :accounts, accounts)
      end)

    case reply do
      {:ok, _} ->
        for {spec, a} <- Enum.zip(specs, accounts) do
          key = if spec == :limited, do: :limited, else: :plain
          update(&Map.update!(&1, key, fn list -> list ++ [a.id] end))
        end

        update(&%{&1 | account_batches: &1.account_batches ++ [accounts]})
        outcome(:accounts_created)
        if linked? and length(specs) > 1, do: outcome(:account_chain_created)

      {:error, errors} ->
        problem("new valid Accounts were refused: #{inspect(summary(errors))}")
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

        {_reply, confirmed} =
          retry_send(:generic, :accounts, :account, changed, prediction, fn ->
            run_generic(:create_accounts, :accounts, changed)
          end)

        # The lookup compares only the events after an `exists` cause in a chain.
        chain? = length(accounts) > 1

        for g <- confirmed, chain?, g.cause_status == :exists do
          if variant == :same,
            do: outcome(:account_chain_retry_exists),
            else: outcome(:account_chain_retry_changed)
        end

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

  ## Commands: Wallet rows (the changes on create and update actions)

  def open_wallet(from, deposit, missing_from?) do
    case pick(run_state().plain, from) do
      nil ->
        skipped(:open_wallet)

      from_id ->
        from_id = if missing_from?, do: AshTigerBeetle.ID.generate(), else: from_id
        input = %{action: :open, from_id: from_id, deposit: deposit, ledger: run_state().ledger}
        ids = %{id: AshTigerBeetle.ID.generate(), account_id: AshTigerBeetle.ID.generate()}
        {reply, _calls} = create_wallet(input, ids)

        if missing_from? do
          if refused_by_tigerbeetle?(reply, ids.id, fields: [:from_account_id]),
            do: outcome(:wallet_open_refused),
            else:
              problem(
                "open with a missing debit Account: expected TigerBeetle's refusal of the Transfer, got #{inspect(reply)}"
              )
        else
          expect_ok(reply, :wallet_opened)
        end

        done()
    end
  end

  def hold_wallet(from, deposit) do
    case pick(run_state().plain, from) do
      nil ->
        skipped(:hold_wallet)

      from_id ->
        input = %{action: :hold, from_id: from_id, deposit: deposit, ledger: run_state().ledger}
        ids = %{id: AshTigerBeetle.ID.generate(), account_id: AshTigerBeetle.ID.generate()}
        {reply, _calls} = create_wallet(input, ids)

        if match?({:ok, _}, reply), do: update(&%{&1 | holds: &1.holds ++ [ids.id]})
        expect_ok(reply, :hold_opened)
        done()
    end
  end

  # A resend of a saved create (its first reply was lost). Whether a resend is identical,
  # and what it does to the row, is the app's business (Daniel, 2026-11-30: the app writes
  # the comparison; research-6je.29). The test plays the app: it resends with
  # `upsert?: true`, the form that reaches TigerBeetle (research-6je.29 probe). The
  # extension's requirement: TigerBeetle's answer for each resent event is the result.
  # `exists` for both events is a success with the stored timestamps; a different field is
  # an error that names the event, and the row rolls back to its stored values.
  def retry_row(w, changed?) do
    case pick_wallet(w, &(&1[:input] != nil)) do
      nil ->
        skipped(:retry_row)

      wallet ->
        input =
          if changed?, do: %{wallet.input | deposit: wallet.input.deposit + 1}, else: wallet.input

        ids = %{id: wallet.id, account_id: wallet.account_id}
        {account, transfer} = wallet_events(input, ids)
        verdicts = {oracle(:account, account), oracle(:transfer, transfer)}
        {reply, _calls} = create_wallet(input, ids, retry: true)

        case {verdicts, reply} do
          {{:exists, :exists}, {:ok, _}} ->
            # What a successful resend writes to the row is the app's business (here the
            # default upsert writes the resent input): take the row as it is.
            [row] = Wallet |> Ash.Query.filter(id == ^wallet.id) |> Ash.read!()
            update_wallet(wallet.id, &%{&1 | deposit: row.deposit})
            outcome(:row_retry_exists)

          {{:exists, status}, {:error, _}} when status != :exists ->
            if refused_by_tigerbeetle?(reply, transfer.id, status: status),
              do: outcome(:row_retry_changed_refused),
              else:
                problem(
                  "a resend of a saved create: expected #{status} on the Transfer, got #{inspect(reply)}"
                )

          {verdicts, reply} ->
            problem(
              "a resend of a saved create: TigerBeetle answers #{inspect(verdicts)}, the action gave #{inspect(reply)}"
            )
        end

        check_row(wallet.id)
        done()
    end
  end

  # The Account and the Transfer that the :open or :hold action sends.
  defp wallet_events(input, ids) do
    account = %{id: ids.account_id, ledger: input.ledger, code: 10, flags: []}

    transfer =
      case input.action do
        :open ->
          %{
            id: ids.id,
            debit_account_id: input.from_id,
            credit_account_id: ids.account_id,
            amount: input.deposit,
            ledger: input.ledger,
            code: 1,
            user_data_64: 42
          }

        :hold ->
          %{
            id: ids.id,
            debit_account_id: input.from_id,
            credit_account_id: ids.account_id,
            amount: input.deposit,
            ledger: input.ledger,
            code: 2,
            flags: [:pending],
            timeout: 3600,
            user_data_128: ids.account_id,
            user_data_32: 5
          }
      end

    {account, transfer}
  end

  defp create_wallet(input, ids, opts \\ []) do
    changeset =
      Wallet
      |> Ash.Changeset.for_create(input.action, %{
        ledger: input.ledger,
        deposit: input.deposit,
        from_account_id: input.from_id
      })
      |> Ash.Changeset.force_change_attributes(ids)

    {account, transfer} = wallet_events(input, ids)
    create_opts = if opts[:retry], do: [upsert?: true], else: []

    result =
      send_and_check(:row, :static, [{:account, [account]}, {:transfer, [transfer]}], fn ->
        Ash.create(changeset, create_opts)
      end)

    {reply, _calls} = result

    unless opts[:retry] do
      if match?({:ok, _}, reply) do
        wallet = %{
          id: ids.id,
          account_id: ids.account_id,
          deposit: input.deposit,
          hold: input.action == :hold,
          hold_amount: input.deposit,
          resolved: nil,
          input: input
        }

        update(fn st ->
          %{
            st
            | wallets: Map.put(st.wallets, ids.id, wallet),
              wallet_order: st.wallet_order ++ [ids.id]
          }
        end)
      end

      check_row(ids.id)
    end

    result
  end

  # mode :new sends a new top-up. :retry_same and :retry_changed resend the last top-up id
  # through the action (its first reply was lost), with the same or another amount. The
  # action builds its event from the row as it is now (user_data_64 is the new deposit),
  # so a resend can differ from the stored event: that is the app's business
  # (research-6je.29). The extension's requirement: TigerBeetle's answer for the event the
  # action sends is the result; on an error the row rolls back.
  def top_up(w, from, amount, mode) do
    s = run_state()
    filter = if mode == :new, do: & &1, else: &(&1[:last_top_up] != nil)

    with %{} = wallet <- pick_wallet(w, filter),
         from_id when not is_nil(from_id) <- pick(s.plain, from) do
      {id, from_id, amount} =
        case mode do
          :new ->
            {AshTigerBeetle.ID.generate(), from_id, amount}

          :retry_same ->
            {wallet.last_top_up.id, wallet.last_top_up.debit_account_id,
             wallet.last_top_up.amount}

          :retry_changed ->
            {wallet.last_top_up.id, wallet.last_top_up.debit_account_id,
             wallet.last_top_up.amount + 1}
        end

      event = %{
        id: id,
        debit_account_id: from_id,
        credit_account_id: wallet.account_id,
        amount: amount,
        ledger: s.ledger,
        code: 3,
        user_data_64: wallet.deposit + amount
      }

      expected = if mode == :new, do: :created, else: oracle(:transfer, event)
      record = wallet_record(wallet.id)

      {reply, _calls} =
        send_and_check(:row, :static, [{:transfer, [event]}], fn ->
          record
          |> Ash.Changeset.for_update(:top_up, %{
            transfer_id: event.id,
            from_account_id: event.debit_account_id,
            amount: event.amount
          })
          |> Ash.update()
        end)

      case {expected, reply} do
        {:created, {:ok, _}} ->
          update_wallet(
            wallet.id,
            &Map.merge(&1, %{deposit: event.user_data_64, last_top_up: event})
          )

          outcome(:topped_up)

        {:created, {:error, e}} ->
          problem("a valid top-up was refused: #{inspect(summary(e))}")

        {:exists, {:ok, _}} ->
          # The row change of a true resend is the app's business: take the row as it is.
          update_wallet(wallet.id, &%{&1 | deposit: event.user_data_64})
          outcome(:top_up_retry_exists)

        {:exists, {:error, e}} ->
          problem(
            "a top-up resend that TigerBeetle answers exists failed: #{inspect(summary(e))}"
          )

        {status, {:error, _}} ->
          if refused_by_tigerbeetle?(reply, event.id, status: status),
            do: outcome(:top_up_retry_refused),
            else:
              problem(
                "a top-up resend: expected #{status} on the Transfer, got #{inspect(reply)}"
              )

        {status, {:ok, _}} ->
          problem("a top-up resend that TigerBeetle answers #{status} succeeded")
      end

      # On an error the row rolls back to its stored deposit.
      check_row(wallet.id)
      done()
    else
      _ -> skipped(:top_up)
    end
  end

  def close(w, to, missing_to?) do
    s = run_state()

    with %{} = wallet <- pick_wallet(w, &(not &1.hold)),
         to_id when not is_nil(to_id) <- pick(s.plain, to) do
      to_id = if missing_to?, do: AshTigerBeetle.ID.generate(), else: to_id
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

      {reply, _calls} =
        send_and_check(:row, :static, [{:transfer, [transfer]}], fn ->
          record
          |> Ash.Changeset.for_update(:close, %{transfer_id: transfer_id, to_account_id: to_id})
          |> Ash.update()
        end)

      cond do
        missing_to? and refused_by_tigerbeetle?(reply, transfer_id, fields: [:to_account_id]) ->
          outcome(:close_refused)

        missing_to? ->
          problem(
            "close to a missing Account: expected TigerBeetle's refusal, got #{inspect(reply)}"
          )

        match?({:ok, _}, reply) ->
          # research-6je.49: a close is an update; the row stays, marked closed.
          update(fn st -> put_in(st.wallets[wallet.id][:closed], true) end)
          outcome(:closed)

        true ->
          problem("a valid close was refused: #{inspect(reply)}")
      end

      check_row(wallet.id)
      done()
    else
      _ -> skipped(:close)
    end
  end

  def post_hold(w, amount_kind) do
    with %{} = wallet <- pick_wallet(w, & &1.hold) do
      # Any stored post or void of this hold, also one from a list command.
      resolved? = hold_resolved?(wallet.id)

      amount =
        case amount_kind do
          :max -> @amount_max
          :exact -> wallet.hold_amount
          :partial -> max(wallet.hold_amount - 1, 1)
          :too_much -> wallet.hold_amount + 1
        end

      post = %{
        id: AshTigerBeetle.ID.generate(),
        pending_id: wallet.id,
        amount: amount,
        flags: [:post_pending_transfer]
      }

      record = wallet_record(wallet.id)

      {reply, _calls} =
        send_and_check(:row, :static, [{:transfer, [post]}], fn ->
          record
          |> Ash.Changeset.for_update(:post_hold, %{post_id: post.id, amount: amount})
          |> Ash.update()
        end)

      valid? = not resolved? and amount_kind != :too_much

      cond do
        valid? and match?({:ok, _}, reply) ->
          update_wallet(wallet.id, &%{&1 | resolved: :posted})
          outcome(:posted_hold)

        valid? ->
          problem("a valid post was refused: #{inspect(reply)}")

        refused_by_tigerbeetle?(reply, post.id) ->
          outcome(:hold_resolution_refused)

        true ->
          problem(
            "an invalid post (#{amount_kind}, hold #{inspect(resolved?)}) was not refused by TigerBeetle: #{inspect(reply)}"
          )
      end

      check_row(wallet.id)
      done()
    else
      _ -> skipped(:post_hold)
    end
  end

  def void_hold(w) do
    with %{} = wallet <- pick_wallet(w, & &1.hold) do
      # Any stored post or void of this hold, also one from a list command.
      resolved? = hold_resolved?(wallet.id)

      void = %{
        id: AshTigerBeetle.ID.generate(),
        pending_id: wallet.id,
        amount: 0,
        flags: [:void_pending_transfer]
      }

      record = wallet_record(wallet.id)

      {reply, _calls} =
        send_and_check(:row, :static, [{:transfer, [void]}], fn ->
          record
          |> Ash.Changeset.for_update(:void_hold, %{void_id: void.id})
          |> Ash.update()
        end)

      cond do
        not resolved? and match?({:ok, _}, reply) ->
          update_wallet(wallet.id, &%{&1 | resolved: :voided})
          outcome(:voided_hold)

        not resolved? ->
          problem("a valid void was refused: #{inspect(reply)}")

        refused_by_tigerbeetle?(reply, void.id) ->
          outcome(:hold_resolution_refused)

        true ->
          problem("a void of a resolved hold was not refused by TigerBeetle: #{inspect(reply)}")
      end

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
            if linked?, do: add_flag(event, :linked), else: event
          end)
        end)

      {reply, _calls} = send_transfers(path, events)

      for e <- events,
          :pending in flags(e),
          stored?(:transfer, e.id),
          do: update(&%{&1 | holds: &1.holds ++ [e.id]})

      count_transfer_outcomes(path, events, reply)
      update(&%{&1 | batches: &1.batches ++ [events]})
      done()
    end
  end

  defp count_transfer_outcomes(path, events, reply) do
    groups = groups_of(Enum.with_index(events))

    if path == :fund_many and one_business_transaction?(events) and match?({:ok, _}, reply),
      do: outcome(:row_chain_stored)

    if Enum.any?(groups, &(length(&1) > 1)) and match?({:ok, _}, reply),
      do: outcome(:chain_stored)

    case reply do
      {:error, errors} ->
        if Enum.any?(errors, &(&1.status == :linked_event_chain_open)), do: outcome(:chain_open)

        if Enum.any?(errors, &(&1.chain != nil and &1.status not in [:linked_event_chain_open])),
          do: outcome(:chain_failed)

      _ ->
        :ok
    end

    singles = for [{e, _}] <- groups, do: e

    if path == :generic and length(singles) >= 2 do
      case reply do
        {:ok, _} ->
          outcome(:list_stored)

        {:error, _} ->
          if Enum.any?(singles, &stored?(:transfer, &1.id)), do: outcome(:list_partly_refused)
      end
    end

    if Enum.any?(
         events,
         &(&1.amount == 0 and flags(&1) -- [:linked] == [] and stored?(:transfer, &1.id))
       ),
       do: outcome(:amount_zero_stored)
  end

  def retry(i, path, variant, field) do
    s = run_state()

    case pick(s.batches, i) do
      nil ->
        skipped(:retry)

      events ->
        # An imported batch takes no non-imported event (a check over the whole batch).
        variant =
          if Enum.any?(events, &(:imported in flags(&1))) and variant in [:prepend, :reuse_first],
            do: :same,
            else: variant

        events = vary(events, variant, field, s)
        prediction = predict(:transfer, events)
        {_reply, confirmed} = retry_send(path, :transfers, :transfer, events, prediction, nil)
        retry_outcomes(events, variant, confirmed)
        done()
    end
  end

  # A valid two-event chain, sent and then retried at once with a variant. The second event
  # (after the cause) is where the lookup compares (ADR 0007): a plain Transfer, a post with
  # AMOUNT_MAX, a void with amount 0, a pending Transfer posted before the retry, a partial
  # post (amount below its pending, with its own user_data_64), a full post, a balancing
  # Transfer, a closing pending Transfer (its Account is closed before the retry), or an
  # imported chain.
  def chain_retry({tail, variant, field}, path) do
    s = run_state()

    variant =
      if tail == :imported and variant in [:prepend, :reuse_first], do: :same, else: variant

    with true <- length(s.plain) >= 2,
         {:ok, chain} <- build_chain(tail, s) do
      case send_transfers(path, chain) do
        {{:ok, _}, _} ->
          update(&%{&1 | batches: &1.batches ++ [chain]})
          if path == :fund_many, do: outcome(:row_chain_stored)
          outcome(:chain_stored)
          last = List.last(chain)
          if tail == :pending_posted, do: post_pending(last)

          events = vary(chain, variant, field, run_state())
          prediction = predict(:transfer, events)
          {_reply, confirmed} = retry_send(path, :transfers, :transfer, events, prediction, nil)
          retry_outcomes(events, variant, confirmed)
          tail_outcomes(tail, variant, field, events, confirmed)

        {{:error, _}, _} ->
          outcome({:skipped, :chain_retry_refused})
      end

      done()
    else
      _ -> skipped(:chain_retry)
    end
  end

  # A refused event or chain, sent again unchanged: a transient cause burns its id
  # (id_already_failed); a validation cause fails the same way again.
  def failed_retry(cause, chain?, path) do
    s = run_state()

    if length(s.plain) < 2 do
      skipped(:failed_retry)
    else
      bad =
        build_event({:bad, if(cause == :transient, do: :missing_debit, else: :same_accounts)}, s)

      events = if chain?, do: [add_flag(fresh_plain(s), :linked), bad], else: [bad]

      case send_transfers(path, events) do
        {{:error, [_ | _]}, _} ->
          prediction = predict(:transfer, events)
          {_reply, confirmed} = retry_send(path, :transfers, :transfer, events, prediction, nil)
          retry_outcomes(events, :same, confirmed)

        {reply, _} ->
          problem("a #{cause} refusal was not refused by TigerBeetle: #{inspect(reply)}")
      end

      done()
    end
  end

  # An outcome counts only when the event it names is after an `exists` cause in a chain
  # and the reply confirmed the prediction.
  defp tail_outcomes(tail, variant, field, events, confirmed) do
    if lookup_compared?(confirmed, length(events) - 1) do
      case {tail, variant, field} do
        {:post_max, :same, _} -> outcome(:lookup_post_max)
        {:void_zero, :same, _} -> outcome(:lookup_void_zero)
        {:pending_posted, :same, _} -> outcome(:lookup_after_post)
        {:post_partial, :change_later, :amount_max} -> outcome(:lookup_partial_post_max)
        {:post_full, :change_later, :amount_zero} -> outcome(:lookup_post_zero)
        {:post_partial, :change_later, :user_data_zero} -> outcome(:lookup_post_user_data_zero)
        {_, :change_later, :two_fields} -> outcome(:lookup_two_fields)
        {:balancing, :change_later, :amount} -> outcome(:lookup_balancing_up)
        {:balancing, :change_later, :amount_down} -> outcome(:lookup_balancing_down)
        {:closing, :same, _} -> outcome(:retry_after_close)
        _ -> :ok
      end
    end

    if tail == :imported and confirmed != [], do: outcome(:imported_retried)
  end

  defp lookup_compared?(confirmed, index) do
    Enum.any?(
      confirmed,
      &(&1.cause_status == :exists and &1.chain? and index in &1.range and index > &1.cause)
    )
  end

  defp build_chain(:imported, s) do
    # A marker Transfer gives the newest timestamp on the cluster; the imported chain goes
    # just after it (imported_event_timestamp_must_not_regress; ImportedTest).
    marker = fresh_plain(s)

    case send_transfers(:generic, [marker]) do
      {{:ok, %{transfer: [%{timestamp: newest}]}}, _} ->
        head = fresh_plain(s) |> Map.merge(%{flags: [:imported, :linked], timestamp: newest + 1})

        last =
          fresh_plain(s) |> Map.merge(%{flags: [:imported], timestamp: newest + 2, amount: 3})

        {:ok, [head, last]}

      _ ->
        :error
    end
  end

  defp build_chain(tail, s) do
    with {:ok, last} <- chain_tail(tail, s) do
      {:ok, [add_flag(fresh_plain(s), :linked), last]}
    end
  end

  defp chain_tail(:plain, s), do: {:ok, %{fresh_plain(s) | amount: 5}}

  defp chain_tail(:pending_posted, s),
    do: {:ok, Map.merge(fresh_plain(s), %{amount: 9, code: 2, flags: [:pending]})}

  defp chain_tail(:balancing, s) do
    # A limited Account with 10 credits; a balancing debit of 20 from it stores 10.
    with {:ok, limited} <- new_account(s, [:debits_must_not_exceed_credits]),
         {{:ok, _}, _} <-
           send_transfers(:generic, [%{fresh_plain(s) | credit_account_id: limited, amount: 10}]) do
      {:ok,
       %{fresh_plain(s) | debit_account_id: limited, amount: 20}
       |> Map.put(:flags, [:balancing_debit])}
    else
      _ -> :error
    end
  end

  defp chain_tail(:closing, s) do
    # A pending closing debit closes its Account; the retry comes after the close.
    with {:ok, account} <- new_account(s, []) do
      {:ok,
       %{fresh_plain(s) | debit_account_id: account, amount: 0}
       |> Map.merge(%{code: 2, flags: [:pending, :closing_debit]})}
    end
  end

  defp chain_tail(kind, s) do
    # A hold of its own, stored first, so the post or void is valid.
    hold = Map.merge(fresh_plain(s), %{amount: 9, code: 2, flags: [:pending], user_data_64: 11})

    case send_transfers(:generic, [hold]) do
      {{:ok, _}, _} ->
        update(&%{&1 | holds: &1.holds ++ [hold.id]})

        base = %{
          id: AshTigerBeetle.ID.generate(),
          pending_id: hold.id,
          flags: [:post_pending_transfer]
        }

        {:ok,
         case kind do
           :post_max -> Map.put(base, :amount, @amount_max)
           :post_full -> Map.put(base, :amount, 9)
           :post_partial -> Map.merge(base, %{amount: 4, user_data_64: 77})
           :void_zero -> %{base | flags: [:void_pending_transfer]} |> Map.put(:amount, 0)
         end}

      _ ->
        :error
    end
  end

  defp new_account(s, flags) do
    account = %{id: AshTigerBeetle.ID.generate(), ledger: s.ledger, code: 1, flags: flags}

    case send_and_check(:generic, :accounts, [{:account, [account]}], fn ->
           run_generic(:create_accounts, :accounts, [account])
         end) do
      {{:ok, _}, _} -> {:ok, account.id}
      _ -> :error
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

  defp retry_outcomes(events, variant, confirmed) do
    for g <- confirmed do
      case {variant, g.expect} do
        {:same, {:entries, _}} ->
          outcome(:retry_exists)

        {:change_first, {:errors, _}} ->
          if g.cause == g.range.first and g.cause_status != :exists,
            do: outcome(:retry_changed_first)

        {:change_later, {:errors, errs}} ->
          if g.cause_status == :exists and
               Enum.any?(errs, &(&1.index > g.cause and &1.status != :linked_event_failed)),
             do: outcome(:retry_changed_later)

        {:reuse_first, {:errors, errs}} ->
          if g.cause_status == :exists and
               Enum.any?(errs, &(&1.index > g.cause and &1.status == :linked_event_failed)),
             do: outcome(:retry_reused_id)

        {:prepend, {:errors, errs}} ->
          if g.cause_status == :exists and Enum.any?(errs, &(&1.index < g.cause)),
            do: outcome(:retry_cause_in_middle)

        _ ->
          :ok
      end

      case g.kind do
        :failed_before ->
          if g.cause_status == :id_already_failed,
            do: outcome(:retry_id_already_failed),
            else: outcome(:retry_validation_again)

        _ ->
          :ok
      end
    end

    _ = events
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
        [add_flag(only, :linked), fresh_plain(s)] ++ rest

      [head | tail] ->
        fresh =
          Enum.map(tail, fn e ->
            Map.put(fresh_plain(s), :flags, if(:linked in flags(e), do: [:linked], else: []))
          end)

        [head | fresh] ++ rest
    end
  end

  defp vary(events, :prepend, _field, s), do: [add_flag(fresh_plain(s), :linked) | events]

  defp first_chain(events) do
    n = Enum.find_index(events, &(:linked not in flags(&1))) || length(events) - 1
    Enum.split(events, n + 1)
  end

  defp change_event(e, :amount, _s), do: %{e | amount: change_amount(e.amount)}
  defp change_event(e, :amount_max, _s), do: %{e | amount: @amount_max}
  defp change_event(e, :amount_zero, _s), do: %{e | amount: 0}
  defp change_event(e, :amount_down, _s), do: %{e | amount: max(div(e.amount, 4), 1)}
  defp change_event(e, :user_data_zero, _s), do: Map.put(e, :user_data_64, 0)
  defp change_event(e, :two_fields, _s), do: e |> Map.put(:code, 98) |> Map.put(:user_data_32, 4)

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
            :partial -> max(pending_amount - 1, 1)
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
        %{base | debit_account_id: AshTigerBeetle.ID.generate()}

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

  # A row action (:fund_many) sends several Transfers only as one linked chain (no hidden
  # partial state, research-6je.43). Any other list is refused before a request.
  defp send_transfers(path, events, prediction \\ []) do
    case path do
      :generic ->
        send_and_check(
          :generic,
          :transfers,
          [{:transfer, events}],
          fn -> run_generic(:create_transfers, :transfers, events) end,
          prediction
        )

      :fund_many ->
        s = run_state()

        changeset =
          Wallet
          |> Ash.Changeset.for_create(:fund_many, %{
            ledger: s.ledger,
            deposit: 1,
            transfers: events
          })
          |> Ash.Changeset.force_change_attributes(%{
            id: AshTigerBeetle.ID.generate(),
            account_id: AshTigerBeetle.ID.generate()
          })

        id = changeset.attributes.id

        result =
          if one_business_transaction?(events) do
            send_and_check(
              :row,
              :transfers,
              [{:transfer, events}],
              fn -> Ash.create(changeset) end,
              prediction
            )
          else
            refused_before_request(
              :transfer,
              events,
              fn -> Ash.create(changeset) end,
              nil,
              :row_list_refused
            )
          end

        {reply, _} = result

        if match?({:ok, _}, reply),
          do:
            update(
              &%{
                &1
                | wallets: Map.put(&1.wallets, id, %{id: id, deposit: 1, hold: false, list: true})
              }
            )

        check_row(id)
        result
    end
  end

  defp one_business_transaction?([]), do: true

  defp one_business_transaction?(events) do
    {init, [last]} = Enum.split(events, -1)
    Enum.all?(init, &(:linked in flags(&1))) and :linked not in flags(last)
  end

  # A retry: the prediction, then the request count of ADR 0007. Returns the reply and the
  # groups whose prediction the reply confirmed.
  defp retry_send(path, argument, kind, events, prediction, fun) do
    Process.delete(:confirmed_groups)

    {reply, calls} =
      case {kind, path} do
        {:account, _} -> send_and_check(:generic, argument, [{:account, events}], fun, prediction)
        {:transfer, _} -> send_transfers(path, events, prediction)
      end

    confirmed = Process.delete(:confirmed_groups) || []
    check_retry_calls(kind, path, events, prediction, calls, reply)
    {reply, confirmed}
  end

  defp check_retry_calls(kind, path, events, prediction, calls, _reply) do
    sendable? = path == :generic or one_business_transaction?(events)
    fully_predicted? = Enum.all?(prediction, &(&1.expect != :unknown))

    if sendable? and fully_predicted? and events != [] and calls != :skipped do
      {create_op, lookup_op} =
        if kind == :account,
          do: {:create_accounts, :lookup_accounts},
          else: {:create_transfers, :lookup_transfers}

      # A lookup reads the events after an `exists` cause (ADR 0007); a cause that is the
      # last event of its chain needs none.
      lookups =
        if Enum.any?(
             prediction,
             &(&1.chain? and &1.cause_status == :exists and &1.cause < &1.range.last)
           ),
           do: 1,
           else: 0

      expected =
        %{create_op => 1, lookup_op => lookups}
        |> Enum.reject(fn {_, n} -> n == 0 end)
        |> Map.new()

      if calls != expected,
        do: problem("retry requests: expected #{inspect(expected)}, got #{inspect(calls)}")
    end
  end

  ## Commands: input refused before a request, empty lists

  def invalid_input(kind, path) do
    s = run_state()

    case {kind, path, s.plain} do
      {_, _, []} ->
        skipped(:invalid_input)

      {:nil_amount, _, [from | _]} ->
        # An amount source that gives nil is an error before the request, never a silent 0.
        id = AshTigerBeetle.ID.generate()
        to = AshTigerBeetle.ID.generate()

        changeset =
          Wallet
          |> Ash.Changeset.for_create(:move_argument_amount, %{
            ledger: s.ledger,
            deposit: 1,
            amount: nil,
            from_account_id: from,
            to_account_id: to
          })
          |> Ash.Changeset.force_change_attributes(%{
            id: id,
            account_id: AshTigerBeetle.ID.generate()
          })

        transfer = %{id: id}

        refused_before_request(
          :transfer,
          [transfer],
          fn -> Ash.create(changeset) end,
          nil,
          :input_nil_amount_refused
        )

        check_row(id)
        done()

      {:out_of_range, path, _} ->
        # A value that cannot reach its field fails before the call (design.md section 16).
        event = Map.put(fresh_plain(s), :code, 70_000)

        fun =
          case path do
            :generic ->
              fn -> run_generic(:create_transfers, :transfers, [event]) end

            :fund_many ->
              fn ->
                Wallet
                |> Ash.Changeset.for_create(:fund_many, %{
                  ledger: s.ledger,
                  deposit: 1,
                  transfers: [event]
                })
                |> Ash.create()
              end
          end

        refused_before_request(:transfer, [event], fun, nil, :input_out_of_range_refused)
        done()
    end
  end

  def empty_list(path) do
    {reply, calls} =
      case path do
        :generic ->
          count_calls(fn -> run_generic(:create_transfers, :transfers, []) end)

        :fund_many ->
          count_calls(fn ->
            Wallet
            |> Ash.Changeset.for_create(:fund_many, %{
              ledger: run_state().ledger,
              deposit: 1,
              transfers: []
            })
            |> Ash.create()
          end)
      end

    entries =
      case reply do
        {:ok, entries} when is_list(entries) -> {:ok, entries}
        {:ok, record} -> {:ok, record.__metadata__[:tigerbeetle_transfers]}
        other -> other
      end

    cond do
      calls != %{} -> problem("an empty list made requests: #{inspect(calls)}")
      entries != {:ok, []} -> problem("an empty list gave #{inspect(entries)}, expected []")
      true -> outcome(:empty_list)
    end

    done()
  end

  # Expected: an error, no request, nothing new stored, no row. `ticket` names the open
  # ticket when today's code does not refuse.
  defp refused_before_request(kind, events, fun, ticket, name) do
    before = MapSet.new(for e <- events, stored?(kind, e.id), do: e.id)
    {result, calls} = count_calls(fun)

    stored_now =
      for e <- events, not MapSet.member?(before, e.id), raw_lookup(kind, e.id) != nil, do: e.id

    refused? = match?({:error, _}, result) and calls == %{} and stored_now == []

    cond do
      refused? ->
        outcome(name)

      ticket ->
        gap(
          ticket,
          "expected a refusal before any request; got #{inspect(summarize_result(result))}, requests #{inspect(calls)}, stored #{inspect(stored_now)}"
        )

        # The code sent it: learn what it stored so later checks stay consistent.
        for e <- events, e.id in stored_now, do: learn(kind, e, nil)

      true ->
        problem(
          "expected a refusal before any request; got #{inspect(summarize_result(result))}, requests #{inspect(calls)}, stored #{inspect(stored_now)}"
        )
    end

    reply =
      case result do
        {:ok, _} -> {:ok, %{}}
        {:error, e} -> {:error, Enum.filter(flatten(e), &tb_error?/1)}
      end

    {reply, calls}
  end

  defp summarize_result({:ok, _}), do: :ok
  defp summarize_result({:error, e}), do: {:error, Enum.map(flatten(e), & &1.__struct__)}

  ## Commands: policies and an actor (design.md section 4.8; ADR 0005; research-6je.45)
  #
  # The Payment resource and an Organization whose owner is the run's `owner` actor. The
  # extension adds no check of its own; the model checks the order that design.md section
  # 4.8 states: a policy refusal comes before any TigerBeetle request, so it stores no
  # event and writes no row; an allowed actor's action is checked like any other row or
  # generic action. allow_post_action_authorization? does not compile with the Transfer
  # change (research-6je.45, resource_test.exs), so no model action can hold it.

  defp actor, do: oneof([:owner, :stranger, :none])

  defp actor_of(:owner), do: %{id: owner_org().owner}
  defp actor_of(:stranger), do: %{id: Ash.UUID.generate()}
  defp actor_of(:none), do: nil

  # The Organization is seeded on first use: reset/1 runs before the sandbox checkout.
  defp owner_org do
    case run_state().org do
      nil ->
        owner = Ash.UUID.generate()
        org = Ash.Seed.seed!(Organization, %{owner_id: owner})
        update(&%{&1 | org: %{owner: owner, id: org.id}})
        run_state().org

      org ->
        org
    end
  end

  defp plain_pair(d, c) do
    case run_state().plain do
      [_, _ | _] = plain -> two_different(plain, d, c)
      _ -> nil
    end
  end

  defp plain_transfer(debit, credit, amount) do
    %{
      id: AshTigerBeetle.ID.generate(),
      debit_account_id: debit,
      credit_account_id: credit,
      amount: amount,
      ledger: run_state().ledger,
      code: 1
    }
  end

  # :pay has a policy that needs the inserted row: Ash refuses the action for every actor
  # with CannotFilterCreates (with no actor, Forbidden.Policy), before any write (ADR 0005). :pay_checked has a simple check
  # that looks up the Organization: Ash decides it before the write.
  def pay(action, who, d, c, amount) do
    with {debit, credit} <- plain_pair(d, c) do
      org = owner_org()
      event = plain_transfer(debit, credit, amount)

      run = fn ->
        Payment
        |> Ash.Changeset.for_create(
          action,
          %{
            amount: amount,
            ledger: event.ledger,
            organization_id: org.id,
            debit_account_id: debit,
            credit_account_id: credit
          },
          actor: actor_of(who)
        )
        |> Ash.Changeset.force_change_attribute(:id, event.id)
        |> Ash.create()
      end

      cond do
        action == :pay ->
          # With no actor, Ash decides the policy false at its strict check (Forbidden.Policy,
          # Ash 3.38.1); with an actor, it needs the row and refuses with CannotFilterCreates.
          # Both come before any write.
          policy_refused([event], run, :policy_row_check_refused, cannot_filter: who != :none)

        who == :owner ->
          {reply, _calls} = send_and_check(:row, :static, [{:transfer, [event]}], run)

          if match?({:ok, _}, reply) do
            update(fn st ->
              %{
                st
                | payments: Map.put(st.payments, event.id, %{id: event.id, amount: amount}),
                  payment_order: st.payment_order ++ [event.id]
              }
            end)
          end

          expect_ok(reply, :policy_paid)

        true ->
          policy_refused([event], run, :policy_pay_refused)
      end

      check_payment(event.id)
      done()
    else
      _ -> skipped(:pay)
    end
  end

  # An update with a filter policy: Ash applies it to the write itself, so a refused actor
  # changes no row and sends no Transfer.
  def adjust(who, p, d, c, amount) do
    s = run_state()

    with id when not is_nil(id) <- pick(s.payment_order, p),
         {debit, credit} <- plain_pair(d, c) do
      event = plain_transfer(debit, credit, amount)
      record = Payment |> Ash.Query.filter(id == ^id) |> Ash.read_one!(authorize?: false)

      run = fn ->
        record
        |> Ash.Changeset.for_update(
          :adjust,
          %{
            amount: amount,
            transfer_id: event.id,
            debit_account_id: debit,
            credit_account_id: credit
          },
          actor: actor_of(who)
        )
        |> Ash.update()
      end

      if who == :owner do
        {reply, _calls} = send_and_check(:row, :static, [{:transfer, [event]}], run)

        if match?({:ok, _}, reply),
          do: update(fn st -> put_in(st.payments[id][:amount], amount) end)

        expect_ok(reply, :policy_adjusted)
      else
        policy_refused([event], run, :policy_adjust_refused)
      end

      check_payment(id)
      done()
    else
      _ -> skipped(:adjust)
    end
  end

  # A generic action: one strict check for each call (design.md section 4.8, item 1).
  def pay_many(who, d, c, amount) do
    with {debit, credit} <- plain_pair(d, c) do
      org = owner_org()
      events = [plain_transfer(debit, credit, amount), plain_transfer(credit, debit, amount)]

      run = fn ->
        Payment
        |> Ash.ActionInput.for_action(:pay_many, %{organization_id: org.id, transfers: events},
          actor: actor_of(who)
        )
        |> Ash.run_action()
      end

      if who == :owner do
        {reply, _calls} = send_and_check(:generic, :transfers, [{:transfer, events}], run)
        expect_ok(reply, :policy_generic_paid)
      else
        policy_refused(events, run, :policy_generic_refused)
      end

      done()
    else
      _ -> skipped(:pay_many)
    end
  end

  # A policy refusal: Ash.Error.Forbidden (raised or returned), no request, nothing stored.
  defp policy_refused(events, fun, name, opts \\ []) do
    {result, calls} =
      count_calls(fn ->
        try do
          fun.()
        rescue
          e in Ash.Error.Forbidden -> {:error, e}
        end
      end)

    stored_now =
      for e <- events,
          not stored?(:transfer, e.id),
          raw_lookup(:transfer, e.id) != nil,
          do: e.id

    cannot_filter? =
      match?({:error, _}, result) and
        Enum.any?(
          flatten(elem(result, 1)),
          &match?(%Ash.Error.Forbidden.CannotFilterCreates{}, &1)
        )

    cond do
      not match?({:error, %Ash.Error.Forbidden{}}, result) ->
        problem("#{name}: expected Ash.Error.Forbidden, got #{inspect(summarize_result(result))}")

      opts[:cannot_filter] && not cannot_filter? ->
        problem("#{name}: expected CannotFilterCreates, got #{inspect(summarize_result(result))}")

      calls != %{} ->
        problem("#{name}: a policy refusal made requests #{inspect(calls)}")

      stored_now != [] ->
        problem("#{name}: a policy refusal stored #{inspect(stored_now)}")

      true ->
        outcome(name)
    end

    # The events were never sent: the model learns nothing.
    {result, calls}
  end

  defp check_payment(id) do
    expected = run_state().payments[id]
    rows = Payment |> Ash.Query.filter(id == ^id) |> Ash.read!(authorize?: false)

    case {rows, expected} do
      {[], nil} ->
        :ok

      {[row], %{amount: a}} when row.amount == a ->
        :ok

      _ ->
        problem(
          "payment #{inspect(id)}: expected #{inspect(expected)}, found #{inspect(Enum.map(rows, & &1.amount))}"
        )
    end
  end

  ## Commands: Ash bulk (refused, ADR 0008 and ADR 0009)

  def bulk(:create, from) do
    case pick(run_state().plain, from) do
      nil ->
        skipped(:bulk)

      from_id ->
        s = run_state()
        inputs = for d <- 1..2, do: %{ledger: s.ledger, deposit: d, from_account_id: from_id}
        before = rows_on_ledger(s.ledger)

        {result, calls} =
          count_calls(fn -> Ash.bulk_create(inputs, Wallet, :open, return_errors?: true) end)

        cond do
          not bulk_refused?(result) -> problem("bulk create was not refused: #{inspect(result)}")
          calls != %{} -> problem("a refused bulk create made requests: #{inspect(calls)}")
          rows_on_ledger(s.ledger) != before -> problem("a refused bulk create wrote rows")
          true -> outcome(:bulk_create_refused)
        end

        done()
    end
  end

  def bulk(:update, w) do
    s = run_state()

    with %{} = wallet <- pick_wallet(w, &(not &1.hold)),
         [from_id | _] <- s.plain do
      transfer_id = AshTigerBeetle.ID.generate()
      query = Ash.Query.filter(Wallet, id == ^wallet.id)

      results =
        for strategy <- [[:atomic], [:stream], [:atomic, :stream]] do
          count_calls(fn ->
            Ash.bulk_update(
              query,
              :top_up,
              %{transfer_id: transfer_id, from_account_id: from_id, amount: 1},
              return_errors?: true,
              strategy: strategy
            )
          end)
        end

      cond do
        not Enum.all?(results, fn {r, _} -> bulk_refused?(r) end) ->
          problem(
            "bulk update was not refused for every strategy: #{inspect(Enum.map(results, &elem(&1, 0)))}"
          )

        not Enum.all?(results, fn {_, c} -> c == %{} end) ->
          problem("a refused bulk update made requests")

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

  # `requests`: the requests the command can send, in hook order. `source`: :transfers or
  # :accounts for a list source (the error path is [source, index]), :static otherwise.
  # Returns {{:ok, %{kind => entries}} | {:error, [tb errors]}, request counts}.
  defp send_and_check(shape, source, requests, fun, prediction \\ []) do
    before =
      MapSet.new(
        for {kind, events} <- requests, e <- events, stored?(kind, e.id), do: {kind, e.id}
      )

    {result, calls} = count_calls(fun)

    # A generic action gives one result for each event (research-6je.46): each result is
    # checked on its own, the prediction is compared result by result, and the reply is
    # then given to the caller as before: {:ok, ...} when every event is stored, else
    # {:error, refusals}.
    if shape == :generic and match?({:ok, _}, result) do
      [{kind, events}] = requests
      {:ok, results} = result
      check_results(kind, source, events, results, before)
      check_prediction(prediction, {:results, results})

      # A refusal is the TigerBeetle error itself (research-6je.35).
      refusals = for %{__exception__: true} = error <- results, do: error
      reply = if refusals == [], do: {:ok, %{kind => results}}, else: {:error, refusals}
      {reply, calls}
    else
      send_and_check_reply(shape, source, requests, result, calls, prediction, before)
    end
  end

  # One result for each event, in list order: a stored event as an entry (created or
  # exists), a refused one with its own TigerBeetle error. A group of new events is stored
  # all or nothing; an open chain is refused on its last event, field flags.
  defp check_results(kind, source, events, results, before) do
    if length(results) != length(events) do
      problem("#{kind}: #{length(events)} events, #{length(results)} results")
    else
      indexed = Enum.with_index(events)

      for {{e, i}, r} <- Enum.zip(indexed, results) do
        case r do
          # A refusal is the error itself (research-6je.35): its id and status are the
          # result's.
          %{__exception__: true} = error ->
            group = Enum.find(groups_of(indexed), fn g -> Enum.any?(g, &(elem(&1, 1) == i)) end)
            range = elem(hd(group), 1)..elem(List.last(group), 1)
            chain? = length(group) > 1 or :linked in flags(elem(hd(group), 0))

            cond do
              not tb_error?(error) ->
                problem("result #{i}: error #{inspect(error.__struct__)}")

              error.id != e.id ->
                problem("result #{i} names #{inspect(error.id)}, the event is #{inspect(e.id)}")

              error.index != i ->
                problem("result #{i}: error index #{error.index}")

              chain? and error.chain != range ->
                problem(
                  "result #{i}: chain #{inspect(error.chain)}, the group is #{inspect(range)}"
                )

              not chain? and error.chain != nil ->
                problem("result #{i}: chain #{inspect(error.chain)} for an unlinked event")

              source in [:transfers, :accounts] and error.path != [source, i] ->
                problem("result #{i}: path #{inspect(error.path)}")

              error.status == :linked_event_chain_open and
                  (i != range.last or error.fields != [:flags]) ->
                problem(
                  "result #{i}: linked_event_chain_open with fields #{inspect(error.fields)}"
                )

              true ->
                :ok
            end

            if MapSet.member?(before, {kind, e.id}),
              do: unchanged(kind, e.id),
              else: absent(kind, e.id)

            if error.status != :linked_event_failed,
              do:
                update(
                  &put_in(
                    &1,
                    [:failures, {kind, ID.to_wire(e.id)}],
                    {error.status, to_raw(kind, e)}
                  )
                )

          entry ->
            check_entries(kind, [e], [entry], before)
        end
      end

      # A group of new events: all stored or all refused (a linked chain is one unit).
      for g <- groups_of(indexed),
          Enum.all?(g, fn {e, _} -> not MapSet.member?(before, {kind, e.id}) end) do
        refused =
          Enum.count(g, fn {_, i} -> match?(%{__exception__: true}, Enum.at(results, i)) end)

        if refused not in [0, length(g)],
          do:
            problem("a group of new events was partly stored: #{refused} of #{length(g)} refused")
      end
    end
  end

  defp send_and_check_reply(shape, source, requests, result, calls, prediction, before) do
    reply =
      case {shape, result} do
        {:row, {:ok, record}} ->
          {:ok,
           %{
             account: Map.get(record.__metadata__, :tigerbeetle_accounts, :missing),
             transfer: Map.get(record.__metadata__, :tigerbeetle_transfers, :missing)
           }}

        {_, {:error, error}} ->
          check_error_shape(shape, requests, source, error)
          {:error, flatten(error)}
      end

    case reply do
      {:ok, by_kind} ->
        for {kind, events} <- requests,
            events != [] or by_kind[kind] not in [:missing, []],
            do: check_entries(kind, events, by_kind[kind], before)

      {:error, errors} ->
        check_errors(shape, requests, errors, before)
    end

    check_prediction(prediction, reply)

    reply =
      case reply do
        {:ok, by_kind} -> {:ok, by_kind}
        {:error, errors} -> {:error, Enum.filter(errors, &tb_error?/1)}
      end

    {reply, calls}
  end

  # design.md section 6, item 7: one Ash Invalid error that holds the TigerBeetle errors
  # in index order; each error names its event; `chain` is the group range of a linked
  # event and nil otherwise; a list source gives the path [source, index]; a group of new
  # events gives at most one error; linked_event_chain_open sits on the last event of the
  # group, field flags.
  defp check_error_shape(_shape, requests, source, error) do
    tb = Enum.filter(flatten(error), &tb_error?/1)

    if tb != [] do
      case error do
        %Ash.Error.Invalid{errors: direct} ->
          if Enum.filter(direct, &tb_error?/1) != tb,
            do:
              problem(
                "TigerBeetle errors are not the direct errors of one Invalid: #{inspect(error.__struct__)}"
              )

        other ->
          problem("an error reply is not one Ash Invalid error: #{inspect(other.__struct__)}")
      end

      if Enum.map(tb, & &1.index) != Enum.sort(Enum.map(tb, & &1.index)) do
        text = "errors not in index order: #{inspect(Enum.map(tb, & &1.index))}"
        problem(text)
      end

      for {kind, events} <- requests, events != [] do
        mine = Enum.filter(tb, &(error_kind(&1) == kind))
        groups = groups_of(Enum.with_index(events))

        for err <- mine do
          event = Enum.at(events, err.index)
          group = Enum.find(groups, fn g -> Enum.any?(g, &(elem(&1, 1) == err.index)) end)
          range = group && elem(hd(group), 1)..elem(List.last(group), 1)
          chain? = group != nil and (length(group) > 1 or :linked in flags(elem(hd(group), 0)))

          cond do
            event == nil ->
              problem("error index #{err.index} has no event")

            err.id != event.id ->
              problem(
                "error at index #{err.index} names #{inspect(err.id)}, the event is #{inspect(event.id)}"
              )

            chain? and err.chain != range ->
              problem(
                "error at index #{err.index}: chain #{inspect(err.chain)}, the group is #{inspect(range)}"
              )

            not chain? and err.chain != nil ->
              problem(
                "error at index #{err.index}: chain #{inspect(err.chain)} for an unlinked event"
              )

            source in [:transfers, :accounts] and err.path != [source, err.index] ->
              problem(
                "error at index #{err.index}: path #{inspect(err.path)}, expected #{inspect([source, err.index])}"
              )

            err.status == :linked_event_chain_open and
                (err.index != elem(List.last(group), 1) or err.fields != [:flags]) ->
              problem(
                "linked_event_chain_open at index #{err.index} with fields #{inspect(err.fields)}"
              )

            true ->
              :ok
          end
        end

        # A group of new events: at most one error (its cause).
        for g <- groups, Enum.all?(g, fn {e, _} -> not stored?(kind, e.id) end) do
          n = Enum.count(mine, fn err -> Enum.any?(g, &(elem(&1, 1) == err.index)) end)
          if n > 1, do: problem("a group of new events gave #{n} errors")
        end
      end
    end
  end

  defp check_entries(kind, events, entries, before) do
    if not is_list(entries) or length(entries) != length(events) do
      problem("#{kind}: #{length(events)} events, entries #{inspect(entries)}")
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

  # Generic actions: the events that no error covers were stored (design.md section 6,
  # item 7). Row actions: a failed action stored no new Transfer (research-6je.43); an
  # Account left by the rolled-back row is allowed (design.md section 4.4, item 2).
  defp check_errors(shape, requests, errors, before) do
    tb = Enum.filter(errors, &tb_error?/1)
    failed_kinds = tb |> Enum.map(&error_kind/1) |> Enum.uniq()

    if length(failed_kinds) > 1,
      do: problem("errors of two kinds in one action: #{inspect(summary(tb))}")

    failed_at =
      case failed_kinds do
        [kind | _] -> Enum.find_index(requests, fn {k, _} -> k == kind end)
        [] -> -1
      end

    for {{kind, events}, r} <- Enum.with_index(requests) do
      covered =
        if r == failed_at,
          do: tb |> Enum.flat_map(&Enum.to_list(&1.chain || &1.index..&1.index)) |> MapSet.new(),
          else: MapSet.new()

      for {e, i} <- Enum.with_index(events) do
        cond do
          MapSet.member?(before, {kind, e.id}) ->
            unchanged(kind, e.id)

          shape == :row and kind == :transfer ->
            if raw_lookup(:transfer, e.id) != nil do
              problem("the row rolled back, but its new Transfer #{inspect(e.id)} is stored")

              learn(kind, e, nil)
            end

          shape == :row ->
            # An Account of a rolled-back row: allowed either way.
            if raw_lookup(kind, e.id) != nil, do: learn(kind, e, nil)

          failed_at == -1 or r > failed_at or MapSet.member?(covered, i) ->
            absent(kind, e.id)

          true ->
            learn(kind, e, nil)
        end
      end
    end

    # Remember each failed cause with the event as sent, for the retry prediction.
    for err <- tb, err.status != :linked_event_failed do
      kind = error_kind(err)
      {_, events} = Enum.find(requests, fn {k, _} -> k == kind end)

      if e = Enum.at(events, err.index),
        do:
          update(
            &put_in(&1, [:failures, {kind, ID.to_wire(e.id)}], {err.status, to_raw(kind, e)})
          )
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

        # A pending closing Transfer closes its Account(s); the model's Account changes too.
        if kind == :transfer and record.flags.pending and
             (record.flags.closing_debit or record.flags.closing_credit) do
          if record.flags.closing_debit, do: close_account(record.debit_account_id)
          if record.flags.closing_credit, do: close_account(record.credit_account_id)
        end
    end
  end

  defp close_account(wire_id) do
    update(fn st ->
      case st.stored[{:account, wire_id}] do
        nil ->
          st

        entry ->
          put_in(st, [:stored, {:account, wire_id}], %{
            entry
            | record: %{entry.record | flags: %{entry.record.flags | closed: true}}
          })
      end
    end)
  end

  defp unchanged(kind, id) do
    case run_state().stored[{kind, ID.to_wire(id)}] do
      nil ->
        :ok

      %{record: model} ->
        case raw_lookup(kind, id) do
          nil ->
            problem("#{kind} #{inspect(id)} disappeared")

          ^model ->
            :ok

          other when kind == :account ->
            if strip_balances(other) == strip_balances(model),
              do: :ok,
              else: problem("account #{inspect(id)} changed: #{inspect(other.flags)}")

          other ->
            problem("#{kind} #{inspect(id)} changed: #{inspect(other)}")
        end
    end
  end

  defp absent(kind, id) do
    if raw_lookup(kind, id) != nil,
      do: problem("#{kind} #{inspect(id)} was refused or not sent, but TigerBeetle has it")
  end

  defp strip_balances(a),
    do: %{a | debits_pending: 0, debits_posted: 0, credits_pending: 0, credits_posted: 0}

  # The fields of the stored record that differ from the input. A post or void takes a
  # zero field from its pending Transfer; its amount follows the AMOUNT_MAX and void rules;
  # a balancing Transfer stores at most its amount.
  defp field_mismatch(:account, input, stored) do
    for f <- [:id, :ledger, :code, :user_data_128, :user_data_64, :user_data_32, :flags],
        Map.fetch!(input, f) != Map.fetch!(stored, f),
        do: f
  end

  defp field_mismatch(:transfer, input, stored) do
    if input.flags.post_pending_transfer or input.flags.void_pending_transfer do
      case run_state().stored[{:transfer, input.pending_id}] do
        nil ->
          [:pending_id]

        %{record: pending} ->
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
      balancing? = input.flags.balancing_debit or input.flags.balancing_credit

      fields = [
        :id,
        :debit_account_id,
        :credit_account_id,
        :pending_id,
        :user_data_128,
        :user_data_64,
        :user_data_32,
        :timeout,
        :ledger,
        :code,
        :flags
      ]

      own = for f <- fields, Map.fetch!(input, f) != Map.fetch!(stored, f), do: f

      amount_ok? =
        if balancing?, do: stored.amount <= input.amount, else: stored.amount == input.amount

      imported_ok? = not input.flags.imported or stored.timestamp == input.timestamp

      own ++
        if(amount_ok?, do: [], else: [:amount]) ++ if(imported_ok?, do: [], else: [:timestamp])
    end
  end

  defp zero?(v), do: v in [0, @zero]

  ## Predictions for retries (TigerBeetle as the oracle)

  # For each group of the batch, the expected result of the extension:
  #   * a group with a stored event (design.md section 6, item 10; ADR 0007): the cause is
  #     the first stored event (the earlier events are new, valid plain Transfers, so they
  #     do not fail on their own). A cause whose own status is not `exists` gives one
  #     error. A cause `exists` is settled by the lookup: the events before it are
  #     linked_event_failed; each later event is linked_event_failed when not stored, and
  #     TigerBeetle's own status otherwise. All `exists` with the cause first is a success.
  #   * a group of new events whose first try failed, sent again unchanged: the same cause
  #     fails again, with id_already_failed after a transient status and the same status
  #     after a validation status; one error.
  #   * other groups: :unknown (consistency checks only).
  defp predict(kind, events) do
    if mixed_imported?(events),
      do: unknown_groups(events),
      else: predict_groups(kind, events)
  end

  # TigerBeetle checks over the whole batch that imported and non-imported events do not
  # mix; the per-event oracle does not see that check.
  defp mixed_imported?(events),
    do: events |> Enum.map(&(:imported in flags(&1))) |> Enum.uniq() |> length() > 1

  defp unknown_groups(events) do
    for group <- groups_of(Enum.with_index(events)) do
      range = elem(hd(group), 1)..elem(List.last(group), 1)
      chain? = length(group) > 1 or :linked in flags(elem(hd(group), 0))

      %{
        range: range,
        chain?: chain?,
        kind: :stored,
        expect: :unknown,
        cause: nil,
        cause_status: nil
      }
    end
  end

  defp predict_groups(kind, events) do
    events
    |> Enum.with_index()
    |> groups_of()
    |> Enum.map(fn group ->
      range = elem(hd(group), 1)..elem(List.last(group), 1)
      chain? = length(group) > 1 or :linked in flags(elem(hd(group), 0))
      stored_at = Enum.find_index(group, fn {e, _} -> stored?(kind, e.id) end)
      # An open chain: its last event is linked (TigerBeetle answers linked_event_chain_open).
      open? = :linked in flags(elem(List.last(group), 0))
      base = %{range: range, chain?: chain?, open?: open?, kind: :stored}

      cond do
        stored_at == nil ->
          predict_failed_before(kind, group, base)

        stored_at > 0 and
            not Enum.all?(Enum.take(group, stored_at), fn {e, _} -> new_valid_plain?(kind, e) end) ->
          Map.merge(base, %{expect: :unknown, cause: nil, cause_status: nil})

        true ->
          {cause, cause_i} = Enum.at(group, stored_at)
          cause_status = oracle(kind, cause)
          base = Map.merge(base, %{cause: cause_i, cause_status: cause_status})

          expect =
            cond do
              not chain? ->
                if cause_status == :exists,
                  do: {:entries, [{cause_i, stored_timestamp(kind, cause.id)}]},
                  else: {:errors, [%{index: cause_i, status: cause_status, chain: nil}]}

              cause_status != :exists ->
                {:errors, [%{index: cause_i, status: cause_status, chain: range}]}

              true ->
                verdicts =
                  Enum.map(group, fn {e, i} ->
                    cond do
                      i < cause_i -> {i, :linked_event_failed}
                      i == cause_i -> {i, :exists}
                      not stored?(kind, e.id) -> {i, :linked_event_failed}
                      true -> {i, oracle(kind, e)}
                    end
                  end)

                if stored_at == 0 and Enum.all?(verdicts, &(elem(&1, 1) == :exists)),
                  do: {:entries, for({e, i} <- group, do: {i, stored_timestamp(kind, e.id)})},
                  else:
                    {:errors,
                     for(
                       {i, st} <- verdicts,
                       st != :exists,
                       do: %{index: i, status: st, chain: range}
                     )}
            end

          Map.put(base, :expect, expect)
      end
    end)
  end

  defp predict_failed_before(kind, group, base) do
    failures = run_state().failures

    cause_at =
      Enum.find_index(group, fn {e, _} -> Map.has_key?(failures, {kind, ID.to_wire(e.id)}) end)

    cond do
      cause_at == nil ->
        Map.merge(base, %{expect: :unknown, cause: nil, cause_status: nil})

      not Enum.all?(Enum.take(group, cause_at), fn {e, _} -> new_valid_plain?(kind, e) end) ->
        Map.merge(base, %{expect: :unknown, cause: nil, cause_status: nil})

      true ->
        {cause, cause_i} = Enum.at(group, cause_at)
        {first, raw} = failures[{kind, ID.to_wire(cause.id)}]
        chain = if base.chain?, do: base.range, else: nil

        # A transient status burns the id, whatever the content; an input-only status comes
        # again only for the identical event. Others depend on the state: no prediction.
        status =
          cond do
            first in @transient -> :id_already_failed
            first in @input_only and to_raw(kind, cause) == raw -> first
            true -> nil
          end

        if status == nil or (base[:open?] and cause_i == base.range.last) do
          Map.merge(base, %{expect: :unknown, cause: nil, cause_status: nil})
        else
          Map.merge(base, %{
            kind: :failed_before,
            cause: cause_i,
            cause_status: status,
            expect: {:errors, [%{index: cause_i, status: status, chain: chain}]}
          })
        end
    end
  end

  defp groups_of(indexed) do
    {groups, current} =
      Enum.reduce(indexed, {[], []}, fn {e, _} = item, {groups, current} ->
        current = [item | current]

        if :linked in flags(e),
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
      e.debit_account_id != e.credit_account_id and e.amount > 0 and flags(e) -- [:linked] == [] and
      e[:ledger] == s.ledger
  end

  defp new_valid_plain?(:account, _e), do: false

  defp stored_timestamp(kind, id), do: run_state().stored[{kind, ID.to_wire(id)}].timestamp

  # TigerBeetle's status for a stored event sent alone. A linked event goes first in a
  # two-event chain whose terminator cannot be created (debit = credit, or ledger 0); the
  # chain fails on the stored event, so nothing is created.
  defp oracle(kind, e) do
    raw = to_raw(kind, e)
    conn = run_state().conn

    if raw_lookup(kind, e.id) == nil,
      do: raise("oracle on an event that is not stored: #{inspect(e)}")

    batch = if raw.flags.linked, do: [raw, terminator(kind, raw)], else: [raw]

    {:ok, [%{status: status} | _]} =
      case kind do
        :transfer -> Connection.create_transfers(conn, batch)
        :account -> Connection.create_accounts(conn, batch)
      end

    status
  end

  defp terminator(:transfer, raw) do
    [a | _] = run_state().plain
    a = ID.to_wire(a)

    %TigerBeetlex.Transfer{
      id: TigerBeetlex.ID.generate(),
      debit_account_id: a,
      credit_account_id: a,
      amount: 1,
      ledger: run_state().ledger,
      code: 1,
      flags: %TigerBeetlex.TransferFlags{imported: raw.flags.imported},
      timestamp: if(raw.flags.imported, do: raw.timestamp, else: 0)
    }
  end

  defp terminator(:account, _raw),
    do: %TigerBeetlex.Account{id: TigerBeetlex.ID.generate(), ledger: 0, code: 1}

  # Compares the reply with each predicted group; stores the confirmed groups for the
  # caller (outcomes count only after confirmation).
  # A generic action: compare result by result. A predicted success: every event `exists`
  # with its stored timestamp. A predicted failure: the predicted errors; in a group settled
  # by the lookup the other events `exists`; in a chain whose cause is not `exists` the
  # other events are linked_event_failed.
  defp check_prediction(prediction, {:results, results}) do
    confirmed =
      for %{expect: expect, range: range} = g <- prediction, expect != :unknown do
        wanted =
          case expect do
            {:entries, expected} ->
              Map.new(expected, fn {i, ts} -> {i, {:exists, ts}} end)

            {:errors, expected} ->
              by_index = Map.new(expected, &{&1.index, {:refused, &1.status, &1.chain}})

              Map.new(range, fn i ->
                cond do
                  Map.has_key?(by_index, i) ->
                    {i, by_index[i]}

                  g.cause_status == :exists ->
                    {i, :exists}

                  g[:open?] and i == range.last ->
                    {i, {:refused, :linked_event_chain_open, range}}

                  true ->
                    {i, {:refused, :linked_event_failed, if(g.chain?, do: range)}}
                end
              end)
          end

        ok? =
          Enum.all?(wanted, fn {i, want} ->
            got = Enum.at(results, i)

            matches? =
              case {want, got} do
                {{:exists, ts}, %{status: :exists, timestamp: ts}} ->
                  true

                {:exists, %{status: :exists}} ->
                  true

                {{:refused, status, chain}, %{__exception__: true, status: status, chain: chain}} ->
                  true

                _ ->
                  false
              end

            matches? or
              problem(
                "event #{i}: predicted #{inspect(want)}, got #{inspect(summary_result(got))}"
              )
          end)

        if ok?, do: g
      end

    Process.put(:confirmed_groups, Enum.reject(confirmed, &is_nil/1))
  end

  defp check_prediction(prediction, reply) do
    confirmed =
      for %{expect: expect, range: range} = g <- prediction, expect != :unknown do
        ok? =
          case {expect, reply} do
            {{:entries, expected}, {:ok, by_kind}} ->
              entries = by_kind |> Map.values() |> Enum.find(&(is_list(&1) and &1 != []))

              Enum.all?(expected, fn {i, ts} ->
                case Enum.at(entries || [], i) do
                  %{status: :exists, timestamp: ^ts} ->
                    true

                  other ->
                    problem(
                      "event #{i}: predicted exists with the stored timestamp #{ts}, got #{inspect(other)}"
                    )
                end
              end)

            {{:entries, _}, {:error, errors}} ->
              non_tb = Enum.reject(errors, &tb_error?/1)

              cond do
                non_tb != [] or in_range(errors, range) != [] ->
                  problem(
                    "group #{inspect(range)}: predicted a success (a true retry), got #{inspect(summary_all(errors))}"
                  )

                true ->
                  problem(
                    "group #{inspect(range)}: predicted a success, but the row action failed for #{inspect(summary_all(errors))}"
                  )
              end

            {{:errors, expected}, {:ok, _}} ->
              problem("group #{inspect(range)}: predicted #{inspect(expected)}, got a success")

            {{:errors, expected}, {:error, errors}} ->
              non_tb = Enum.reject(errors, &tb_error?/1)
              got = errors |> in_range(range) |> summary()

              cond do
                non_tb != [] ->
                  problem(
                    "group #{inspect(range)}: predicted #{inspect(expected)}, got non-TigerBeetle errors #{inspect(summary_all(non_tb))}"
                  )

                Enum.sort_by(got, & &1.index) != expected ->
                  problem(
                    "group #{inspect(range)}: predicted #{inspect(expected)}, got #{inspect(got)}"
                  )

                true ->
                  true
              end
          end

        if ok?, do: g
      end

    Process.put(:confirmed_groups, Enum.reject(confirmed, &is_nil/1))
  end

  defp summary_result(%{__exception__: true} = e),
    do: %{status: e.status, index: e.index, chain: e.chain}

  defp summary_result(r), do: r

  defp in_range(errors, range), do: Enum.filter(errors, &(tb_error?(&1) and &1.index in range))

  defp summary(errors),
    do: Enum.map(errors, &%{index: &1.index, status: &1.status, chain: &1.chain})

  defp summary_all(errors),
    do:
      Enum.map(
        errors,
        &if(tb_error?(&1), do: %{index: &1.index, status: &1.status}, else: &1.__struct__)
      )

  ## Rows

  defp check_row(id) do
    expected = run_state().wallets[id]

    case {Wallet |> Ash.Query.filter(id == ^id) |> Ash.read!(), expected} do
      {[], nil} ->
        :ok

      {[row], %{deposit: d} = exp} when row.deposit == d ->
        if row.closed == Map.get(exp, :closed, false),
          do: :ok,
          else: problem("row #{inspect(id)}: expected closed #{Map.get(exp, :closed, false)}")

      {rows, exp} ->
        problem(
          "row #{inspect(id)}: expected #{inspect(exp && exp.deposit)}, found #{inspect(Enum.map(rows, & &1.deposit))}"
        )
    end
  end

  defp rows_on_ledger(ledger), do: Wallet |> Ash.Query.filter(ledger == ^ledger) |> Ash.count!()
  defp wallet_record(id), do: Wallet |> Ash.Query.filter(id == ^id) |> Ash.read_one!()

  defp pick_wallet(i, filter) do
    s = run_state()
    candidates = Enum.filter(s.wallet_order, &filter.(s.wallets[&1]))
    if id = pick(candidates, i), do: s.wallets[id]
  end

  defp hold_resolved?(pending_id) do
    wire = ID.to_wire(pending_id)

    Enum.any?(run_state().stored, fn
      {{:transfer, _}, %{record: r}} ->
        r.pending_id == wire and (r.flags.post_pending_transfer or r.flags.void_pending_transfer)

      _ ->
        false
    end)
  end

  defp update_wallet(id, fun), do: update(&%{&1 | wallets: Map.update!(&1.wallets, id, fun)})

  ## Refusals

  # The reply is an error that holds a TigerBeetle error naming the event (and only
  # TigerBeetle errors), with `fields` when given.
  defp refused_by_tigerbeetle?(reply, id, opts \\ [])

  defp refused_by_tigerbeetle?({:error, errors}, id, opts) do
    Enum.any?(
      errors,
      &(tb_error?(&1) and &1.id == id and (opts[:fields] == nil or &1.fields == opts[:fields]) and
          (opts[:status] == nil or &1.status == opts[:status]))
    )
  end

  defp refused_by_tigerbeetle?({:ok, _}, _id, _opts), do: false

  defp expect_ok({:ok, _}, name), do: outcome(name)

  defp expect_ok({:error, errors}, name),
    do: problem("#{name}: expected a success, got #{inspect(summary(errors))}")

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

    records =
      accounts
      |> Enum.chunk_every(@lookup_chunk)
      |> Enum.flat_map(fn chunk ->
        {:ok, records} = Connection.lookup_accounts(s.conn, chunk)
        records
      end)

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

  def gaps, do: run_state().gaps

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

  ## Request counting (the telemetry of AshTigerBeetle.Client, as AshTigerBeetle.Test)

  defp count_calls(fun) do
    me = self()
    ref = make_ref()
    handler = {__MODULE__, ref}

    :ok =
      :telemetry.attach(
        handler,
        [:ash_tigerbeetle, :client, :request, :stop],
        &__MODULE__.count_call/4,
        {me, ref}
      )

    result =
      try do
        fun.()
      after
        :telemetry.detach(handler)
      end

    {result, collect_calls(ref, %{})}
  end

  @doc false
  def count_call(_event, _measurements, metadata, {pid, ref}) do
    if metadata.caller == pid or pid in metadata.callers, do: send(pid, {ref, metadata.operation})
  end

  defp collect_calls(ref, acc) do
    receive do
      {^ref, op} -> collect_calls(ref, Map.update(acc, op, 1, &(&1 + 1)))
    after
      0 -> acc
    end
  end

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

  defp flags(e), do: e[:flags] || []
  defp add_flag(e, flag), do: Map.update(e, :flags, [flag], &Enum.uniq([flag | &1]))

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
      timestamp: e[:timestamp] || 0,
      flags: struct(TigerBeetlex.TransferFlags, Enum.map(flags(e), &{&1, true}))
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
      flags: struct(TigerBeetlex.AccountFlags, Enum.map(flags(e), &{&1, true}))
    }
  end
end
