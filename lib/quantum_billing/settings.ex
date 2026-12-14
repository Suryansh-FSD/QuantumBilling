defmodule QuantumBilling.Settings do
  @moduledoc """
  The current business's settings: one row, or an unsaved struct of defaults while there is none.
  """

  import Ecto.Query, warn: false

  alias QuantumBilling.Accounts.Scope
  alias QuantumBilling.Accounts.User
  alias QuantumBilling.Audit
  alias QuantumBilling.Businesses.Business
  alias QuantumBilling.Businesses.Membership
  alias QuantumBilling.Compliance
  alias QuantumBilling.Currency
  alias QuantumBilling.Events
  alias QuantumBilling.InstallationSettings
  alias QuantumBilling.Repo
  alias QuantumBilling.SecurityAlerts
  alias QuantumBilling.Settings.Organization
  alias QuantumBilling.Settings.DocumentCounter

  @payee_fields Organization.payee_fields()

  @doc "The settings fields that determine where customers pay."
  def payee_fields, do: @payee_fields

  @doc """
  Subscribes the caller to settings changes.
  """
  def subscribe, do: Events.subscribe(Events.settings_topic())

  @doc "The organisation's settings, or an unsaved struct with the defaults."
  def get_organization do
    Repo.one(from o in Organization, order_by: [asc: o.id], limit: 1) || %Organization{}
  end

  @doc "The ISO code of the currency the business bills in."
  def currency_code, do: Organization.currency_code(get_organization())

  @doc """
  Makes sure the settings row exists, and returns it.

  Call it before locking the row (e.g. invoice numbering): `FOR UPDATE` locks
  nothing on an empty table, and concurrent inserts would deadlock.
  """
  def ensure_organization do
    case Repo.one(from o in Organization, order_by: [asc: o.id], limit: 1) do
      nil ->
        %Organization{}
        |> Ecto.Changeset.change(%{})
        |> Repo.insert(on_conflict: :nothing, conflict_target: :singleton)

        # Re-read: on a conflict the insert comes back without an id.
        Repo.one(from o in Organization, order_by: [asc: o.id], limit: 1)

      organization ->
        organization
    end
  end

  @doc """
  Builds a changeset for one section of the settings.
  """
  def change_organization(%Organization{} = organization, attrs, section) do
    organization
    |> numbering_base(section)
    |> Organization.changeset(attrs, section)
    |> guard_decimal_places()
  end

  # A financial-year series' Next number is its counter for this year, not the
  # organization field, so the form starts from that counter.
  defp numbering_base(organization, :invoice),
    do: DocumentCounter.current_numbers(organization, today(organization))

  defp numbering_base(organization, _section), do: organization

  @doc """
  Saves one section, inserting the row the first time: `{:ok, org}` or `{:error, changeset}`.

  Changes go to the audit log. Payee changes require an owner’s `:scope` and are always audited.
  Pass `audit: false` for defaults when a new business is seeded.
  """
  def update_section(%Organization{} = organization, attrs, section, opts \\ []) do
    changeset = organization |> change_organization(attrs, section) |> resolve_relay(section)

    result =
      if changeset.valid? and payee_changed?(changeset) do
        save_payee_settings(changeset, attrs, section, Keyword.get(opts, :scope))
      else
        with {:ok, saved} <- save(changeset, section) do
          if Keyword.get(opts, :audit, true), do: audit_section(changeset, section)
          {:ok, saved}
        end
      end

    with {:ok, saved} <- result do
      Events.broadcast_from(Events.settings_topic(), {:settings_updated, saved})
    end

    result
  end

  defp save_payee_settings(original, attrs, section, scope) do
    result =
      Repo.transact(fn ->
        if lock_payee_owner(scope) do
          %{id: id} = ensure_organization()
          organization = Repo.one!(from o in Organization, where: o.id == ^id, lock: "FOR UPDATE")
          changeset = change_organization(organization, attrs, section)

          with {:ok, saved} <- save(changeset, section),
               :ok <- audit_section(changeset, section, user_id: scope.user.id) do
            {:ok, {saved, payee_changed?(changeset)}}
          end
        else
          errors =
            Enum.reduce(@payee_fields, original, fn field, changeset ->
              if Ecto.Changeset.changed?(changeset, field) do
                Ecto.Changeset.add_error(
                  changeset,
                  field,
                  "can only be changed by a business owner"
                )
              else
                changeset
              end
            end)

          {:error, %{errors | action: :update}}
        end
      end)

    with {:ok, {saved, payee_changed?}} <- result do
      if payee_changed?,
        do:
          SecurityAlerts.admin_event(
            scope.business,
            scope.user,
            "changed invoice payment details"
          )

      {:ok, saved}
    end
  end

  defp lock_payee_owner(%Scope{user: %User{id: user_id}, business: %Business{id: business_id}}) do
    case Repo.business() do
      %Business{id: ^business_id} ->
        Repo.one(
          from m in Membership,
            join: business in assoc(m, :business),
            where: m.user_id == ^user_id and m.business_id == ^business_id and m.role == "owner",
            where: is_nil(business.archived_at),
            select: m.id,
            lock: "FOR SHARE"
        ) != nil

      _other ->
        false
    end
  end

  defp lock_payee_owner(_scope), do: false

  defp payee_changed?(changeset) do
    Enum.any?(@payee_fields, &Ecto.Changeset.changed?(changeset, &1))
  end

  defp resolve_relay(changeset, :smtp), do: Organization.validate_smtp_relay(changeset)
  defp resolve_relay(changeset, _section), do: changeset

  # Client amounts, money custom fields and their defaults are minor units of
  # the business currency, so moving between two and three decimal places
  # (INR to KWD) would scale them by ten. Allowed while there are none.
  defp guard_decimal_places(changeset) do
    with {:ok, label} <- Ecto.Changeset.fetch_change(changeset, :currency),
         true <- changeset.valid?,
         from = Organization.currency_code(changeset.data),
         to = Currency.code_from_label(label),
         true <- Currency.exponent(from) != Currency.exponent(to),
         true <- has_money_records?() do
      Ecto.Changeset.add_error(
        changeset,
        :currency,
        "can't move between two- and three-decimal currencies once you have clients, " <>
          "documents or default amounts on custom fields"
      )
    else
      _same_places_or_empty -> changeset
    end
  end

  defp has_money_records? do
    Enum.any?(
      [
        QuantumBilling.Clients.Client,
        QuantumBilling.Invoices.Invoice,
        QuantumBilling.Quotations.Quotation,
        QuantumBilling.Recurring.RecurringProfile
      ],
      &Repo.exists?/1
    ) or money_defaults?()
  end

  defp money_defaults? do
    from(d in QuantumBilling.CustomFields.FieldDefinition,
      where: d.type == "money",
      select: d.options
    )
    |> Repo.all()
    |> Enum.any?(&Map.has_key?(&1 || %{}, "default"))
  end

  @section_titles %{
    company: "Company profile",
    general: "General settings",
    invoice: "Invoice settings",
    e_way_bill: "E-way bill settings",
    tax: "Tax settings",
    customization: "Invoice customization",
    notifications: "Notifications",
    smtp: "SMTP server",
    backup: "Backup & restore",
    integrations: "Integrations",
    security: "Security & access",
    preferences: "Preferences"
  }

  @doc "The name a person knows a settings section by."
  def section_title(section),
    do:
      Map.get_lazy(@section_titles, section, fn ->
        section |> to_string() |> String.capitalize()
      end)

  defp audit_section(changeset, section, opts \\ []) do
    changes =
      changeset
      |> Audit.changes()
      |> mask_audited_account_number()

    if changes == %{} do
      :ok
    else
      opts =
        Keyword.merge(opts,
          label: section_title(section),
          changes: changes,
          details: %{section: to_string(section)}
        )

      case Audit.log_event(:settings_updated, "Settings", to_string(section), opts) do
        {:ok, _entry} -> :ok
        {:error, _changeset} = error -> error
      end
    end
  end

  defp mask_audited_account_number(%{"bank_account_number" => account} = changes) do
    Map.put(
      changes,
      "bank_account_number",
      Map.new(account, fn {key, value} ->
        {key, mask_account_number(value)}
      end)
    )
  end

  defp mask_audited_account_number(changes), do: changes

  defp mask_account_number(nil), do: nil

  defp mask_account_number(number) when byte_size(number) > 4,
    do: "••••" <> String.slice(number, -4, 4)

  defp mask_account_number(_short_number), do: "••••"

  # The Security section also holds the installation's sign-in rules, which
  # apply to every business: saved with the business's own fields, or neither.
  defp save(changeset, :security) do
    Repo.transaction(fn ->
      with {:ok, saved} <- Repo.insert_or_update(changeset),
           {:ok, _rules} <-
             InstallationSettings.update(
               InstallationSettings.get(),
               Map.take(saved, InstallationSettings.fields())
             ) do
        saved
      else
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  defp save(changeset, :invoice) do
    {changeset, counters} =
      if changeset.valid?,
        do: DocumentCounter.settle(changeset, today(changeset.data)),
        else: {changeset, []}

    Repo.transact(fn ->
      with {:ok, saved} <- Repo.insert_or_update(changeset) do
        DocumentCounter.put_counters(counters)
        # The form started from this year's counters; return the stored fields.
        {:ok, Repo.reload!(saved)}
      end
    end)
  end

  defp save(changeset, _section), do: Repo.insert_or_update(changeset)

  @doc "`organization` with the installation's sign-in rules filled in, for the Security form."
  def with_installation_rules(%Organization{} = organization) do
    Map.merge(organization, Map.take(InstallationSettings.get(), InstallationSettings.fields()))
  end

  @doc "Financial years for the settings dropdown, newest first."
  def financial_years(today \\ Compliance.local_date(), back \\ 3, forward \\ 1) do
    {current_start, _} = Compliance.financial_year(today)

    for offset <- forward..-back//-1 do
      start_year = current_start.year + offset
      short = start_year |> Kernel.+(1) |> to_string() |> String.slice(2..3)

      "#{start_year}-#{short} (Apr #{start_year} - Mar #{start_year + 1})"
    end
  end

  @doc """
  The invoice number that would be issued next for an invoice dated `date`
  (today by default; a `Date` or an ISO 8601 string), e.g. `"INV-0001"`.
  """
  def next_invoice_number(%Organization{} = organization, date \\ nil) do
    preview_number(organization, "invoice", date)
  end

  @doc """
  The number the next note of `note_type` (`"Credit"` or `"Debit"`) would get,
  e.g. `"CN-0001"`. Notes use the invoice padding.
  """
  def next_note_number(%Organization{} = organization, "Credit") do
    preview_number(organization, "credit", nil)
  end

  def next_note_number(%Organization{} = organization, "Debit") do
    preview_number(organization, "debit", nil)
  end

  @doc """
  The number the next quotation dated `date` would get (today by default), e.g.
  `"QT-0001"`. Quotations use the invoice padding.
  """
  def next_quotation_number(%Organization{} = organization, date \\ nil) do
    preview_number(organization, "quotation", date)
  end

  @doc """
  The number the next document of `series` (`"invoice"`, `"credit"`, `"debit"`
  or `"quotation"`) dated today would get from `organization`'s numbering
  fields as they stand: the Settings preview, before the form is saved.
  """
  def numbering_preview(%Organization{} = organization, series) do
    case DocumentCounter.preview_settings(organization, series, today(organization)) do
      {:ok, number} -> number
      {:error, :invalid_document_number} -> "—"
    end
  end

  @doc "Whether `prefix` starts a new numbering series each financial year."
  def yearly_prefix?(prefix) when is_binary(prefix), do: DocumentCounter.yearly?(prefix)
  def yearly_prefix?(_prefix), do: false

  defp preview_number(organization, series, date) do
    case DocumentCounter.preview(organization, series, document_date(organization, date)) do
      {:ok, number} -> number
      {:error, :invalid_document_number} -> "—"
    end
  end

  defp document_date(_organization, %Date{} = date), do: date

  defp document_date(organization, date) when is_binary(date) do
    case Date.from_iso8601(date) do
      {:ok, date} -> date
      {:error, _} -> today(organization)
    end
  end

  defp document_date(organization, _date), do: today(organization)

  defp today(organization),
    do: Compliance.local_date(Compliance.now(), organization.timezone || "UTC")
end
