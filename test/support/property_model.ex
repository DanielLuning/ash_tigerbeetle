defmodule AshTigerBeetle.Test.PropertyModel do
  @moduledoc false
  # The model-based property suite. PropEr generates command sequences; each command goes
  # through Ash on the Wallet test resource. After each command, the records that the command
  # touched are read back with a raw tigerbeetlex connection (no AshTigerBeetle.Client), so a
  # read-path defect cannot hide a write-path defect.
  #
  # The model encodes the DESIGNED behaviour, not today's code: a
  # property that fails is a design gap or a bug and gets a ticket; the model is never bent
  # to fit the code.
  #
  # The checks:
  #
  #   * Each reply entry (id, status, timestamp) agrees with the raw lookup: `created` only
  #     for an id that the model did not store, `exists` only for one that it did, with the
  #     stored timestamp.
  #   * An error reply: one Ash Invalid error that holds the TigerBeetle errors in index
  #     order; each error's id is the id of the event at its index; `chain` is the model's
  #     own group range for a linked event and nil otherwise; a list source gives the path
  #     [argument, index]; a group of new events gives at most one error;
  #     linked_event_chain_open sits on the last event, field flags.
  #   * Generic actions: the events that no error covers were stored. Row actions: a failed
  #     action stored no new Transfer (an Account left by a rolled-back row is allowed: an
  #     unreferenced Account is normal).
  #   * No hidden partial state: a row action sends several Transfers only as one linked
  #     chain, so an unlinked list on a row action is refused before any request. This is
  #     the extension's own requirement; what the app builds is not modelled.
  #   * A stored record never changes; a refused new event is not stored.
  #   * A Postgres row exists, with its deposit, only when its action succeeded.
  #   * Commands whose input is valid by construction succeed; refusals that the model
  #     builds on purpose come from TigerBeetle and name the event.
  #   * Input that cannot reach its field (a nil amount, a value out of range) is an error
  #     before any request.
  #   * A resend of a saved row action (its reply was lost) gives TigerBeetle's answer for
  #     the events it sends: `exists` is a success with the stored result, a different
  #     field is an error that names the event and rolls the row back. Whether the resend
  #     is identical, and what it does to the row, is the app's business; the test plays
  #     the app with `upsert?: true`.
  #   * Chain retries, id reuse and retries of refused events are predicted exactly, also a
  #     chain answered `exists`, which the extension settles with a lookup and TigerBeetle's
  #     `exists` rules. The oracle is TigerBeetle itself, never AshTigerBeetle.Exists: each
  #     stored event of the retry is sent alone through raw tigerbeetlex (a linked event with
  #     a dummy terminator that cannot be created). A raw send of a stored id creates
  #     nothing. A refused event is never sent raw: a transient status gives
  #     id_already_failed (the TigerBeetle docs of the create_transfers errors), a validation
  #     status gives the same status again.
  #   * The requests of a retry are counted: one create request, and one lookup only when a
  #     chain's cause is `exists`.
  #   * Policies: with an actor on the Payment resource, a policy refusal is
  #     Ash.Error.Forbidden before any request, with no event stored and no row written; a
  #     policy that needs the inserted row refuses every actor with CannotFilterCreates, and
  #     no actor with Forbidden.Policy (Ash 3.38.1); an allowed actor's action is checked
  #     like any other.
  #   * After the run, the balances of each Account agree with the model's Transfers.
  #
  # Ids, the ledger and every amount that depends on the state are made when a command
  # runs, not in the generator: the replica keeps its data across runs and shrinks, so a
  # generated id would be sent again by a shrink. Commands name earlier objects by index;
  # an index is taken modulo the list it names, and a command with nothing to name is
  # skipped (and counted as skipped).
  #
  # Not in the model, by decision: Ash bulk support (bulk is refused), concurrency, and the
  # statuses of new events (only their consistency with the database is checked).

  use PropCheck
  use PropCheck.StateM

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.Test.DataCase
  alias AshTigerBeetle.Test.Ledger.{Organization, Payment, Wallet}
  alias AshTigerBeetle.Type.ID
  alias TigerBeetlex.Connection

  require Ash.Query

  @key :ash_tigerbeetle_property
  @amount_max Bitwise.bsl(1, 128) - 1
  @zero <<0::128>>
  # A --development replica takes at most 253 events in one request.
  @lookup_chunk 200
  @lookups {__MODULE__, :lookups}

  # TigerBeetle 0.18.1: a later transfer with the same id gets id_already_failed.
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
      org: nil,
      payments: %{},
      payment_order: [],
      batches: [],
      stored: %{},
      failures: %{},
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

  # The counts are of calls, not of stored rows: a call that fails still counts (except an
  # open_wallet from a missing Account, which is always refused), and the command it
  # unlocks then records a skip, as before. They only keep the generator from drawing a
  # command whose input cannot exist yet: a skipped draw tests nothing,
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
      {1, {:call, __MODULE__, :retry_accounts, [nat(), account_variant()]}},
      # A new chain of two Accounts, retried at once: the only path where the lookup of a
      # chain answered `exists` compares an Account (a retry of a stored batch reaches it only
      # for a linked batch, and changes one field in five).
      {3, {:call, __MODULE__, :account_chain_retry, [account_variant()]}},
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
      # :policy_adjust_refused) occur in enough runs; it models no domain.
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

  # :same is 2 of 7: :account_chain_retry_exists needs it and a chain.
  defp account_variant,
    do:
      frequency([
        {2, :same},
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

  # The (tail, variant, field) combinations where a lookup rule (one of TigerBeetle's
  # `exists` rules) and its nearest wrong variant give different answers, and random ones.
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

    last = length(specs) - 1

    accounts =
      specs
      |> Enum.with_index()
      |> Enum.map(fn {spec, i} -> new_account(spec, i, linked? and i < last, s.ledger) end)

    {reply, _calls} =
      send_and_check(:generic, :accounts, [{:account, accounts}], fn ->
        run_generic(:create_accounts, :accounts, accounts)
      end)

    case reply do
      {:ok, _} ->
        for {spec, a} <- Enum.zip(specs, accounts), do: add_account(spec, a.id)

        update(&%{&1 | account_batches: &1.account_batches ++ [accounts]})
        outcome(:accounts_created)
        if linked? and many?(specs), do: outcome(:account_chain_created)

      {:error, errors} ->
        problem("new valid Accounts were refused: #{inspect(summary(errors))}")
    end

    done()
  end

  defp add_account(:limited, id), do: update(&%{&1 | limited: &1.limited ++ [id]})
  defp add_account(_spec, id), do: update(&%{&1 | plain: &1.plain ++ [id]})

  defp new_account(spec, i, linked?, ledger) do
    %{
      id: AshTigerBeetle.ID.generate(),
      ledger: ledger,
      code: 1,
      user_data_64: i,
      flags:
        if(spec == :limited, do: [:debits_must_not_exceed_credits], else: []) ++
          if(linked?, do: [:linked], else: [])
    }
  end

  def retry_accounts(i, variant),
    do: retry_accounts_on(pick(run_state().account_batches, i), variant)

  defp retry_accounts_on(nil, _variant), do: skipped(:retry_accounts)

  defp retry_accounts_on(accounts, variant) do
    changed =
      if variant == :same,
        do: accounts,
        else: List.update_at(accounts, -1, &change_account(&1, variant))

    prediction = predict(:account, changed)

    {_reply, confirmed} =
      retry_send(:generic, :accounts, :account, changed, prediction, fn ->
        run_generic(:create_accounts, :accounts, changed)
      end)

    # The lookup compares only the events after an `exists` cause in a chain. A batch that is
    # not linked has a group for each Account, and TigerBeetle compares each one itself.
    for g <- confirmed, g.chain?, g.cause_status == :exists, g.cause < g.range.last do
      if variant == :same,
        do: outcome(:account_chain_retry_exists),
        else: outcome(:account_chain_retry_changed)
    end

    done()
  end

  # A chain of two new Accounts, sent and then retried at once with a variant, which changes
  # the second Account: the one after the cause, which the lookup compares.
  def account_chain_retry(variant) do
    before = length(run_state().account_batches)
    open_accounts([:plain, :plain], true)

    case Enum.drop(run_state().account_batches, before) do
      [chain] -> retry_accounts_on(chain, variant)
      [] -> done()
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

  def open_wallet(from, deposit, missing_from?),
    do: open_wallet_on(pick(run_state().plain, from), deposit, missing_from?)

  defp open_wallet_on(nil, _deposit, _missing_from?), do: skipped(:open_wallet)

  defp open_wallet_on(from_id, deposit, missing_from?) do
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
  # and what it does to the row, is the app's business: the app writes the comparison. The
  # test plays the app: it resends with `upsert?: true`, the form that reaches TigerBeetle.
  # The extension's requirement: TigerBeetle's answer for each resent event is the result.
  # `exists` for both events is a success with the stored timestamps; a different field is
  # an error that names the event, and the row rolls back to its stored values.
  def retry_row(w, changed?), do: retry_row_on(pick_wallet(w, &(&1[:input] != nil)), changed?)

  defp retry_row_on(nil, _changed?), do: skipped(:retry_row)

  defp retry_row_on(wallet, changed?) do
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
      |> Ash.Changeset.for_create(
        input.action,
        wallet_input(input.ledger, input.deposit, input.from_id)
      )
      |> Ash.Changeset.force_change_attributes(ids)

    {account, transfer} = wallet_events(input, ids)
    create_opts = if opts[:retry], do: [upsert?: true], else: []

    result =
      send_and_check(:row, :static, [{:account, [account]}, {:transfer, [transfer]}], fn ->
        Ash.create(changeset, create_opts)
      end)

    {reply, _calls} = result

    unless opts[:retry] do
      if match?({:ok, _}, reply), do: add_wallet(input, ids)
      check_row(ids.id)
    end

    result
  end

  # The input of the :open and :hold actions of Wallet.
  defp wallet_input(ledger, deposit, from),
    do: %{ledger: ledger, deposit: deposit, from_account_id: from}

  defp add_wallet(input, ids) do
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

  # mode :new sends a new top-up. :retry_same and :retry_changed resend the last top-up id
  # through the action (its first reply was lost), with the same or another amount. The
  # action builds its event from the row as it is now (user_data_64 is the new deposit),
  # so a resend can differ from the stored event: that is the app's business. The
  # extension's requirement: TigerBeetle's answer for the event the
  # action sends is the result; on an error the row rolls back.
  def top_up(w, from, amount, mode) do
    s = run_state()
    filter = if mode == :new, do: & &1, else: &(&1[:last_top_up] != nil)

    with %{} = wallet <- pick_wallet(w, filter),
         from_id when not is_nil(from_id) <- pick(s.plain, from) do
      top_up_on(s, wallet, from_id, amount, mode)
    else
      _ -> skipped(:top_up)
    end
  end

  defp top_up_on(s, wallet, from_id, amount, mode) do
    {id, from_id, amount} =
      case mode do
        :new ->
          {AshTigerBeetle.ID.generate(), from_id, amount}

        :retry_same ->
          {wallet.last_top_up.id, wallet.last_top_up.debit_account_id, wallet.last_top_up.amount}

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

    top_up_outcome(expected, reply, event, wallet)

    # On an error the row rolls back to its stored deposit.
    check_row(wallet.id)
    done()
  end

  defp top_up_outcome(:created, {:ok, _}, event, wallet) do
    update_wallet(wallet.id, &Map.merge(&1, %{deposit: event.user_data_64, last_top_up: event}))
    outcome(:topped_up)
  end

  defp top_up_outcome(:created, {:error, e}, _event, _wallet),
    do: problem("a valid top-up was refused: #{inspect(summary(e))}")

  defp top_up_outcome(:exists, {:ok, _}, event, wallet) do
    # The row change of a true resend is the app's business: take the row as it is.
    update_wallet(wallet.id, &%{&1 | deposit: event.user_data_64})
    outcome(:top_up_retry_exists)
  end

  defp top_up_outcome(:exists, {:error, e}, _event, _wallet),
    do: problem("a top-up resend that TigerBeetle answers exists failed: #{inspect(summary(e))}")

  defp top_up_outcome(status, {:error, _} = reply, event, _wallet) do
    if refused_by_tigerbeetle?(reply, event.id, status: status),
      do: outcome(:top_up_retry_refused),
      else: problem("a top-up resend: expected #{status} on the Transfer, got #{inspect(reply)}")
  end

  defp top_up_outcome(status, {:ok, _}, _event, _wallet),
    do: problem("a top-up resend that TigerBeetle answers #{status} succeeded")

  def close(w, to, missing_to?) do
    s = run_state()

    with %{} = wallet <- pick_wallet(w, &(not &1.hold)),
         to_id when not is_nil(to_id) <- pick(s.plain, to) do
      close_on(s, wallet, to_id, missing_to?)
    else
      _ -> skipped(:close)
    end
  end

  defp close_on(s, wallet, to_id, missing_to?) do
    to_id = if missing_to?, do: AshTigerBeetle.ID.generate(), else: to_id
    transfer_id = AshTigerBeetle.ID.generate()

    transfer =
      DataCase.transfer_input(s.ledger, wallet.account_id, to_id,
        id: transfer_id,
        amount: wallet.deposit,
        code: 4
      )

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
        # A close is an update; the row stays, marked closed.
        update(fn st -> put_in(st.wallets[wallet.id][:closed], true) end)
        outcome(:closed)

      true ->
        problem("a valid close was refused: #{inspect(reply)}")
    end

    check_row(wallet.id)
    done()
  end

  def post_hold(w, amount_kind), do: post_hold_on(pick_wallet(w, & &1.hold), amount_kind)

  defp post_hold_on(nil, _amount_kind), do: skipped(:post_hold)

  defp post_hold_on(wallet, amount_kind) do
    # Any stored post or void of this hold, also one from a list command.
    resolved? = hold_resolved?(wallet.id)

    amount = post_amount(amount_kind, wallet.hold_amount)

    post = resolution(wallet.id, amount, :post_pending_transfer)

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
  end

  # A post or a void of the pending Transfer `pending_id`, with a new id unless one is given.
  defp resolution(pending_id, amount, flag, id \\ AshTigerBeetle.ID.generate()),
    do: %{id: id, pending_id: pending_id, amount: amount, flags: [flag]}

  defp post_amount(:max, _hold_amount), do: @amount_max
  defp post_amount(:exact, hold_amount), do: hold_amount
  defp post_amount(:partial, hold_amount), do: max(hold_amount - 1, 1)
  defp post_amount(:too_much, hold_amount), do: hold_amount + 1

  def void_hold(w), do: void_hold_on(pick_wallet(w, & &1.hold))

  defp void_hold_on(nil), do: skipped(:void_hold)

  defp void_hold_on(wallet) do
    # Any stored post or void of this hold, also one from a list command.
    resolved? = hold_resolved?(wallet.id)

    void = resolution(wallet.id, 0, :void_pending_transfer)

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
  end

  ## Commands: lists and chains

  def transfers(path, groups, open?) do
    s = run_state()

    if s.plain == [] do
      skipped(:transfers)
    else
      last_group = length(groups) - 1

      events =
        groups
        |> Enum.with_index()
        |> Enum.flat_map(fn {group, gi} ->
          linked_events(group, open? and gi == last_group, s)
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

  # The events of one group: each event but the last is linked, and the last too when the
  # group leaves its chain open.
  defp linked_events(group, open_end?, s) do
    last = length(group) - 1

    group
    |> Enum.map(&build_event(&1, s))
    |> Enum.with_index()
    |> Enum.map(fn {event, i} ->
      if i < last or open_end?, do: add_flag(event, :linked), else: event
    end)
  end

  defp count_transfer_outcomes(path, events, reply) do
    groups = groups_of(Enum.with_index(events))
    if match?({:ok, _}, reply), do: stored_chain_outcomes(path, events, groups)
    chain_error_outcomes(reply)
    singles = for [{e, _}] <- groups, do: e
    if path == :generic and many?(singles), do: list_outcomes(singles, reply)
    if Enum.any?(events, &plain_zero_stored?/1), do: outcome(:amount_zero_stored)
  end

  defp stored_chain_outcomes(path, events, groups) do
    if path == :fund_many and one_business_transaction?(events), do: outcome(:row_chain_stored)
    if Enum.any?(groups, &many?/1), do: outcome(:chain_stored)
  end

  # A stored Transfer of amount 0 with no flag but `linked`.
  defp plain_zero_stored?(event),
    do: event.amount == 0 and flags(event) -- [:linked] == [] and stored?(:transfer, event.id)

  defp chain_error_outcomes({:error, errors}) do
    if Enum.any?(errors, &(&1.status == :linked_event_chain_open)), do: outcome(:chain_open)

    if Enum.any?(errors, &(&1.chain != nil and &1.status not in [:linked_event_chain_open])),
      do: outcome(:chain_failed)
  end

  defp chain_error_outcomes(_reply), do: :ok

  # A list of events that are not linked: stored whole, or refused in part.
  defp list_outcomes(_singles, {:ok, _}), do: outcome(:list_stored)

  defp list_outcomes(singles, {:error, _}) do
    if Enum.any?(singles, &stored?(:transfer, &1.id)), do: outcome(:list_partly_refused)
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
  # (after the cause) is where the lookup of a chain answered `exists` compares: a plain
  # Transfer, a post with AMOUNT_MAX, a void with amount 0, a pending Transfer posted before
  # the retry, a partial post (amount below its pending, with its own user_data_64), a full
  # post, a balancing Transfer, a closing pending Transfer (its Account is closed before the
  # retry), or an imported chain.
  def chain_retry({tail, variant, field}, path) do
    s = run_state()

    variant =
      if tail == :imported and variant in [:prepend, :reuse_first], do: :same, else: variant

    with true <- many?(s.plain),
         {:ok, chain} <- build_chain(tail, s) do
      case send_transfers(path, chain) do
        {{:ok, _}, _} -> retry_stored_chain(chain, path, tail, variant, field)
        {{:error, _}, _} -> outcome({:skipped, :chain_retry_refused})
      end

      done()
    else
      _ -> skipped(:chain_retry)
    end
  end

  defp retry_stored_chain(chain, path, tail, variant, field) do
    update(&%{&1 | batches: &1.batches ++ [chain]})
    if path == :fund_many, do: outcome(:row_chain_stored)
    outcome(:chain_stored)
    if tail == :pending_posted, do: post_pending(List.last(chain))

    events = vary(chain, variant, field, run_state())
    prediction = predict(:transfer, events)
    {_reply, confirmed} = retry_send(path, :transfers, :transfer, events, prediction, nil)
    retry_outcomes(events, variant, confirmed)
    tail_outcomes(tail, variant, field, events, confirmed)
  end

  # A refused event or chain, sent again unchanged: a transient cause burns its id
  # (id_already_failed); a validation cause fails the same way again.
  def failed_retry(cause, chain?, path) do
    s = run_state()

    if many?(s.plain) do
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
    else
      skipped(:failed_retry)
    end
  end

  # An outcome counts only when the event it names is after an `exists` cause in a chain
  # and the reply confirmed the prediction.
  defp tail_outcomes(tail, variant, field, events, confirmed) do
    with true <- lookup_compared?(confirmed, length(events) - 1),
         name when name != nil <- tail_outcome(tail, variant, field),
         do: outcome(name)

    if tail == :imported and confirmed != [], do: outcome(:imported_retried)
  end

  defp tail_outcome(:post_max, :same, _field), do: :lookup_post_max
  defp tail_outcome(:void_zero, :same, _field), do: :lookup_void_zero
  defp tail_outcome(:pending_posted, :same, _field), do: :lookup_after_post
  defp tail_outcome(:post_partial, :change_later, :amount_max), do: :lookup_partial_post_max
  defp tail_outcome(:post_full, :change_later, :amount_zero), do: :lookup_post_zero

  defp tail_outcome(:post_partial, :change_later, :user_data_zero),
    do: :lookup_post_user_data_zero

  defp tail_outcome(_tail, :change_later, :two_fields), do: :lookup_two_fields
  defp tail_outcome(:balancing, :change_later, :amount), do: :lookup_balancing_up
  defp tail_outcome(:balancing, :change_later, :amount_down), do: :lookup_balancing_down
  defp tail_outcome(:closing, :same, _field), do: :retry_after_close
  defp tail_outcome(_tail, _variant, _field), do: nil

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
    post = resolution(pending.id, @amount_max, :post_pending_transfer)

    send_transfers(:generic, [post])
  end

  defp retry_outcomes(events, variant, confirmed) do
    for g <- confirmed do
      variant_outcome(variant, g.expect, g)
      failed_before_outcome(g)
    end

    _ = events
  end

  # The outcome of a confirmed group of a retry, by the variant of the retry.
  defp variant_outcome(:same, {:entries, _}, _g), do: outcome(:retry_exists)

  defp variant_outcome(:change_first, {:errors, _}, g) do
    if g.cause == g.range.first and g.cause_status != :exists,
      do: outcome(:retry_changed_first)
  end

  defp variant_outcome(:change_later, {:errors, errs}, g) do
    if g.cause_status == :exists and
         Enum.any?(errs, &(&1.index > g.cause and &1.status != :linked_event_failed)),
       do: outcome(:retry_changed_later)
  end

  defp variant_outcome(:reuse_first, {:errors, errs}, g) do
    if g.cause_status == :exists and
         Enum.any?(errs, &(&1.index > g.cause and &1.status == :linked_event_failed)),
       do: outcome(:retry_reused_id)
  end

  defp variant_outcome(:prepend, {:errors, errs}, g) do
    if g.cause_status == :exists and Enum.any?(errs, &(&1.index < g.cause)),
      do: outcome(:retry_cause_in_middle)
  end

  defp variant_outcome(_variant, _expect, _g), do: :ok

  defp failed_before_outcome(%{kind: :failed_before, cause_status: :id_already_failed}),
    do: outcome(:retry_id_already_failed)

  defp failed_before_outcome(%{kind: :failed_before}), do: outcome(:retry_validation_again)
  defp failed_before_outcome(_g), do: :ok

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
        [head | Enum.map(tail, &fresh_in_place(&1, s))] ++ rest
    end
  end

  defp vary(events, :prepend, _field, s), do: [add_flag(fresh_plain(s), :linked) | events]

  # A new plain event in the place of `event`, linked when `event` is.
  defp fresh_in_place(event, s),
    do: Map.put(fresh_plain(s), :flags, if(:linked in flags(event), do: [:linked], else: []))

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
    DataCase.transfer_input(s.ledger, a, b)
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

    DataCase.transfer_input(s.ledger, debit, credit, amount: amount)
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

        resolution(pending_id, amount, :post_pending_transfer)
    end
  end

  defp build_event({:void, h, kind}, s) do
    case pick(s.holds, h) do
      nil ->
        build_event({:bad, :missing_pending}, s)

      pending_id ->
        amount = if kind == :zero, do: 0, else: pending_amount(pending_id)

        resolution(pending_id, amount, :void_pending_transfer)
    end
  end

  defp build_event({:bad, kind}, s) do
    [a | _] = s.plain

    base = DataCase.transfer_input(s.ledger, a, a)

    case kind do
      :missing_debit ->
        %{base | debit_account_id: AshTigerBeetle.ID.generate()}

      :missing_credit ->
        %{base | credit_account_id: AshTigerBeetle.ID.generate()}

      :same_accounts ->
        base

      :missing_pending ->
        resolution(AshTigerBeetle.ID.generate(), 1, :post_pending_transfer, base.id)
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
  # partial state). Any other list is refused before a request.
  defp send_transfers(path, events, prediction \\ [])

  defp send_transfers(:generic, events, prediction) do
    send_and_check(
      :generic,
      :transfers,
      [{:transfer, events}],
      fn -> run_generic(:create_transfers, :transfers, events) end,
      prediction
    )
  end

  defp send_transfers(:fund_many, events, prediction) do
    s = run_state()

    changeset =
      Wallet
      |> Ash.Changeset.for_create(:fund_many, fund_many_input(s, events))
      |> Ash.Changeset.force_change_attributes(%{
        id: AshTigerBeetle.ID.generate(),
        account_id: AshTigerBeetle.ID.generate()
      })

    id = changeset.attributes.id
    create = fn -> Ash.create(changeset) end

    result =
      if one_business_transaction?(events),
        do: send_and_check(:row, :transfers, [{:transfer, events}], create, prediction),
        else: refused_before_request(:transfer, events, create, :row_list_refused)

    {reply, _} = result

    if match?({:ok, _}, reply) do
      wallet = %{id: id, deposit: 1, hold: false, list: true}
      update(&%{&1 | wallets: Map.put(&1.wallets, id, wallet)})
    end

    check_row(id)
    result
  end

  # The input of the :fund_many action of Wallet: a new row that sends `transfers`.
  defp fund_many_input(s, transfers), do: %{ledger: s.ledger, deposit: 1, transfers: transfers}

  defp one_business_transaction?([]), do: true

  defp one_business_transaction?(events) do
    {init, [last]} = Enum.split(events, -1)
    Enum.all?(init, &(:linked in flags(&1))) and :linked not in flags(last)
  end

  # A retry: the prediction, then the request count (one create request, and one lookup
  # when a chain's cause is `exists`). Returns the reply and the groups whose prediction the
  # reply confirmed.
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

    if sendable? and fully_predicted? and events != [] do
      expected = expected_retry_calls(kind, prediction)

      if calls != expected,
        do: problem("retry requests: expected #{inspect(expected)}, got #{inspect(calls)}")
    end
  end

  # One create request, and one lookup when a chain's cause is `exists`. A lookup reads the
  # events after an `exists` cause; a cause that is the last event of its chain needs none.
  defp expected_retry_calls(kind, prediction) do
    {create_op, lookup_op} =
      if kind == :account,
        do: {:create_accounts, :lookup_accounts},
        else: {:create_transfers, :lookup_transfers}

    lookup? =
      Enum.any?(
        prediction,
        &(&1.chain? and &1.cause_status == :exists and &1.cause < &1.range.last)
      )

    if lookup?, do: %{create_op => 1, lookup_op => 1}, else: %{create_op => 1}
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
          :input_nil_amount_refused
        )

        check_row(id)
        done()

      {:out_of_range, path, _} ->
        # A value that cannot reach its field fails before the call.
        event = Map.put(fresh_plain(s), :code, 70_000)

        fun = out_of_range_send(path, event, s)
        refused_before_request(:transfer, [event], fun, :input_out_of_range_refused)
        done()
    end
  end

  defp out_of_range_send(:generic, event, _s),
    do: fn -> run_generic(:create_transfers, :transfers, [event]) end

  defp out_of_range_send(:fund_many, event, s) do
    fn ->
      Wallet
      |> Ash.Changeset.for_create(:fund_many, fund_many_input(s, [event]))
      |> Ash.create()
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

  # Expected: an error, no request, nothing new stored, no row.
  defp refused_before_request(kind, events, fun, name) do
    before = MapSet.new(for e <- events, stored?(kind, e.id), do: e.id)
    {result, calls} = count_calls(fun)

    stored_now =
      with_lookups([{kind, events}], fn ->
        for e <- events, not MapSet.member?(before, e.id), raw_lookup(kind, e.id) != nil, do: e.id
      end)

    refused? = match?({:error, _}, result) and calls == %{} and stored_now == []

    if refused? do
      outcome(name)
    else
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

  ## Commands: policies and an actor
  #
  # The Payment resource and an Organization whose owner is the run's `owner` actor. The
  # extension adds no check of its own; the model checks the order of Ash: a policy refusal
  # comes before any TigerBeetle request, so it stores no event and writes no row; an
  # allowed actor's action is checked like any other row or generic action.
  # allow_post_action_authorization? does not compile with the Transfer change
  # (resource_test.exs), so no model action can hold it.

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

  defp plain_transfer(debit, credit, amount),
    do: DataCase.transfer_input(run_state().ledger, debit, credit, amount: amount)

  # :pay has a policy that needs the inserted row: Ash refuses the action for every actor
  # with CannotFilterCreates (with no actor, Forbidden.Policy), before any write, so no
  # Transfer stays when the row rolls back. :pay_checked has a simple check that looks up
  # the Organization: Ash decides it before the write.
  def pay(action, who, d, c, amount), do: pay_with(plain_pair(d, c), action, who, amount)

  defp pay_with(nil, _action, _who, _amount), do: skipped(:pay)

  defp pay_with({debit, credit}, action, who, amount) do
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
        if match?({:ok, _}, reply), do: add_payment(event.id, amount)
        expect_ok(reply, :policy_paid)

      true ->
        policy_refused([event], run, :policy_pay_refused)
    end

    check_payment(event.id)
    done()
  end

  defp set_payment_amount(id, amount),
    do: update(fn st -> put_in(st.payments[id][:amount], amount) end)

  defp add_payment(id, amount) do
    update(fn st ->
      %{
        st
        | payments: Map.put(st.payments, id, %{id: id, amount: amount}),
          payment_order: st.payment_order ++ [id]
      }
    end)
  end

  # An update with a filter policy: Ash applies it to the write itself, so a refused actor
  # changes no row and sends no Transfer.
  def adjust(who, p, d, c, amount) do
    s = run_state()

    with id when not is_nil(id) <- pick(s.payment_order, p),
         {debit, credit} <- plain_pair(d, c) do
      adjust_payment(id, debit, credit, who, amount)
    else
      _ -> skipped(:adjust)
    end
  end

  defp adjust_payment(id, debit, credit, who, amount) do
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

      if match?({:ok, _}, reply), do: set_payment_amount(id, amount)
      expect_ok(reply, :policy_adjusted)
    else
      policy_refused([event], run, :policy_adjust_refused)
    end

    check_payment(id)
    done()
  end

  # A generic action: Ash runs one strict check for each call.
  def pay_many(who, d, c, amount), do: pay_many_with(plain_pair(d, c), who, amount)

  defp pay_many_with(nil, _who, _amount), do: skipped(:pay_many)

  defp pay_many_with({debit, credit}, who, amount) do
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
      with_lookups([{:transfer, events}], fn ->
        for e <- events,
            not stored?(:transfer, e.id),
            raw_lookup(:transfer, e.id) != nil,
            do: e.id
      end)

    cond do
      not match?({:error, %Ash.Error.Forbidden{}}, result) ->
        problem("#{name}: expected Ash.Error.Forbidden, got #{inspect(summarize_result(result))}")

      opts[:cannot_filter] && not cannot_filter?(result) ->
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

  defp cannot_filter?({:error, error}),
    do: Enum.any?(flatten(error), &match?(%Ash.Error.Forbidden.CannotFilterCreates{}, &1))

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

  ## Commands: Ash bulk (refused, before any request)

  def bulk(:create, from), do: bulk_create_on(pick(run_state().plain, from))

  def bulk(:update, w) do
    s = run_state()

    with %{} = wallet <- pick_wallet(w, &(not &1.hold)),
         [from_id | _] <- s.plain do
      bulk_update_on(wallet, from_id)
    else
      _ -> skipped(:bulk)
    end
  end

  defp bulk_update_on(wallet, from_id) do
    transfer_id = AshTigerBeetle.ID.generate()
    query = Ash.Query.filter(Wallet, id == ^wallet.id)
    input = %{transfer_id: transfer_id, from_account_id: from_id, amount: 1}

    results =
      for strategy <- [[:atomic], [:stream], [:atomic, :stream]],
          do: count_calls(fn -> bulk_top_up(query, input, strategy) end)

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
  end

  defp bulk_top_up(query, input, strategy),
    do: Ash.bulk_update(query, :top_up, input, return_errors?: true, strategy: strategy)

  defp bulk_create_on(nil), do: skipped(:bulk)

  defp bulk_create_on(from_id) do
    s = run_state()
    inputs = for d <- 1..2, do: wallet_input(s.ledger, d, from_id)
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

    # A generic action gives one result for each event: each result is checked on its own,
    # the prediction is compared result by result, and the reply is then given to the caller
    # as before: {:ok, ...} when every event is stored, else {:error, refusals}.
    if shape == :generic and match?({:ok, _}, result) do
      [{kind, events}] = requests
      {:ok, results} = result
      check_results(kind, source, events, results, before)
      check_prediction(prediction, {:results, results})

      # A refusal is the TigerBeetle error itself.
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
    if length(results) == length(events),
      do: check_each_result(kind, source, events, results, before),
      else: problem(count_text(kind, events, "#{length(results)} results"))
  end

  defp count_text(kind, events, got), do: "#{kind}: #{length(events)} events, #{got}"

  defp check_each_result(kind, source, events, results, before),
    do:
      with_lookups([{kind, events}], fn ->
        check_results_of(kind, source, events, results, before)
      end)

  defp check_results_of(kind, source, events, results, before) do
    indexed = Enum.with_index(events)

    for {{e, i}, r} <- Enum.zip(indexed, results) do
      case r do
        # A refusal is the error itself: its id and status are the result's.
        %{__exception__: true} = error ->
          check_refusal(kind, source, indexed, e, i, error, before)

        entry ->
          check_entries(kind, [e], [entry], before)
      end
    end

    check_all_or_nothing(kind, indexed, results, before)
  end

  defp check_refusal(kind, source, indexed, e, i, error, before) do
    group = Enum.find(groups_of(indexed), fn g -> Enum.any?(g, &(elem(&1, 1) == i)) end)
    range = elem(hd(group), 1)..elem(List.last(group), 1)
    prefix = "result #{i}"

    text = refusal_problem(error, e, i, range, chain?(group), source, prefix)
    if text, do: problem(text)

    if MapSet.member?(before, {kind, e.id}),
      do: unchanged(kind, e.id),
      else: absent(kind, e.id)

    if error.status != :linked_event_failed, do: remember_failure(kind, e, error.status)
  end

  defp refusal_problem(error, e, i, range, chain?, source, prefix) do
    if tb_error?(error) do
      with nil <- id_problem(error, e, prefix),
           nil <- index_problem(error, i, prefix),
           do: link_problem(error, i, range, chain?, source, prefix)
    else
      "#{prefix}: error #{inspect(error.__struct__)}"
    end
  end

  defp index_problem(error, i, prefix),
    do: if(error.index != i, do: "#{prefix}: error index #{error.index}")

  # Each failed cause with the event as sent, for the retry prediction.
  defp remember_failure(kind, e, status),
    do: update(&put_in(&1, [:failures, {kind, ID.to_wire(e.id)}], {status, to_raw(kind, e)}))

  # A group of new events: all stored or all refused (a linked chain is one unit).
  defp check_all_or_nothing(kind, indexed, results, before) do
    results = List.to_tuple(results)

    for g <- groups_of(indexed),
        {true, refused} <- [new_group_refusals(g, kind, results, before)] do
      if refused not in [0, length(g)],
        do: problem("a group of new events was partly stored: #{refused} of #{length(g)} refused")
    end
  end

  # `{new?, refused}` of a group in one pass: whether no event of it was stored before, and
  # how many of its results are refusals.
  defp new_group_refusals(group, kind, results, before) do
    Enum.reduce(group, {true, 0}, fn {e, i}, {new?, refused} ->
      refusal? = match?(%{__exception__: true}, elem(results, i))
      {new? and not MapSet.member?(before, {kind, e.id}), refused + if(refusal?, do: 1, else: 0)}
    end)
  end

  # The problem with the id of an error, or nil.
  defp id_problem(err, event, prefix) do
    if err.id != event.id,
      do: "#{prefix} names #{inspect(err.id)}, the event is #{inspect(event.id)}"
  end

  # The problem with the chain, the path or the place of an error at `index`, or nil.
  defp link_problem(err, index, range, chain?, source, prefix) do
    with nil <- chain_problem(err, range, chain?, prefix),
         nil <- path_problem(err, index, source, prefix),
         do: chain_open_problem(err, index, range, prefix)
  end

  defp chain_problem(err, range, true, prefix) do
    if err.chain != range,
      do: "#{prefix}: chain #{inspect(err.chain)}, the group is #{inspect(range)}"
  end

  defp chain_problem(err, _range, false, prefix) do
    if err.chain != nil, do: "#{prefix}: chain #{inspect(err.chain)} for an unlinked event"
  end

  defp path_problem(err, index, source, prefix) when source in [:transfers, :accounts] do
    if err.path != [source, index],
      do: "#{prefix}: path #{inspect(err.path)}, expected #{inspect([source, index])}"
  end

  defp path_problem(_err, _index, _source, _prefix), do: nil

  # linked_event_chain_open sits on the last event of the group, field flags.
  defp chain_open_problem(%{status: :linked_event_chain_open} = err, index, range, prefix) do
    if index != range.last or err.fields != [:flags],
      do: "#{prefix}: linked_event_chain_open with fields #{inspect(err.fields)}"
  end

  defp chain_open_problem(_err, _index, _range, _prefix), do: nil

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

  # An error reply: one Ash Invalid error that holds the TigerBeetle errors in index order;
  # each error names its event; `chain` is the group range of a linked event and nil
  # otherwise; a list source gives the path [source, index]; a group of new events gives at
  # most one error; linked_event_chain_open sits on the last event of the group, field flags.
  defp check_error_shape(_shape, requests, source, error) do
    tb = Enum.filter(flatten(error), &tb_error?/1)

    if tb != [] do
      check_one_invalid(error, tb)

      if Enum.map(tb, & &1.index) != Enum.sort(Enum.map(tb, & &1.index)),
        do: problem("errors not in index order: #{inspect(Enum.map(tb, & &1.index))}")

      for {kind, events} <- requests, events != [] do
        check_kind_errors(kind, events, Enum.filter(tb, &(error_kind(&1) == kind)), source)
      end
    end
  end

  defp check_one_invalid(%Ash.Error.Invalid{errors: direct} = error, tb) do
    if Enum.filter(direct, &tb_error?/1) != tb,
      do:
        problem(
          "TigerBeetle errors are not the direct errors of one Invalid: #{inspect(error.__struct__)}"
        )
  end

  defp check_one_invalid(other, _tb),
    do: problem("an error reply is not one Ash Invalid error: #{inspect(other.__struct__)}")

  # The errors of one request (`mine`) against its events.
  defp check_kind_errors(kind, events, mine, source) do
    groups = groups_of(Enum.with_index(events))
    by_index = List.to_tuple(events)

    for err <- mine do
      text =
        case at(by_index, err.index) do
          nil -> "error index #{err.index} has no event"
          event -> event_error_problem(err, event, groups, source)
        end

      if text, do: problem(text)
    end

    # A group of new events: at most one error (its cause).
    for g <- groups, Enum.all?(g, fn {e, _} -> not stored?(kind, e.id) end) do
      indexes = MapSet.new(g, &elem(&1, 1))
      n = Enum.count(mine, &MapSet.member?(indexes, &1.index))
      if n > 1, do: problem("a group of new events gave #{n} errors")
    end
  end

  defp event_error_problem(err, event, groups, source) do
    group = Enum.find(groups, fn g -> Enum.any?(g, &(elem(&1, 1) == err.index)) end)
    range = elem(hd(group), 1)..elem(List.last(group), 1)
    prefix = "error at index #{err.index}"

    with nil <- id_problem(err, event, prefix),
         do: link_problem(err, err.index, range, chain?(group), source, prefix)
  end

  defp check_entries(kind, events, entries, before) do
    if is_list(entries) and length(entries) == length(events),
      do: check_each_entry(kind, events, entries, before),
      else: problem(count_text(kind, events, "entries #{inspect(entries)}"))
  end

  defp check_each_entry(kind, events, entries, before),
    do: with_lookups([{kind, events}], fn -> check_entries_of(kind, events, entries, before) end)

  defp check_entries_of(kind, events, entries, before) do
    for {e, entry} <- Enum.zip(events, entries) do
      if entry.id != e.id,
        do: problem("entry #{inspect(entry)} for event #{inspect(e.id)}"),
        else: check_entry(entry.status, kind, e, entry, MapSet.member?(before, {kind, e.id}))
    end
  end

  # One entry by its status; `before?` tells whether the model stored the event before.
  defp check_entry(:created, kind, e, _entry, true),
    do: problem("#{kind} #{inspect(e.id)}: created, but it was stored before")

  defp check_entry(:created, kind, e, entry, false), do: learn(kind, e, entry.timestamp)

  defp check_entry(:exists, kind, e, _entry, false),
    do: problem("#{kind} #{inspect(e.id)}: exists, but the model never stored it")

  defp check_entry(:exists, kind, e, entry, true) do
    stored = run_state().stored[{kind, ID.to_wire(e.id)}]

    if entry.timestamp != stored.timestamp,
      do:
        problem(
          "#{kind} #{inspect(e.id)}: exists with timestamp #{entry.timestamp}, stored #{stored.timestamp}"
        )

    unchanged(kind, e.id)
  end

  defp check_entry(_status, kind, e, entry, _before?),
    do: problem("#{kind} #{inspect(e.id)}: unknown entry status #{inspect(entry)}")

  # Generic actions: the events that no error covers were stored. Row actions: a failed
  # action stored no new Transfer; an Account left by the rolled-back row is allowed (an
  # unreferenced Account is normal).
  defp check_errors(shape, requests, errors, before) do
    tb = Enum.filter(errors, &tb_error?/1)
    failed_kinds = tb |> Enum.map(&error_kind/1) |> Enum.uniq()

    if many?(failed_kinds),
      do: problem("errors of two kinds in one action: #{inspect(summary(tb))}")

    failed_at = failed_request(failed_kinds, requests)

    with_lookups(requests, fn -> after_request_errors(shape, requests, tb, failed_at, before) end)

    remember_failures(tb, requests)
  end

  # The index of the request whose kind failed, or -1.
  defp failed_request([kind | _], requests),
    do: Enum.find_index(requests, fn {k, _} -> k == kind end)

  defp failed_request([], _requests), do: -1

  # The indexes that the errors cover: a chain whole, else the event of the error.
  defp covered_indexes(tb),
    do: tb |> Enum.flat_map(&Enum.to_list(&1.chain || &1.index..&1.index)) |> MapSet.new()

  # Remember each failed cause with the event as sent, for the retry prediction.
  defp remember_failures(tb, requests) do
    by_kind = Map.new(requests, fn {kind, events} -> {kind, List.to_tuple(events)} end)

    for err <- tb, err.status != :linked_event_failed do
      kind = error_kind(err)
      if e = at(by_kind[kind], err.index), do: remember_failure(kind, e, err.status)
    end
  end

  # Each event of each request of a failed action: refused when its request came after the
  # failed one, or when an error covers it.
  defp after_request_errors(shape, requests, tb, failed_at, before) do
    for {{kind, events}, r} <- Enum.with_index(requests) do
      covered = if r == failed_at, do: covered_indexes(tb), else: MapSet.new()
      refused? = fn i -> failed_at == -1 or r > failed_at or MapSet.member?(covered, i) end
      after_errors(shape, kind, events, before, refused?)
    end
  end

  defp after_errors(shape, kind, events, before, refused?) do
    for {e, i} <- Enum.with_index(events),
        do: after_error(shape, kind, e, MapSet.member?(before, {kind, e.id}), refused?.(i))
  end

  # One event of an action that failed: stored before, part of a rolled-back row, refused
  # (or not sent), or stored.
  defp after_error(_shape, kind, e, true, _refused?), do: unchanged(kind, e.id)
  defp after_error(:row, kind, e, false, _refused?), do: rolled_back(kind, e)
  defp after_error(_shape, kind, e, false, true), do: absent(kind, e.id)
  defp after_error(_shape, kind, e, false, false), do: learn(kind, e, nil)

  defp rolled_back(:transfer, e) do
    if raw_lookup(:transfer, e.id) != nil do
      problem("the row rolled back, but its new Transfer #{inspect(e.id)} is stored")
      learn(:transfer, e, nil)
    end
  end

  # An Account of a rolled-back row: allowed either way.
  defp rolled_back(kind, e) do
    if raw_lookup(kind, e.id) != nil, do: learn(kind, e, nil)
  end

  # A newly stored event: it must be in TigerBeetle with the fields it was sent with.
  defp learn(kind, e, timestamp) do
    case raw_lookup(kind, e.id) do
      nil ->
        problem("#{kind} #{inspect(e.id)} reported stored, but TigerBeetle does not have it")

      record ->
        check_stored(kind, e, record, timestamp)

        update(
          &put_in(&1, [:stored, {kind, ID.to_wire(e.id)}], %{
            record: record,
            timestamp: record.timestamp
          })
        )

        # A pending closing Transfer closes its Account(s); the model's Account changes too.
        if kind == :transfer and record.flags.pending, do: close_accounts(record)
    end
  end

  # The stored record has the entry's timestamp and the fields the event was sent with.
  defp check_stored(kind, e, record, timestamp) do
    if timestamp && record.timestamp != timestamp,
      do:
        problem(
          "#{kind} #{inspect(e.id)}: entry timestamp #{timestamp}, stored #{record.timestamp}"
        )

    case field_mismatch(kind, to_raw(kind, e), record) do
      [] -> :ok
      fields -> problem("#{kind} #{inspect(e.id)} stored with other fields #{inspect(fields)}")
    end
  end

  defp close_accounts(record) do
    if record.flags.closing_debit, do: close_account(record.debit_account_id)
    if record.flags.closing_credit, do: close_account(record.credit_account_id)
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
      nil -> :ok
      %{record: model} -> compare_stored(kind, id, model, raw_lookup(kind, id))
    end
  end

  defp compare_stored(kind, id, _model, nil), do: problem("#{kind} #{inspect(id)} disappeared")
  defp compare_stored(_kind, _id, model, model), do: :ok

  defp compare_stored(:account, id, model, other) do
    if strip_balances(other) != strip_balances(model),
      do: problem("account #{inspect(id)} changed: #{inspect(other.flags)}")
  end

  defp compare_stored(kind, id, _model, other),
    do: problem("#{kind} #{inspect(id)} changed: #{inspect(other)}")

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
    if input.flags.post_pending_transfer or input.flags.void_pending_transfer,
      do: resolution_mismatch(input, stored, run_state().stored[{:transfer, input.pending_id}]),
      else: plain_mismatch(input, stored)
  end

  # A post or a void: `entry` is the stored pending Transfer, or nil.
  defp resolution_mismatch(_input, _stored, nil), do: [:pending_id]

  defp resolution_mismatch(input, stored, %{record: pending}) do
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

    own =
      for f <- [:id, :pending_id, :flags, :timeout],
          Map.fetch!(input, f) != Map.fetch!(stored, f),
          do: f

    amount = if resolution_amount(input, pending) != stored.amount, do: [:amount], else: []
    own ++ inherited ++ amount
  end

  defp resolution_amount(input, pending) do
    cond do
      input.flags.void_pending_transfer -> pending.amount
      input.amount == @amount_max -> pending.amount
      true -> input.amount
    end
  end

  defp plain_mismatch(input, stored) do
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

    own ++ if(amount_ok?, do: [], else: [:amount]) ++ if(imported_ok?, do: [], else: [:timestamp])
  end

  defp zero?(v), do: v in [0, @zero]

  ## Predictions for retries (TigerBeetle as the oracle)

  # For each group of the batch, the expected result of the extension:
  #   * a group with a stored event: the cause is the first stored event (the earlier
  #     events are new, valid plain Transfers, so they do not fail on their own). A cause
  #     whose own status is not `exists` gives one error. A cause `exists` is settled by the
  #     lookup: the events before it are linked_event_failed; each later event is
  #     linked_event_failed when not stored, and TigerBeetle's own status otherwise. All
  #     `exists` with the cause first is a success.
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
      chain? = chain?(group)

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
    |> Enum.map(&predict_group(kind, &1))
  end

  defp predict_group(kind, group) do
    {last_event, last_index} = List.last(group)
    range = elem(hd(group), 1)..last_index
    stored_at = Enum.find_index(group, fn {e, _} -> stored?(kind, e.id) end)
    # An open chain: its last event is linked (TigerBeetle answers linked_event_chain_open).
    open? = :linked in flags(last_event)
    base = %{range: range, chain?: chain?(group), open?: open?, kind: :stored}

    cond do
      stored_at == nil -> predict_failed_before(kind, group, base)
      not new_valid_before?(kind, group, stored_at) -> unknown(base)
      true -> predict_from_cause(kind, group, base, stored_at)
    end
  end

  # The events before `at` are all new valid plain events (nothing to predict otherwise).
  defp new_valid_before?(kind, group, at),
    do: Enum.all?(Enum.take(group, at), fn {e, _} -> new_valid_plain?(kind, e) end)

  defp unknown(base), do: Map.merge(base, %{expect: :unknown, cause: nil, cause_status: nil})

  # The first stored event of the group is the cause of its result.
  defp predict_from_cause(kind, group, base, stored_at) do
    {cause, cause_i} = Enum.at(group, stored_at)
    base = Map.merge(base, %{cause: cause_i, cause_status: oracle(kind, cause)})
    Map.put(base, :expect, group_expect(kind, group, cause, stored_at, base))
  end

  defp group_expect(kind, _group, cause, _stored_at, %{chain?: false, cause_status: :exists} = g),
    do: {:entries, [{g.cause, stored_timestamp(kind, cause.id)}]}

  defp group_expect(_kind, _group, _cause, _stored_at, %{chain?: false} = g),
    do: {:errors, [expected_error(g.cause, g.cause_status, nil)]}

  defp group_expect(_kind, _group, _cause, _stored_at, %{cause_status: status} = g)
       when status != :exists,
       do: {:errors, [expected_error(g.cause, status, g.range)]}

  # A chain whose cause exists: the lookup compares the events after it.
  defp group_expect(kind, group, _cause, stored_at, g) do
    verdicts = Enum.map(group, &chain_verdict(kind, &1, g.cause))

    if stored_at == 0 and Enum.all?(verdicts, &(elem(&1, 1) == :exists)),
      do: {:entries, for({e, i} <- group, do: {i, stored_timestamp(kind, e.id)})},
      else: {:errors, for({i, st} <- verdicts, st != :exists, do: expected_error(i, st, g.range))}
  end

  defp chain_verdict(kind, {e, i}, cause_i) do
    cond do
      i < cause_i -> {i, :linked_event_failed}
      i == cause_i -> {i, :exists}
      not stored?(kind, e.id) -> {i, :linked_event_failed}
      true -> {i, oracle(kind, e)}
    end
  end

  defp predict_failed_before(kind, group, base) do
    failures = run_state().failures

    cause_at =
      Enum.find_index(group, fn {e, _} -> Map.has_key?(failures, {kind, ID.to_wire(e.id)}) end)

    if cause_at != nil and new_valid_before?(kind, group, cause_at),
      do: predict_failed_cause(kind, Enum.at(group, cause_at), failures, base),
      else: unknown(base)
  end

  defp predict_failed_cause(kind, {cause, cause_i}, failures, base) do
    {first, raw} = failures[{kind, ID.to_wire(cause.id)}]
    chain = if base.chain?, do: base.range, else: nil
    status = repeat_status(first, to_raw(kind, cause) == raw)

    if status == nil or (base[:open?] and cause_i == base.range.last) do
      unknown(base)
    else
      Map.merge(base, %{
        kind: :failed_before,
        cause: cause_i,
        cause_status: status,
        expect: {:errors, [expected_error(cause_i, status, chain)]}
      })
    end
  end

  # A transient status burns the id, whatever the content; an input-only status comes
  # again only for the identical event. Others depend on the state: no prediction.
  defp repeat_status(first, identical?) do
    cond do
      first in @transient -> :id_already_failed
      first in @input_only and identical? -> first
      true -> nil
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
      e.debit_account_id != e.credit_account_id and e[:ledger] == s.ledger and plain_fields?(e)
  end

  defp new_valid_plain?(:account, _e), do: false

  # TigerBeetle refuses a plain Transfer with a timeout on its own (a retry that changes the
  # timeout of its first event makes one).
  defp plain_fields?(e),
    do: e.amount > 0 and flags(e) -- [:linked] == [] and (e[:timeout] || 0) == 0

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
      for %{expect: expect} = g <- prediction,
          expect != :unknown,
          results_confirm?(wanted_results(g), results),
          do: g

    Process.put(:confirmed_groups, confirmed)
  end

  defp check_prediction(prediction, reply) do
    confirmed =
      for %{expect: expect, range: range} = g <- prediction,
          expect != :unknown,
          reply_confirms?(expect, reply, range),
          do: g

    Process.put(:confirmed_groups, confirmed)
  end

  # The result that the prediction of group `g` wants at each index of its range.
  defp wanted_results(%{expect: {:entries, expected}}),
    do: Map.new(expected, fn {i, ts} -> {i, {:exists, ts}} end)

  defp wanted_results(%{expect: {:errors, expected}, range: range} = g) do
    by_index = Map.new(expected, &{&1.index, {:refused, &1.status, &1.chain}})
    Map.new(range, &{&1, wanted_at(&1, by_index, g)})
  end

  defp wanted_at(i, by_index, g) do
    cond do
      Map.has_key?(by_index, i) -> by_index[i]
      g.cause_status == :exists -> :exists
      g[:open?] and i == g.range.last -> {:refused, :linked_event_chain_open, g.range}
      true -> {:refused, :linked_event_failed, if(g.chain?, do: g.range)}
    end
  end

  # Every wanted result is in `results`; the first one that is not is a problem.
  defp results_confirm?(wanted, results) do
    results = List.to_tuple(results)

    Enum.all?(wanted, fn {i, want} ->
      got = at(results, i)

      result_matches?(want, got) or
        problem("event #{i}: predicted #{inspect(want)}, got #{inspect(summary_result(got))}")
    end)
  end

  defp result_matches?({:exists, ts}, %{status: :exists, timestamp: ts}), do: true
  defp result_matches?(:exists, %{status: :exists}), do: true

  defp result_matches?({:refused, status, chain}, %{
         __exception__: true,
         status: status,
         chain: chain
       }),
       do: true

  defp result_matches?(_want, _got), do: false

  defp reply_confirms?({:entries, expected}, {:ok, by_kind}, _range) do
    entries =
      by_kind
      |> Enum.find_value([], fn {_kind, list} -> is_list(list) and list != [] and list end)
      |> List.to_tuple()

    Enum.all?(expected, fn {i, ts} ->
      case at(entries, i) do
        %{status: :exists, timestamp: ^ts} ->
          true

        other ->
          problem(
            "event #{i}: predicted exists with the stored timestamp #{ts}, got #{inspect(other)}"
          )
      end
    end)
  end

  defp reply_confirms?({:entries, _}, {:error, errors}, range) do
    non_tb = Enum.reject(errors, &tb_error?/1)

    if non_tb != [] or in_range(errors, range) != [] do
      problem(
        "group #{inspect(range)}: predicted a success (a true retry), got #{inspect(summary_all(errors))}"
      )
    else
      problem(
        "group #{inspect(range)}: predicted a success, but the row action failed for #{inspect(summary_all(errors))}"
      )
    end
  end

  defp reply_confirms?({:errors, expected}, {:ok, _}, range),
    do: problem("group #{inspect(range)}: predicted #{inspect(expected)}, got a success")

  defp reply_confirms?({:errors, expected}, {:error, errors}, range) do
    non_tb = Enum.reject(errors, &tb_error?/1)
    got = errors |> in_range(range) |> summary()

    cond do
      non_tb != [] ->
        problem(
          "group #{inspect(range)}: predicted #{inspect(expected)}, got non-TigerBeetle errors #{inspect(summary_all(non_tb))}"
        )

      Enum.sort_by(got, & &1.index) != expected ->
        problem("group #{inspect(range)}: predicted #{inspect(expected)}, got #{inspect(got)}")

      true ->
        true
    end
  end

  # The element `i` of a tuple, or nil past its end: the events and results of a request,
  # made a tuple once so that a lookup by index does not walk the list.
  defp at(tuple, i) when i < tuple_size(tuple), do: elem(tuple, i)
  defp at(_tuple, _i), do: nil

  defp summary_result(%{__exception__: true} = e), do: expected_error(e.index, e.status, e.chain)

  defp summary_result(r), do: r

  defp in_range(errors, range), do: Enum.filter(errors, &(tb_error?(&1) and &1.index in range))

  defp summary(errors),
    do: Enum.map(errors, &expected_error(&1.index, &1.status, &1.chain))

  # An error as the model predicts and compares it: its index, status and chain range.
  defp expected_error(index, status, chain), do: %{index: index, status: status, chain: chain}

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
    key = {kind, ID.to_wire(id)}

    case Process.get(@lookups, %{}) do
      %{^key => record} -> record
      _ -> key |> elem(1) |> List.wrap() |> fetch_records(kind) |> Map.get(key)
    end
  end

  # One request for each kind, before a check: a TigerBeetle round trip costs more than the
  # rest of a command, and nothing writes to TigerBeetle while a check runs, so raw_lookup/2
  # answers from these records until `fun` returns. `pairs` is `[{kind, events}]`.
  defp with_lookups(pairs, fun) do
    outer = Process.get(@lookups)
    known = outer || %{}

    fetched =
      pairs
      |> Enum.map(fn {kind, events} -> {kind, new_wires(events, kind, known)} end)
      |> Enum.reject(&match?({_kind, []}, &1))
      |> Enum.reduce(%{}, fn {kind, wires}, acc -> Map.merge(acc, fetch_records(wires, kind)) end)

    Process.put(@lookups, Map.merge(known, fetched))

    try do
      fun.()
    after
      if outer, do: Process.put(@lookups, outer), else: Process.delete(@lookups)
    end
  end

  defp new_wires(events, kind, known) do
    for e <- events, wire = ID.to_wire(e.id), not Map.has_key?(known, {kind, wire}), do: wire
  end

  # `%{{kind, wire_id} => record or nil}` for each wire id.
  defp fetch_records(wires, kind) do
    conn = run_state().conn
    wires = Enum.uniq(wires)

    found =
      wires
      |> Enum.chunk_every(@lookup_chunk)
      |> Enum.flat_map(fn chunk ->
        {:ok, records} =
          case kind do
            :transfer -> Connection.lookup_transfers(conn, chunk)
            :account -> Connection.lookup_accounts(conn, chunk)
          end

        records
      end)
      |> Map.new(&{&1.id, &1})

    Map.new(wires, &{{kind, &1}, found[&1]})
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

  # True for a list of two or more items, without counting the whole list.
  defp many?(list), do: match?([_, _ | _], list)

  # A group of events is a chain when it has more than one event, or when its one event is
  # linked (an open chain at the end of the request).
  defp chain?([{event, _index} | _] = group), do: many?(group) or :linked in flags(event)
end
