defmodule QuantumBilling.Recurring.RecurringProfile do
  @moduledoc """
  A schedule profile for automatically issuing recurring GST invoices.

  Deleting a profile sets `deleted_at` and moves it to the Bin. `kept/1` is the
  filter every read goes through, and the one that matters most is the billing
  sweep: a profile in the Bin must not go on issuing invoices.
  """
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]

  alias QuantumBilling.Compliance
  alias QuantumBilling.CustomFields

  @frequencies ["Monthly", "Quarterly", "Annually"]
  @statuses ["Active", "Paused"]

  schema "recurring_profiles" do
    field :title, :string
    field :frequency, :string, default: "Monthly"
    field :next_run_date, :date
    field :billing_day, :integer
    field :month_end, :boolean, virtual: true, default: false
    field :status, :string, default: "Active"
    field :auto_send_email, :boolean, default: true
    field :items_json, :string

    # Failure tracking and circuit breaker
    field :consecutive_failures, :integer, default: 0
    field :last_failed_at, :utc_datetime
    field :last_failure_reason, :string

    # Set when the profile is moved to the Bin. Never cast.
    field :deleted_at, :utc_datetime

    belongs_to :client, QuantumBilling.Clients.Client

    # Values for the business's own fields. Written only by CustomFields.cast/4.
    field :custom_fields, :map, default: %{}

    timestamps(type: :utc_datetime)
  end

  @castable ~w(title frequency next_run_date status auto_send_email client_id items_json month_end)a
  @max_circuit_failures 3

  def changeset(profile, attrs) do
    changeset =
      profile
      |> cast(attrs, @castable)
      |> set_billing_day()
      |> validate_required([:title, :frequency, :next_run_date, :client_id])
      |> validate_inclusion(:frequency, @frequencies)
      |> validate_inclusion(:status, @statuses)
      |> CustomFields.cast("recurring_profile", attrs)

    if get_change(changeset, :status) == "Active" and profile.status == "Paused" do
      changeset
      |> put_change(:consecutive_failures, 0)
      |> put_change(:last_failure_reason, nil)
      |> put_change(:last_failed_at, nil)
    else
      changeset
    end
  end

  defp set_billing_day(changeset) do
    case get_change(changeset, :next_run_date) do
      %Date{day: day} = date ->
        if get_field(changeset, :month_end) do
          change(changeset, next_run_date: Date.end_of_month(date), billing_day: 31)
        else
          put_change(changeset, :billing_day, day)
        end

      _unchanged_or_invalid ->
        changeset
    end
  end

  @doc """
  Changes only the next run date, and always takes the billing day from it,
  even when the date itself is unchanged. `month_end` moves the date to the
  end of its month and bills on the last day from then on.
  """
  def reschedule_changeset(profile, next_run_date, month_end \\ false) do
    changeset =
      profile
      |> cast(%{next_run_date: next_run_date}, [:next_run_date])
      |> validate_required([:next_run_date])

    case changeset do
      %{valid?: true} when month_end ->
        date = Date.end_of_month(get_field(changeset, :next_run_date))
        changeset |> put_change(:next_run_date, date) |> put_change(:billing_day, 31)

      %{valid?: true} ->
        put_change(changeset, :billing_day, get_field(changeset, :next_run_date).day)

      invalid ->
        invalid
    end
  end

  @doc """
  Records a billing failure on the profile. Retries on the same business-local
  day count once, so one bad day cannot pause the profile on its own. The
  profile pauses once consecutive failures reach `max_failures`.
  """
  def record_failure_changeset(
        profile,
        reason,
        today \\ Compliance.local_date(),
        max_failures \\ @max_circuit_failures
      ) do
    failures =
      if failed_on?(profile, today),
        do: max(profile.consecutive_failures || 0, 1),
        else: (profile.consecutive_failures || 0) + 1

    changes = %{
      consecutive_failures: failures,
      last_failed_at: DateTime.truncate(Compliance.now(), :second),
      last_failure_reason: describe(reason)
    }

    changes = if failures >= max_failures, do: Map.put(changes, :status, "Paused"), else: changes

    change(profile, changes)
  end

  @doc "Whether the profile's last billing failure fell on `today`, in the business's time zone."
  def failed_on?(%__MODULE__{last_failed_at: %DateTime{} = failed_at}, %Date{} = today),
    do: Compliance.local_date(failed_at) == today

  def failed_on?(_profile, _today), do: false

  @doc """
  Whether the circuit breaker paused the profile, rather than its owner. Such a
  profile still owes the cycle that failed.
  """
  def auto_paused?(%__MODULE__{status: "Paused", consecutive_failures: failures})
      when is_integer(failures),
      do: failures >= @max_circuit_failures

  def auto_paused?(_profile), do: false

  @doc """
  Resets failure tracking on successful billing.
  """
  def reset_failure_changeset(profile) do
    change(profile, consecutive_failures: 0, last_failure_reason: nil, last_failed_at: nil)
  end

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason), do: inspect(reason)

  @doc "Narrows `query` to profiles that are not in the Bin."
  def kept(query \\ __MODULE__) do
    from p in query, where: is_nil(p.deleted_at)
  end

  @doc "Narrows `query` to profiles that are in the Bin."
  def binned(query \\ __MODULE__) do
    from p in query, where: not is_nil(p.deleted_at)
  end

  @doc "Moves a profile to the Bin."
  def bin_changeset(profile), do: change(profile, deleted_at: DateTime.utc_now(:second))

  @doc "Takes a profile back out of the Bin."
  def restore_changeset(profile), do: change(profile, deleted_at: nil)
end
