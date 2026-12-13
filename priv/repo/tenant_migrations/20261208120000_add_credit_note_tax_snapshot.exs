defmodule QuantumBilling.Repo.TenantMigrations.AddCreditNoteTaxSnapshot do
  use Ecto.Migration

  def change do
    alter table(:credit_notes) do
      add :tax_snapshot, :map
    end
  end
end
