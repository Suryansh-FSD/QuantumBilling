defmodule QuantumBilling.Banking do
  @moduledoc """
  Business-scoped bank statement imports and bank transactions.

  All queries run against the active business schema via `QuantumBilling.Repo`.
  Every public operation requires an owner `%QuantumBilling.Accounts.Scope{}`
  whose `business` matches `Repo.business/0`.
  """

  import Ecto.Query, warn: false

  alias QuantumBilling.Accounts.Scope
  alias QuantumBilling.Audit
  alias QuantumBilling.Banking.BankStatement
  alias QuantumBilling.Banking.BankTransaction
  alias QuantumBilling.Repo

  @doc "Lists bank statements for the active business. Requires an owner scope."
  def list_statements(%Scope{} = scope, opts \\ []) do
    with :ok <- authorize_owner(scope) do
      limit = Keyword.get(opts, :limit, 50)

      statements =
        from(s in BankStatement,
          order_by: [desc: s.imported_at, desc: s.id],
          limit: ^limit
        )
        |> Repo.all()

      {:ok, statements}
    end
  end

  @doc "Gets a bank statement by ID for the active business. Requires an owner scope."
  def get_statement(%Scope{} = scope, id) do
    with :ok <- authorize_owner(scope) do
      case Repo.get(BankStatement, id) do
        nil -> {:error, :not_found}
        statement -> {:ok, statement}
      end
    end
  end

  @doc "Lists bank transactions for the active business. Requires an owner scope."
  def list_transactions(%Scope{} = scope, opts \\ []) do
    with :ok <- authorize_owner(scope) do
      transactions =
        BankTransaction
        |> filter_statement(Keyword.get(opts, :bank_statement_id))
        |> filter_status(Keyword.get(opts, :status))
        |> filter_direction(Keyword.get(opts, :direction))
        |> order_by([t], desc: t.transaction_date, desc: t.id)
        |> Repo.all()

      {:ok, transactions}
    end
  end

  @doc "Gets a bank transaction by ID for the active business. Requires an owner scope."
  def get_transaction(%Scope{} = scope, id) do
    with :ok <- authorize_owner(scope) do
      case Repo.get(BankTransaction, id) do
        nil -> {:error, :not_found}
        tx -> {:ok, tx}
      end
    end
  end

  @doc "Creates a bank statement for the active business. Requires an owner scope."
  def create_statement(%Scope{} = scope, attrs, trusted \\ %{}) do
    with :ok <- authorize_owner(scope) do
      trusted =
        trusted
        |> Map.put_new(:imported_by_id, scope.user && scope.user.id)
        |> Map.put_new(:imported_at, DateTime.utc_now(:second))

      %BankStatement{}
      |> BankStatement.changeset(attrs, trusted)
      |> Repo.insert()
    end
  end

  @doc """
  Creates a single bank transaction under an existing statement. Requires an owner scope.

  This is a low-level single-row insert (defaulting `:occurrence_index` to `1`
  unless provided in `trusted`). For statement imports with batch occurrence
  allocation and overlap deduplication, use `create_statement_with_transactions/5`.
  """
  def create_transaction(%Scope{} = scope, %BankStatement{} = statement, attrs, trusted \\ %{}) do
    with :ok <- authorize_owner(scope),
         :ok <- verify_statement_tenant(statement) do
      preliminary =
        BankTransaction.changeset(%BankTransaction{}, attrs, %{
          bank_statement_id: statement.id,
          row_fingerprint: "pending"
        })

      fingerprint =
        Map.get(trusted, :row_fingerprint) ||
          BankTransaction.row_fingerprint(preliminary, account_key: statement.account_key)

      trusted =
        trusted
        |> Map.put(:bank_statement_id, statement.id)
        |> Map.put(:row_fingerprint, fingerprint)

      %BankTransaction{}
      |> BankTransaction.changeset(attrs, trusted)
      |> Repo.insert()
    end
  end

  @doc """
  Persists a bank statement and its transactions atomically.

  Options:
  - `:duplicate_mode` — `:skip_overlaps` (default) or `:append_all`.

  Concurrency & deduplication:
  - Rejects empty imports with `{:error, :empty_statement}`.
  - Serializes concurrent imports for the same `{business_schema, account_key}`
    using PostgreSQL `pg_advisory_xact_lock`.
  - When `account_key` is identified (`!= ""`) and `duplicate_mode: :skip_overlaps`,
    overlapping occurrences in `[min_date, max_date]` for that account are skipped
    and counted in `duplicate_rows`, while excess identical same-day rows are
    preserved with incrementing `occurrence_index`.
  - When `account_key == ""` (unidentified account) or `duplicate_mode: :append_all`,
    rows are never silently collapsed across statements; all rows are inserted
    with incrementing `occurrence_index`.
  """
  def create_statement_with_transactions(
        scope,
        statement_attrs,
        tx_attrs_list,
        trusted \\ %{},
        opts \\ []
      )

  def create_statement_with_transactions(%Scope{} = scope, _statement_attrs, [], _trusted, _opts) do
    with :ok <- authorize_owner(scope), do: {:error, :empty_statement}
  end

  def create_statement_with_transactions(
        %Scope{} = scope,
        statement_attrs,
        tx_attrs_list,
        trusted,
        opts
      )
      when is_list(tx_attrs_list) do
    with :ok <- authorize_owner(scope) do
      duplicate_mode = Keyword.get(opts, :duplicate_mode, :skip_overlaps)
      account_key = BankStatement.derive_account_key(statement_attrs)
      now = DateTime.utc_now(:second)

      Repo.transaction(fn ->
        if account_key != "" do
          lock_account_import!(account_key)
        end

        stmt_trusted =
          trusted
          |> Map.put_new(:imported_by_id, scope.user && scope.user.id)
          |> Map.put_new(:imported_at, now)
          |> Map.put(:total_rows, length(tx_attrs_list))

        statement =
          case %BankStatement{}
               |> BankStatement.changeset(statement_attrs, stmt_trusted)
               |> Repo.insert() do
            {:ok, statement} -> statement
            {:error, changeset} -> Repo.rollback(changeset)
          end

        {imported_rows, duplicate_rows} =
          insert_transactions!(statement, tx_attrs_list, duplicate_mode)

        statement =
          statement
          |> Ecto.Changeset.change(
            imported_rows: imported_rows,
            duplicate_rows: duplicate_rows
          )
          |> Repo.update!()

        Audit.log_event(:bank_statement_imported, "BankStatement", statement.id,
          user_id: scope.user && scope.user.id,
          label: statement.filename,
          details: %{
            total_rows: statement.total_rows,
            imported_rows: imported_rows,
            duplicate_rows: duplicate_rows,
            currency: statement.currency
          }
        )

        statement
      end)
    end
  end

  @import_lock_namespace 0x42414E4B

  defp lock_account_import!(account_key) do
    lock_id = :erlang.phash2({Repo.business_schema!(), account_key}, 2_147_483_647)

    Repo.query!("SELECT pg_advisory_xact_lock($1::integer, $2::integer)", [
      @import_lock_namespace,
      lock_id
    ])
  end

  defp insert_transactions!(statement, tx_attrs_list, duplicate_mode) do
    prepared =
      Enum.map(tx_attrs_list, fn attrs ->
        cs =
          BankTransaction.changeset(%BankTransaction{}, attrs, %{
            bank_statement_id: statement.id,
            row_fingerprint: "pending"
          })

        if not cs.valid?, do: Repo.rollback(cs)

        fp = BankTransaction.row_fingerprint(cs, account_key: statement.account_key)
        date = Ecto.Changeset.get_field(cs, :transaction_date)
        {attrs, fp, date}
      end)

    dates = Enum.map(prepared, fn {_attrs, _fp, date} -> date end)
    {min_date, max_date} = {Enum.min(dates, Date), Enum.max(dates, Date)}

    skip_overlaps? = statement.account_key != "" and duplicate_mode == :skip_overlaps

    existing_counts =
      if statement.account_key == "" do
        %{}
      else
        existing_fingerprint_counts(statement.account_key, min_date, max_date)
      end

    {imported, duplicates, _seen, _existing} =
      Enum.reduce(prepared, {0, 0, %{}, existing_counts}, fn {attrs, fp, _date},
                                                             {imported, duplicates, seen,
                                                              existing} ->
        seen_in_file = Map.get(seen, fp, 0) + 1
        seen = Map.put(seen, fp, seen_in_file)
        prior_count = Map.get(existing, fp, 0)

        if skip_overlaps? and seen_in_file <= prior_count do
          {imported, duplicates + 1, seen, existing}
        else
          next_occ = prior_count + 1
          existing = Map.put(existing, fp, next_occ)

          changeset =
            BankTransaction.changeset(%BankTransaction{}, attrs, %{
              bank_statement_id: statement.id,
              row_fingerprint: fp,
              occurrence_index: next_occ
            })

          case Repo.insert(changeset) do
            {:ok, _tx} -> {imported + 1, duplicates, seen, existing}
            {:error, cs} -> Repo.rollback(cs)
          end
        end
      end)

    {imported, duplicates}
  end

  defp existing_fingerprint_counts(account_key, min_date, max_date) do
    from(t in BankTransaction,
      join: s in BankStatement,
      on: t.bank_statement_id == s.id,
      where:
        s.account_key == ^account_key and
          t.transaction_date >= ^min_date and
          t.transaction_date <= ^max_date,
      group_by: t.row_fingerprint,
      select: {t.row_fingerprint, count(t.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc false
  def authorize_owner(%Scope{business: %{id: scope_biz_id}} = scope) do
    case Repo.business() do
      %{id: ^scope_biz_id} ->
        if Scope.owner?(scope), do: :ok, else: {:error, :unauthorized}

      _other ->
        {:error, :unauthorized}
    end
  end

  def authorize_owner(_scope), do: {:error, :unauthorized}

  defp verify_statement_tenant(%BankStatement{
         id: id,
         __meta__: %{state: :loaded, prefix: prefix}
       })
       when not is_nil(id) do
    if prefix == Repo.business_schema!(), do: :ok, else: {:error, :unauthorized}
  end

  defp verify_statement_tenant(_statement), do: {:error, :unauthorized}

  defp filter_statement(query, nil), do: query

  defp filter_statement(query, statement_id),
    do: where(query, [t], t.bank_statement_id == ^statement_id)

  defp filter_status(query, nil), do: query
  defp filter_status(query, status), do: where(query, [t], t.status == ^status)

  defp filter_direction(query, nil), do: query
  defp filter_direction(query, direction), do: where(query, [t], t.direction == ^direction)
end
