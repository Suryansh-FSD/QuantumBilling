defmodule QuantumBilling.Repo.TenantMigrations.AddInvoicePayeeSnapshot do
  use Ecto.Migration

  @moduledoc """
  Each invoice keeps the bank and UPI details it was issued with (#54), so a
  later change in Settings can't rewrite what an invoice already sent asks
  the customer to pay into.

  Existing invoices take the business's current details, the only record
  there is of the ones they were issued with. From here on, a change in
  Settings applies to new invoices only.
  """

  def change do
    alter table(:invoices) do
      add :payee_snapshot, :map
    end

    # Raw SQL skips Ecto's prefix, so the business schema is named. A rollback
    # drops the column, so there is nothing to undo.
    execute(
      """
      UPDATE "#{prefix()}"."invoices"
      SET payee_snapshot = (
        SELECT jsonb_build_object(
          'bank_account_name', bank_account_name,
          'bank_name', bank_name,
          'bank_account_number', bank_account_number,
          'bank_ifsc', bank_ifsc,
          'bank_branch', bank_branch,
          'upi_vpa', upi_vpa,
          'upi_payee_name', upi_payee_name
        )
        FROM "#{prefix()}"."organization_settings"
        ORDER BY id
        LIMIT 1
      )
      WHERE payee_snapshot IS NULL
      """,
      fn -> :ok end
    )
  end
end
