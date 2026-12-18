defmodule QuantumBilling.Banking.BankStatement do
  @moduledoc """
  A business-scoped bank statement import record.

  Stores import metadata, a SHA-256 file fingerprint, derived normalized
  `account_key`, non-sensitive account identification, row counts, and import
  status. Raw uploaded files are not persisted.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias QuantumBilling.Accounts.User
  alias QuantumBilling.Banking.BankTransaction
  alias QuantumBilling.Currency

  @type t :: %__MODULE__{}

  @statuses ~w(imported partially_reconciled reconciled)

  schema "bank_statements" do
    field :filename, :string
    field :file_fingerprint, :string
    field :account_key, :string, default: ""
    field :account_label, :string
    field :account_last4, :string
    field :bank_name, :string
    field :currency, :string, default: "INR"
    field :status, :string, default: "imported"
    field :total_rows, :integer, default: 0
    field :imported_rows, :integer, default: 0
    field :duplicate_rows, :integer, default: 0
    field :imported_at, :utc_datetime

    belongs_to :imported_by, User
    has_many :transactions, BankTransaction

    timestamps(type: :utc_datetime)
  end

  @castable ~w(filename account_label account_last4 bank_name currency)a
  @trusted ~w(file_fingerprint status total_rows imported_rows duplicate_rows imported_by_id imported_at)a

  @doc "Valid statement statuses."
  def statuses, do: @statuses

  @doc "Computes a deterministic SHA-256 hex fingerprint for statement bytes."
  def file_fingerprint(bytes) when is_binary(bytes) do
    :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
  end

  @doc """
  Derives a normalized account identity key from `bank_name` and `account_last4`.

  Returns `""` unless **both** `bank_name` and `account_last4` are present.
  Partial identifiers (label-only, bank-only, or last4-only) are intentionally
  treated as unidentified (`""`) so two different physical accounts are never
  merged or silently deduplicated across statements.
  """
  def derive_account_key(attrs) when is_map(attrs) do
    bank_name = normalize_ident(Map.get(attrs, :bank_name) || Map.get(attrs, "bank_name"))
    last4 = normalize_ident(Map.get(attrs, :account_last4) || Map.get(attrs, "account_last4"))

    if bank_name != "" and last4 != "", do: "#{bank_name}:#{last4}", else: ""
  end

  @doc """
  Builds a changeset for creating a bank statement record.

  Server-controlled fields (`file_fingerprint`, `account_key`, `status`, counts,
  `imported_by_id`, `imported_at`) must be passed in `trusted` (or derived) and
  are never cast from `attrs`.
  """
  def changeset(statement, attrs, trusted \\ %{}) do
    statement
    |> cast(attrs, @castable)
    |> change(Map.take(trusted, @trusted))
    |> normalize_fields()
    |> put_account_key()
    |> validate_required([:filename, :file_fingerprint, :currency, :status, :imported_at])
    |> validate_length(:filename, max: 255)
    |> validate_length(:account_label, max: 120)
    |> validate_length(:bank_name, max: 120)
    |> validate_format(:account_last4, ~r/^[0-9]{4}$/,
      message: "must be the last 4 digits of the account number"
    )
    |> validate_inclusion(:currency, Currency.codes(), message: "is not a supported currency")
    |> validate_inclusion(:status, @statuses)
    |> validate_number(:total_rows, greater_than_or_equal_to: 0)
    |> validate_number(:imported_rows, greater_than_or_equal_to: 0)
    |> validate_number(:duplicate_rows, greater_than_or_equal_to: 0)
    |> unique_constraint([:account_key, :file_fingerprint],
      name: :bank_statements_account_file_fingerprint_index,
      message: "this bank statement has already been imported"
    )
    |> check_constraint(:status, name: :bank_statements_status_valid)
    |> check_constraint(:total_rows, name: :bank_statements_counts_non_negative)
    |> check_constraint(:imported_rows, name: :bank_statements_counts_non_negative)
    |> check_constraint(:duplicate_rows, name: :bank_statements_counts_non_negative)
  end

  defp put_account_key(changeset) do
    key =
      derive_account_key(%{
        bank_name: get_field(changeset, :bank_name),
        account_last4: get_field(changeset, :account_last4)
      })

    put_change(changeset, :account_key, key)
  end

  defp normalize_fields(changeset) do
    changeset
    |> update_change(:filename, &trim_or_nil/1)
    |> update_change(:account_label, &trim_or_nil/1)
    |> update_change(:bank_name, &trim_or_nil/1)
    |> update_change(:account_last4, &trim_or_nil/1)
    |> update_change(:currency, fn
      value when is_binary(value) -> value |> String.trim() |> String.upcase()
      other -> other
    end)
  end

  defp normalize_ident(value) when is_binary(value) do
    value
    |> String.trim()
    |> String.replace(~r/\s+/, " ")
    |> String.downcase()
  end

  defp normalize_ident(_other), do: ""

  defp trim_or_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim_or_nil(other), do: other
end
