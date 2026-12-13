defmodule QuantumBilling.Repo.TenantMigrations.RecordInvoicePaymentAmounts do
  use Ecto.Migration

  def change do
    alter table(:invoices) do
      add :razorpay_payment_link_amount, :bigint
      add :settled_amount, :bigint
    end
  end
end
