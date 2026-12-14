defmodule QuantumBilling.Repo.TenantMigrations.CreateDocumentCounters do
  use Ecto.Migration

  def up do
    create table(:document_counters) do
      add :series, :string, null: false
      add :period_key, :string, null: false
      add :next_number, :bigint, null: false, default: 1
    end

    create unique_index(:document_counters, [:series, :period_key])

    create constraint(:document_counters, :document_counters_series,
             check: "series IN ('invoice', 'credit', 'debit', 'quotation')"
           )

    create constraint(:document_counters, :document_counters_positive_next_number,
             check: "next_number > 0"
           )

    for table <- [:invoices, :quotations, :credit_notes] do
      alter table(table) do
        add :numbering_period, :string
      end
    end

    execute("""
    INSERT INTO "#{prefix()}".document_counters (series, period_key, next_number)
    SELECT series, 'all', GREATEST(1, next_number)
    FROM (SELECT * FROM "#{prefix()}".organization_settings ORDER BY id LIMIT 1) AS settings
    CROSS JOIN LATERAL (VALUES
      ('invoice', settings.invoice_next_number),
      ('credit', settings.credit_note_next_number),
      ('debit', settings.debit_note_next_number),
      ('quotation', settings.quotation_next_number)
    ) AS counters(series, next_number)
    """)
  end

  def down do
    for table <- [:invoices, :quotations, :credit_notes] do
      alter table(table) do
        remove :numbering_period
      end
    end

    drop table(:document_counters)
  end
end
