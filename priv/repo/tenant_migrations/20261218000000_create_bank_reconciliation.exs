defmodule QuantumBilling.Repo.TenantMigrations.CreateBankReconciliation do
  use Ecto.Migration

  @moduledoc """
  Business-scoped bank statement imports and transactions for bank reconciliation.
  """

  def change do
    create table(:bank_statements) do
      add :filename, :string, null: false
      add :file_fingerprint, :string, null: false
      add :account_key, :string, null: false, default: ""
      add :account_label, :string
      add :account_last4, :string
      add :bank_name, :string
      add :currency, :string, null: false, default: "INR"
      add :status, :string, null: false, default: "imported"
      add :total_rows, :integer, null: false, default: 0
      add :imported_rows, :integer, null: false, default: 0
      add :duplicate_rows, :integer, null: false, default: 0
      add :imported_by_id, references(:users, prefix: "public", on_delete: :nilify_all)
      add :imported_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:bank_statements, [:account_key, :file_fingerprint],
             name: :bank_statements_account_file_fingerprint_index
           )

    create index(:bank_statements, [:status])
    create index(:bank_statements, [:imported_at])

    create constraint(:bank_statements, :bank_statements_status_valid,
             check: "status IN ('imported', 'partially_reconciled', 'reconciled')"
           )

    create constraint(:bank_statements, :bank_statements_counts_non_negative,
             check: "total_rows >= 0 AND imported_rows >= 0 AND duplicate_rows >= 0"
           )

    create table(:bank_transactions) do
      add :bank_statement_id, references(:bank_statements, on_delete: :delete_all), null: false
      add :transaction_date, :date, null: false
      add :description, :text, null: false
      add :reference, :string
      add :amount, :bigint, null: false
      add :direction, :string, null: false
      add :currency, :string, null: false
      add :row_fingerprint, :string, null: false
      add :occurrence_index, :integer, null: false, default: 1
      add :status, :string, null: false, default: "unmatched"
      add :matched_invoice_id, references(:invoices, on_delete: :restrict)
      add :confirmed_by_id, references(:users, prefix: "public", on_delete: :nilify_all)
      add :confirmed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:bank_transactions, [:bank_statement_id])
    create index(:bank_transactions, [:transaction_date])
    create index(:bank_transactions, [:status])

    create index(:bank_transactions, [:row_fingerprint, :transaction_date],
             name: :bank_transactions_fingerprint_date_idx
           )

    create unique_index(
             :bank_transactions,
             [:bank_statement_id, :row_fingerprint, :occurrence_index],
             name: :bank_transactions_statement_fingerprint_occ_unique
           )

    create unique_index(:bank_transactions, [:matched_invoice_id],
             where: "matched_invoice_id IS NOT NULL",
             name: :bank_transactions_matched_invoice_unique
           )

    create constraint(:bank_transactions, :bank_transactions_amount_positive, check: "amount > 0")

    create constraint(:bank_transactions, :bank_transactions_occurrence_positive,
             check: "occurrence_index > 0"
           )

    create constraint(:bank_transactions, :bank_transactions_direction_valid,
             check: "direction IN ('credit', 'debit')"
           )

    create constraint(:bank_transactions, :bank_transactions_status_valid,
             check: "status IN ('unmatched', 'matched', 'ignored')"
           )

    create constraint(:bank_transactions, :bank_transactions_match_consistency,
             check:
               "(status = 'matched' AND direction = 'credit' AND matched_invoice_id IS NOT NULL AND confirmed_at IS NOT NULL) OR " <>
                 "(status != 'matched' AND matched_invoice_id IS NULL AND confirmed_at IS NULL AND confirmed_by_id IS NULL)"
           )
  end
end
