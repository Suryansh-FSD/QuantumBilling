defmodule QuantumBilling.Repo.TenantMigrations.RecordComplianceReminderSuccessor do
  use Ecto.Migration

  def up do
    alter table(:compliance_tasks) do
      add :repeat_scheduled_at, :utc_datetime
    end

    # Existing occurrences have no saved relationship. Only backfill a completed
    # occurrence with a matching repeating successor created after completion.
    execute("""
    UPDATE "#{prefix()}"."compliance_tasks" AS original
    SET repeat_scheduled_at = original.completed_at
    WHERE original.completed_at IS NOT NULL
      AND EXISTS (
        SELECT 1 FROM "#{prefix()}"."compliance_tasks" AS candidate
        WHERE candidate.id > original.id
          AND candidate.inserted_at >= original.completed_at
          AND candidate.title = original.title
          AND candidate.kind = original.kind
          AND candidate.repeat = original.repeat
          AND candidate.created_by_id IS NOT DISTINCT FROM original.created_by_id
          AND candidate.notes IS NOT DISTINCT FROM original.notes
          AND candidate.category = original.category
          AND candidate.custom_category IS NOT DISTINCT FROM original.custom_category
          AND candidate.due_date = (original.due_date + CASE original.repeat
            WHEN 'weekly' THEN interval '7 days'
            WHEN 'monthly' THEN interval '1 month'
            WHEN 'quarterly' THEN interval '3 months'
            WHEN 'yearly' THEN interval '1 year'
          END)::date
      )
    """)
  end

  def down do
    alter table(:compliance_tasks) do
      remove :repeat_scheduled_at
    end
  end
end
