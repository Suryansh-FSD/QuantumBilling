defmodule QuantumBilling.Banking.BankTransaction do
  @moduledoc """
  A single line from an imported bank statement, stored in the business's schema.

  Amounts are positive integer minor currency units (`amount > 0`) paired with
  `direction` (`"credit"` or `"debit"`) and an explicit `currency` validated
  against `QuantumBilling.Currency`.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias QuantumBilling.Accounts.User
  alias QuantumBilling.Banking.BankStatement
  alias QuantumBilling.Currency
  alias QuantumBilling.Invoices.Invoice

  @type t :: %__MODULE__{}

  @directions ~w(credit debit)
  @statuses ~w(unmatched matched ignored)

  schema "bank_transactions" do
    field :transaction_date, :date
    field :description, :string
    field :reference, :string
    field :amount, :integer
    field :direction, :string
    field :currency, :string
    field :row_fingerprint, :string
    field :occurrence_index, :integer, default: 1
    field :status, :string, default: "unmatched"
    field :confirmed_at, :utc_datetime

    belongs_to :bank_statement, BankStatement
    belongs_to :matched_invoice, Invoice
    belongs_to :confirmed_by, User

    timestamps(type: :utc_datetime)
  end

  @castable ~w(transaction_date description reference amount direction currency)a
  @trusted ~w(bank_statement_id row_fingerprint occurrence_index status matched_invoice_id confirmed_by_id confirmed_at)a

  @doc "Valid transaction directions."
  def directions, do: @directions

  @doc "Valid transaction reconciliation statuses."
  def statuses, do: @statuses

  @doc """
  Computes a deterministic SHA-256 hex fingerprint from normalized transaction
  fields (either a `%Ecto.Changeset{}` or an attribute map).

  Pass `account_key:` (e.g., from `BankStatement.account_key`) to scope the
  fingerprint to a specific bank account.
  """
  def row_fingerprint(source, opts \\ [])

  def row_fingerprint(%Ecto.Changeset{} = changeset, opts) do
    attrs = %{
      transaction_date: get_field(changeset, :transaction_date),
      amount: get_field(changeset, :amount),
      direction: get_field(changeset, :direction),
      currency: get_field(changeset, :currency),
      description: get_field(changeset, :description),
      reference: get_field(changeset, :reference)
    }

    row_fingerprint(attrs, opts)
  end

  def row_fingerprint(attrs, opts) when is_map(attrs) do
    account_key = Keyword.get(opts, :account_key) || ""
    date = fetch_attr(attrs, :transaction_date) |> to_date_string()
    amount = fetch_attr(attrs, :amount) |> to_string()
    direction = fetch_attr(attrs, :direction) |> to_normalized_string()
    currency = fetch_attr(attrs, :currency) |> to_normalized_string() |> String.upcase()
    description = fetch_attr(attrs, :description) |> normalize_text()
    reference = fetch_attr(attrs, :reference) |> normalize_text()

    payload =
      Enum.join([account_key, currency, direction, amount, date, description, reference], "|")

    :crypto.hash(:sha256, payload) |> Base.encode16(case: :lower)
  end

  @doc """
  Builds a changeset for inserting a bank transaction.

  Server-controlled fields (`bank_statement_id`, `row_fingerprint`,
  `occurrence_index`, `status`, `matched_invoice_id`, `confirmed_by_id`,
  `confirmed_at`) must be passed via `trusted`.
  """
  def changeset(transaction, attrs, trusted \\ %{}, opts \\ []) do
    require_actor? = Keyword.get(opts, :require_actor?, false)

    transaction
    |> cast(attrs, @castable)
    |> change(Map.take(trusted, @trusted))
    |> normalize_fields()
    |> validate_required([
      :bank_statement_id,
      :transaction_date,
      :description,
      :amount,
      :direction,
      :currency,
      :row_fingerprint,
      :occurrence_index,
      :status
    ])
    |> validate_length(:reference, max: 255)
    |> validate_number(:amount, greater_than: 0)
    |> validate_number(:occurrence_index, greater_than: 0)
    |> validate_inclusion(:direction, @directions)
    |> validate_inclusion(:currency, Currency.codes(), message: "is not a supported currency")
    |> validate_inclusion(:status, @statuses)
    |> validate_match_consistency(require_actor?)
    |> foreign_key_constraint(:bank_statement_id)
    |> foreign_key_constraint(:matched_invoice_id)
    |> unique_constraint([:bank_statement_id, :row_fingerprint, :occurrence_index],
      name: :bank_transactions_statement_fingerprint_occ_unique,
      message: "this transaction has already been imported in this statement"
    )
    |> unique_constraint(:matched_invoice_id,
      name: :bank_transactions_matched_invoice_unique,
      message: "this invoice is already matched to another bank transaction"
    )
    |> check_constraint(:amount, name: :bank_transactions_amount_positive)
    |> check_constraint(:occurrence_index, name: :bank_transactions_occurrence_positive)
    |> check_constraint(:direction, name: :bank_transactions_direction_valid)
    |> check_constraint(:status, name: :bank_transactions_status_valid)
    |> check_constraint(:matched_invoice_id, name: :bank_transactions_match_consistency)
  end

  @doc """
  Changeset for live reconciliation transitions; requires a `confirmed_by_id` actor
  and `confirmed_at` timestamp when status is `"matched"`.
  """
  def reconcile_changeset(transaction, trusted) do
    changeset(transaction, %{}, trusted, require_actor?: true)
  end

  defp validate_match_consistency(changeset, require_actor?) do
    status = get_field(changeset, :status)
    direction = get_field(changeset, :direction)
    invoice_id = get_field(changeset, :matched_invoice_id)
    confirmed_at = get_field(changeset, :confirmed_at)
    confirmed_by_id = get_field(changeset, :confirmed_by_id)

    if status == "matched" do
      changeset
      |> validate_credit_direction(direction)
      |> validate_present(:matched_invoice_id, invoice_id, "must be set when status is matched")
      |> validate_present(:confirmed_at, confirmed_at, "must be set when status is matched")
      |> maybe_validate_actor(require_actor?, confirmed_by_id)
    else
      changeset
      |> validate_absent(
        :matched_invoice_id,
        invoice_id,
        "must be blank unless status is matched"
      )
      |> validate_absent(:confirmed_at, confirmed_at, "must be blank unless status is matched")
      |> validate_absent(
        :confirmed_by_id,
        confirmed_by_id,
        "must be blank unless status is matched"
      )
    end
  end

  defp validate_credit_direction(changeset, "credit"), do: changeset

  defp validate_credit_direction(changeset, _other),
    do: add_error(changeset, :direction, "only credit transactions can be matched to an invoice")

  defp validate_present(changeset, _field, value, _msg) when not is_nil(value), do: changeset
  defp validate_present(changeset, field, nil, msg), do: add_error(changeset, field, msg)

  defp validate_absent(changeset, _field, nil, _msg), do: changeset
  defp validate_absent(changeset, field, _value, msg), do: add_error(changeset, field, msg)

  defp maybe_validate_actor(changeset, false, _actor_id), do: changeset

  defp maybe_validate_actor(changeset, true, actor_id),
    do:
      validate_present(
        changeset,
        :confirmed_by_id,
        actor_id,
        "must be set when status is matched"
      )

  defp normalize_fields(changeset) do
    changeset
    |> update_change(:description, &trim_or_nil/1)
    |> update_change(:reference, &trim_or_nil/1)
    |> update_change(:direction, fn
      value when is_binary(value) -> value |> String.trim() |> String.downcase()
      other -> other
    end)
    |> update_change(:currency, fn
      value when is_binary(value) -> value |> String.trim() |> String.upcase()
      other -> other
    end)
  end

  defp fetch_attr(attrs, key) do
    case Map.fetch(attrs, key) do
      {:ok, val} -> val
      :error -> Map.get(attrs, Atom.to_string(key))
    end
  end

  defp to_date_string(%Date{} = date), do: Date.to_iso8601(date)
  defp to_date_string(value) when is_binary(value), do: String.trim(value)
  defp to_date_string(_other), do: ""

  defp to_normalized_string(value) when is_binary(value),
    do: value |> String.trim() |> String.downcase()

  defp to_normalized_string(_other), do: ""

  defp normalize_text(value) when is_binary(value) do
    value
    |> String.trim()
    |> String.replace(~r/\s+/, " ")
    |> String.downcase()
  end

  defp normalize_text(_other), do: ""

  defp trim_or_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim_or_nil(other), do: other
end
