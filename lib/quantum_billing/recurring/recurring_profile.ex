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

    # Set when the profile is moved to the Bin. Never cast.
    field :deleted_at, :utc_datetime

    belongs_to :client, QuantumBilling.Clients.Client

    # Values for the business's own fields. Written only by CustomFields.cast/4.
    field :custom_fields, :map, default: %{}

    timestamps(type: :utc_datetime)
  end

  @castable ~w(title frequency next_run_date status auto_send_email client_id items_json month_end)a

  def changeset(profile, attrs) do
    profile
    |> cast(attrs, @castable)
    |> set_billing_day()
    |> validate_required([:title, :frequency, :next_run_date, :client_id])
    |> validate_inclusion(:frequency, @frequencies)
    |> validate_inclusion(:status, @statuses)
    |> CustomFields.cast("recurring_profile", attrs)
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
