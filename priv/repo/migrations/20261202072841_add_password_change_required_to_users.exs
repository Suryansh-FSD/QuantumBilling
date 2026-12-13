defmodule QuantumBilling.Repo.Migrations.AddPasswordChangeRequiredToUsers do
  use Ecto.Migration

  # Set on an account an owner created with a temporary password: until its
  # holder chooses their own, the only page it can open is the one to do that.
  def change do
    alter table(:users, prefix: "public") do
      add :password_change_required, :boolean, null: false, default: false
    end
  end
end
