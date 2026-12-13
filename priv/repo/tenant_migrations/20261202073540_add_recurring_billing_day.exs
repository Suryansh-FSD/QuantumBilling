defmodule QuantumBilling.Repo.TenantMigrations.AddRecurringBillingDay do
  use Ecto.Migration

  def up do
    alter table(:recurring_profiles) do
      add :billing_day, :smallint
    end

    execute("""
    UPDATE "#{prefix()}"."recurring_profiles"
    SET billing_day = EXTRACT(DAY FROM next_run_date)::smallint
    """)

    alter table(:recurring_profiles) do
      modify :billing_day, :smallint, null: false
    end

    create constraint(:recurring_profiles, :recurring_profiles_billing_day_valid,
             check: "billing_day BETWEEN 1 AND 31"
           )
  end

  def down do
    drop constraint(:recurring_profiles, :recurring_profiles_billing_day_valid)

    alter table(:recurring_profiles) do
      remove :billing_day
    end
  end
end
