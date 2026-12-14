defmodule QuantumBilling.Settings.Organization do
  @moduledoc """
  The organisation's settings, one row. Each Settings panel has its own
  changeset, so saving one panel isn't blocked by another's fields.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  import Ecto.Changeset

  alias QuantumBilling.Encrypted
  alias QuantumBilling.EWayBills.EWayBillForm
  alias QuantumBilling.GST
  alias QuantumBilling.Money.Paise
  alias QuantumBilling.Tax
  alias QuantumBilling.Webhooks.UrlGuard

  @gst_rates [0, 5, 12, 18, 28]

  @currencies QuantumBilling.Currency.labels()

  @date_formats [
    "DD MMM YYYY",
    "DD/MM/YYYY",
    "MM/DD/YYYY",
    "YYYY-MM-DD"
  ]

  # The zone each tax country's businesses start on: India for GST, and one per
  # VAT country.
  @country_timezones %{
    "IN" => "Asia/Kolkata",
    "AE" => "Asia/Dubai",
    "SA" => "Asia/Riyadh",
    "BH" => "Asia/Bahrain",
    "OM" => "Asia/Muscat",
    "GB" => "Europe/London",
    "AT" => "Europe/Vienna",
    "BE" => "Europe/Brussels",
    "BG" => "Europe/Sofia",
    "CY" => "Asia/Nicosia",
    "CZ" => "Europe/Prague",
    "DE" => "Europe/Berlin",
    "DK" => "Europe/Copenhagen",
    "EE" => "Europe/Tallinn",
    "ES" => "Europe/Madrid",
    "FI" => "Europe/Helsinki",
    "FR" => "Europe/Paris",
    "GR" => "Europe/Athens",
    "HR" => "Europe/Zagreb",
    "HU" => "Europe/Budapest",
    "IE" => "Europe/Dublin",
    "IT" => "Europe/Rome",
    "LT" => "Europe/Vilnius",
    "LU" => "Europe/Luxembourg",
    "LV" => "Europe/Riga",
    "MT" => "Europe/Malta",
    "NL" => "Europe/Amsterdam",
    "PL" => "Europe/Warsaw",
    "PT" => "Europe/Lisbon",
    "RO" => "Europe/Bucharest",
    "SE" => "Europe/Stockholm",
    "SI" => "Europe/Ljubljana",
    "SK" => "Europe/Bratislava"
  }

  # Islands that keep a different clock from their country's mainland.
  @island_timezones %{"Atlantic/Canary" => "ES", "Atlantic/Azores" => "PT"}

  @timezones Map.values(@country_timezones) ++ Map.keys(@island_timezones)

  @languages ["en"]

  @rows_per_page [10, 25, 50, 100]

  schema "organization_settings" do
    field :company_name, :string
    field :trade_name, :string
    field :address, :string
    # Arabic name and address, printed on Saudi invoices (ZATCA Phase 1). The
    # name is also the seller name in the QR code.
    field :company_name_ar, :string
    field :address_ar, :string
    # Kept apart from the address: the e-invoice schema needs city and PIN as fields.
    field :city, :string
    field :pincode, :string
    field :phone, :string
    field :email, :string

    field :gstin, :string
    field :pan, :string
    field :state, :string

    field :currency, :string, default: "INR (₹) - Indian Rupee"
    field :financial_year, :string
    field :timezone, :string, default: "Asia/Kolkata"
    field :date_format, :string, default: "DD MMM YYYY"

    field :invoice_prefix, :string, default: "INV"
    field :invoice_next_number, :integer, default: 1
    field :invoice_number_padding, :integer, default: 4
    field :invoice_due_days, :integer, default: 30
    field :invoice_terms, :string

    # Each note type runs its own series (Rule 53), padded like invoices.
    field :credit_note_prefix, :string, default: "CN"
    field :credit_note_next_number, :integer, default: 1
    field :debit_note_prefix, :string, default: "DN"
    field :debit_note_next_number, :integer, default: 1

    # Quotations run their own series too; they are not tax documents.
    field :quotation_prefix, :string, default: "QT"
    field :quotation_next_number, :integer, default: 1
    # How long a new quotation stays valid, in days.
    field :quotation_validity_days, :integer, default: 30

    field :ewb_transport_mode, :string, default: "Road"
    field :ewb_transporter_id, :string
    field :ewb_threshold_value, Paise, default: 5_000_000
    field :ewb_auto_generate, :boolean, default: false

    field :default_gst_rate, :integer, default: 18
    field :cess_enabled, :boolean, default: false
    field :composition_scheme, :boolean, default: false
    field :tds_enabled, :boolean, default: false

    # "gst" or "vat" (see QuantumBilling.Tax). VAT businesses keep their rates in tax_rates.
    field :tax_regime, :string, default: "gst"
    field :vat_number, :string
    field :vat_country, :string
    field :prices_include_tax, :boolean, default: false
    # nil is the regime's default: whole units for GST, exact for VAT.
    field :round_to_whole_units, :boolean

    field :notify_invoice_created, :boolean, default: true
    field :notify_ewb_generated, :boolean, default: true
    field :notify_filing_reminders, :boolean, default: true
    field :reminder_lead_days, :integer, default: 7

    field :language, :string, default: "en"
    field :rows_per_page, :integer, default: 10

    # SMTP. The password is encrypted at rest (see Encrypted.Secret).
    field :smtp_host, :string
    field :smtp_port, :integer, default: 587
    field :smtp_username, :string
    field :smtp_password, Encrypted.Secret, redact: true
    field :smtp_ssl, :boolean, default: false
    field :smtp_from_email, :string
    field :smtp_from_name, :string

    # UPI: printed on the invoice, so not a secret.
    field :upi_vpa, :string
    field :upi_payee_name, :string

    # Integrations. The credentials among them are encrypted.
    field :razorpay_key_id, :string
    field :razorpay_key_secret, Encrypted.Secret, redact: true
    # Verifies incoming Razorpay webhooks for this business only.
    field :razorpay_webhook_secret, Encrypted.Secret, redact: true
    field :irp_username, :string
    field :irp_password, Encrypted.Secret, redact: true
    field :irp_client_id, :string
    field :webhook_url, :string
    field :webhook_secret, Encrypted.Secret, redact: true

    # Security: the sign-in rules belong to `InstallationSettings` and are virtual
    # here so one form edits them beside this business's audit retention.
    field :allowed_ips, :string, virtual: true
    field :session_timeout_minutes, :integer, default: 60, virtual: true
    field :enforce_2fa, :boolean, default: false, virtual: true
    field :single_session, :boolean, default: false, virtual: true
    field :audit_retention_days, :integer, default: 90

    field :doc_logo_path, :string

    # Printed by the Payment details block on an invoice design.
    field :bank_account_name, :string
    field :bank_name, :string
    field :bank_account_number, :string
    field :bank_ifsc, :string
    field :bank_branch, :string

    field :singleton, :boolean, default: true

    timestamps(type: :utc_datetime)
  end

  @general ~w(company_name trade_name address city pincode phone email gstin pan
              state currency financial_year timezone date_format company_name_ar
              address_ar)a

  @invoice ~w(invoice_prefix invoice_next_number invoice_number_padding
              invoice_due_days invoice_terms credit_note_prefix credit_note_next_number
              debit_note_prefix debit_note_next_number quotation_prefix
              quotation_next_number quotation_validity_days)a

  # Each numbering series as {prefix field, next number field}.
  @series [
    {:invoice_prefix, :invoice_next_number},
    {:credit_note_prefix, :credit_note_next_number},
    {:debit_note_prefix, :debit_note_next_number},
    {:quotation_prefix, :quotation_next_number}
  ]

  @bank ~w(bank_account_name bank_name bank_account_number bank_ifsc bank_branch)a

  @e_way_bill ~w(ewb_transport_mode ewb_transporter_id ewb_threshold_value
                 ewb_auto_generate)a

  @tax ~w(default_gst_rate cess_enabled composition_scheme tds_enabled tax_regime vat_number
          vat_country prices_include_tax round_to_whole_units)a

  @notifications ~w(notify_invoice_created notify_ewb_generated
                    notify_filing_reminders reminder_lead_days)a

  @preferences ~w(language rows_per_page)a

  @customization ~w(doc_logo_path)a

  @smtp ~w(smtp_host smtp_port smtp_username smtp_password smtp_ssl smtp_from_email smtp_from_name)a

  # `webhook_url` and `webhook_secret` are legacy; webhooks have their own endpoints now.
  @integrations ~w(upi_vpa upi_payee_name razorpay_key_id razorpay_key_secret
                   razorpay_webhook_secret irp_username irp_password irp_client_id)a

  @security ~w(allowed_ips session_timeout_minutes enforce_2fa single_session audit_retention_days)a

  @doc "The changeset for one Settings section."
  def changeset(organization, attrs, section)

  def changeset(organization, attrs, :general) do
    organization
    |> cast(attrs, @general)
    |> validate_required([:company_name])
    |> validate_length(:company_name, max: 160)
    |> validate_length(:company_name_ar, max: 160)
    |> validate_qr_bytes(:company_name_ar)
    |> validate_length(:address_ar, max: 500)
    |> validate_postal_code()
    |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/,
      message: "must have the @ sign and no spaces"
    )
    |> GST.validate_gstin(:gstin)
    |> GST.validate_pan(:pan)
    |> GST.validate_gstin_matches_pan(:gstin, :pan)
    |> validate_inclusion(:state, EWayBillForm.states())
    |> validate_inclusion(:currency, @currencies)
    |> validate_currency_regime(:currency)
    |> validate_inclusion(:date_format, @date_formats)
    |> validate_inclusion(:timezone, @timezones)
  end

  def changeset(organization, attrs, :invoice) do
    organization
    |> cast(attrs, @invoice ++ @bank)
    |> trim(@bank)
    |> update_change(:bank_ifsc, &String.upcase/1)
    |> validate_format(:bank_ifsc, ~r/^[A-Z]{4}0[A-Z0-9]{6}$/,
      message: "must be 11 characters like HDFC0001234"
    )
    |> update_change(:bank_account_number, &String.replace(&1, " ", ""))
    |> validate_format(:bank_account_number, ~r/^[0-9]{6,20}$/, message: "must be 6 to 20 digits")
    |> validate_length(:bank_account_name, max: 120)
    |> validate_length(:bank_name, max: 120)
    |> validate_length(:bank_branch, max: 120)
    |> validate_number(:invoice_number_padding, greater_than_or_equal_to: 0, less_than: 12)
    |> validate_number(:invoice_due_days, greater_than_or_equal_to: 0, less_than_or_equal_to: 365)
    |> validate_required([:quotation_validity_days])
    |> validate_number(:quotation_validity_days,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 365
    )
    |> check_constraint(:quotation_validity_days,
      name: :organization_settings_quotation_validity_valid,
      message: "must be between 1 and 365 days"
    )
    |> validate_series()
  end

  def changeset(organization, attrs, :e_way_bill) do
    organization
    |> cast(attrs, @e_way_bill)
    |> validate_inclusion(:ewb_transport_mode, EWayBillForm.transport_modes())
    |> maybe_validate_transporter_id()
    |> validate_number(:ewb_threshold_value, greater_than_or_equal_to: 0)
  end

  def changeset(organization, attrs, :tax) do
    organization
    |> cast(attrs, @tax)
    |> validate_inclusion(:default_gst_rate, @gst_rates,
      message: "must be one of the GST slabs: #{Enum.join(@gst_rates, ", ")}"
    )
    |> validate_required([:tax_regime])
    |> validate_inclusion(:tax_regime, Tax.regime_codes())
    |> validate_currency_regime(:tax_regime)
    |> validate_vat()
    |> follow_country_timezone()
  end

  def changeset(organization, attrs, :notifications) do
    organization
    |> cast(attrs, @notifications)
    |> validate_number(:reminder_lead_days,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 60
    )
  end

  def changeset(organization, attrs, :preferences) do
    organization
    |> cast(attrs, @preferences)
    |> validate_inclusion(:language, @languages)
    |> validate_inclusion(:rows_per_page, @rows_per_page)
  end

  def changeset(organization, attrs, :customization) do
    cast(organization, attrs, @customization)
  end

  def changeset(organization, attrs, :smtp) do
    organization
    |> cast(attrs, @smtp)
    |> keep_stored_secrets()
    |> trim(@smtp)
    |> validate_smtp_port()
    |> validate_format(:smtp_from_email, ~r/^[^@,;\s]+@[^@,;\s]+$/,
      message: "must have the @ sign and no spaces"
    )
    |> validate_format(:smtp_host, ~r|^[^\s/:]+$|,
      message: "must be a hostname only, without https:// or a port"
    )
    |> validate_smtp_host_guard()
    |> validate_smtp_credentials_paired()
  end

  def changeset(organization, attrs, :integrations) do
    organization
    |> cast(attrs, @integrations)
    |> keep_stored_secrets()
    |> trim(@integrations)
    |> validate_upi_vpa()
  end

  def changeset(organization, attrs, :security) do
    organization
    |> cast(attrs, @security)
    |> validate_number(:session_timeout_minutes, greater_than: 0, less_than_or_equal_to: 10_080)
    |> validate_number(:audit_retention_days, greater_than: 0, less_than_or_equal_to: 3_650)
    |> validate_allowed_ips()
  end

  # Credentials for other systems: never rendered back into the settings page.
  @write_only ~w(smtp_password razorpay_key_secret razorpay_webhook_secret irp_password
                 webhook_secret)a

  @doc "Whether this business has its own Razorpay webhook secret, without revealing it."
  def razorpay_webhook_secret_set?(%__MODULE__{razorpay_webhook_secret: secret}),
    do: is_binary(secret) and String.trim(secret) != ""

  @doc """
  The organisation with stored secrets blanked for display. A blank secret on save keeps the stored one.
  """
  def scrub_secrets(%__MODULE__{} = organization) do
    Enum.reduce(@write_only, organization, &Map.put(&2, &1, nil))
  end

  # A blank secret field means "unchanged"; the form never shows the stored value.
  defp keep_stored_secrets(changeset) do
    Enum.reduce(@write_only, changeset, fn field, acc ->
      # fetch_change/2 tells a cleared field (nil change) from an untouched one.
      case fetch_change(acc, field) do
        {:ok, nil} -> delete_change(acc, field)
        {:ok, value} when is_binary(value) -> maybe_drop_blank(acc, field, value)
        _no_change -> acc
      end
    end)
  end

  defp maybe_drop_blank(changeset, field, value) do
    if String.trim(value) == "", do: delete_change(changeset, field), else: changeset
  end

  defp trim(changeset, fields) do
    Enum.reduce(fields, changeset, fn field, acc ->
      case get_change(acc, field) do
        value when is_binary(value) -> put_change(acc, field, String.trim(value))
        _other -> acc
      end
    end)
  end

  defp validate_smtp_credentials_paired(changeset) do
    username = get_field(changeset, :smtp_username)
    password = get_field(changeset, :smtp_password)

    if present?(username) and not present?(password) do
      add_error(changeset, :smtp_password, "is required when a username is set")
    else
      changeset
    end
  end

  # Runs on every keystroke, so no DNS here: `validate_smtp_relay/1` resolves on save.
  defp validate_smtp_host_guard(changeset) do
    guard_smtp_host(changeset, &UrlGuard.check_smtp_host_name/1)
  end

  @doc """
  Refuses an SMTP host that resolves to a private address. It looks the host
  up in DNS, so `Settings.update_section/4` runs it on save, not while typing.
  """
  def validate_smtp_relay(changeset) do
    if changeset.valid? do
      guard_smtp_host(changeset, &UrlGuard.check_smtp_host/1)
    else
      changeset
    end
  end

  defp guard_smtp_host(changeset, check) do
    host = get_field(changeset, :smtp_host)

    cond do
      not present?(host) ->
        changeset

      UrlGuard.private_smtp_relays_allowed?() ->
        changeset

      true ->
        case check.(host) do
          :ok -> changeset
          {:error, message} -> add_error(changeset, :smtp_host, message)
        end
    end
  end

  defp validate_smtp_port(changeset) do
    changeset =
      validate_number(changeset, :smtp_port,
        greater_than: 0,
        less_than_or_equal_to: 65_535
      )

    if UrlGuard.private_smtp_relays_allowed?() or not changeset.valid? do
      changeset
    else
      validate_inclusion(changeset, :smtp_port, [25, 465, 587, 2525],
        message: "must be one of 25, 465, 587 or 2525"
      )
    end
  end

  # The common mistake is entering an email address.
  @doc """
  A document number from its series, e.g. `document_number("CN", 7, 4)` is
  `"CN-0007"`.
  """
  def document_number(prefix, number, padding) do
    "#{prefix}-#{number |> to_string() |> String.pad_leading(padding || 0, "0")}"
  end

  # Every series must give numbers GST accepts (Rule 46(b), Rule 53). Only the
  # next number is checked: at the usual padding it takes thousands more
  # documents to grow a digit, and changing the prefix starts a new series.
  defp validate_series(changeset) do
    Enum.reduce(@series, changeset, fn {prefix, next}, changeset ->
      changeset
      |> validate_required([prefix, next])
      |> validate_change(prefix, fn field, value ->
        if QuantumBilling.Settings.DocumentCounter.valid_prefix?(value),
          do: [],
          else: [{field, "must use letters, numbers, -, /, or supported date tokens"}]
      end)
      |> validate_number(next, greater_than: 0)
      |> validate_series_length(prefix, next)
    end)
  end

  defp validate_series_length(changeset, prefix, next) do
    if Keyword.has_key?(changeset.errors, prefix) or Keyword.has_key?(changeset.errors, next) or
         Keyword.has_key?(changeset.errors, :invoice_number_padding) do
      changeset
    else
      # Each token has a fixed expansion width, so this also checks the longest form.
      number =
        QuantumBilling.Settings.DocumentCounter.render_candidate(
          get_field(changeset, prefix),
          ~D[2099-12-31],
          get_field(changeset, next),
          get_field(changeset, :invoice_number_padding)
        )

      if QuantumBilling.Compliance.document_number_valid?(number) do
        changeset
      else
        add_error(
          changeset,
          prefix,
          "makes numbers longer than 16 characters (#{number}); shorten the prefix or padding"
        )
      end
    end
  end

  defp validate_upi_vpa(changeset) do
    case get_field(changeset, :upi_vpa) do
      blank when blank in [nil, ""] ->
        changeset

      vpa ->
        if Regex.match?(~r/^[a-zA-Z0-9.\-_]{2,256}@[a-zA-Z]{2,64}$/, String.trim(vpa)) do
          changeset
        else
          add_error(
            changeset,
            :upi_vpa,
            "must be a UPI ID like yourbusiness@okhdfcbank, not an email address"
          )
        end
    end
  end

  @doc false
  def validate_allowed_ips(changeset) do
    case get_field(changeset, :allowed_ips) do
      blank when blank in [nil, ""] ->
        changeset

      list ->
        invalid =
          list
          |> String.split(",", trim: true)
          |> Enum.map(&String.trim/1)
          |> Enum.reject(&(&1 == ""))
          |> Enum.reject(&valid_ip_entry?/1)

        case invalid do
          [] -> changeset
          bad -> add_error(changeset, :allowed_ips, "not an IP or CIDR: #{Enum.join(bad, ", ")}")
        end
    end
  end

  defp valid_ip_entry?(entry) do
    case String.split(entry, "/") do
      [address] ->
        match?({:ok, _}, :inet.parse_address(to_charlist(address)))

      [address, prefix] ->
        with {:ok, parsed} <- :inet.parse_address(to_charlist(address)),
             {length, ""} <- Integer.parse(prefix) do
          length >= 0 and length <= if(tuple_size(parsed) == 4, do: 32, else: 128)
        else
          _invalid -> false
        end

      _too_many_slashes ->
        false
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  # The QR code gives each field one length byte: at most 255 bytes of UTF-8,
  # which for Arabic is about 127 letters.
  defp validate_qr_bytes(changeset, field) do
    validate_change(changeset, field, fn ^field, value ->
      if byte_size(value) <= 255,
        do: [],
        else: [{field, "is too long for the invoice QR code; shorten it"}]
    end)
  end

  # An Indian PIN is six digits, a Saudi postal code five.
  defp validate_postal_code(changeset) do
    if saudi?(changeset) do
      validate_format(changeset, :pincode, ~r/^\d{5}$/, message: "must be five digits")
    else
      validate_format(changeset, :pincode, ~r/^\d{6}$/, message: "must be six digits")
    end
  end

  defp saudi?(changeset),
    do: get_field(changeset, :tax_regime) == "vat" and get_field(changeset, :vat_country) == "SA"

  # A business still on its tax country's zone moves to the new country's zone
  # with it. A zone the owner picked by hand is kept.
  defp follow_country_timezone(changeset) do
    previous = default_timezone(changeset.data)

    current =
      default_timezone(%{
        tax_regime: get_field(changeset, :tax_regime),
        vat_country: get_field(changeset, :vat_country)
      })

    if current && current != previous && get_field(changeset, :timezone) == previous,
      do: put_change(changeset, :timezone, current),
      else: changeset
  end

  # A VAT business needs its country; its VAT number is optional but must fit it.
  defp validate_vat(changeset) do
    if get_field(changeset, :tax_regime) == "vat" do
      country = get_field(changeset, :vat_country)

      changeset
      |> validate_required([:vat_country], message: "choose the country you charge VAT in")
      |> validate_inclusion(:vat_country, Tax.country_codes())
      |> Tax.validate_tax_number(:vat_number, country)
    else
      changeset
    end
  end

  # Three-decimal currencies (KWD, BHD, OMR) bill under VAT only: GST
  # e-invoices, e-way bills and returns are in rupees and paise.
  defp validate_currency_regime(changeset, field) do
    code = QuantumBilling.Currency.code_from_label(get_field(changeset, :currency))

    cond do
      not QuantumBilling.Currency.vat_only?(code) -> changeset
      get_field(changeset, :tax_regime) == "vat" -> changeset
      field == :currency -> add_error(changeset, :currency, "#{code} needs the VAT tax regime")
      true -> add_error(changeset, :tax_regime, "must be VAT while the business bills in #{code}")
    end
  end

  defp maybe_validate_transporter_id(changeset) do
    case get_field(changeset, :ewb_transporter_id) do
      blank when blank in [nil, ""] -> changeset
      _present -> GST.validate_gstin(changeset, :ewb_transporter_id)
    end
  end

  def gst_rates, do: @gst_rates
  def currencies, do: @currencies

  @doc "The ISO code of the business currency, e.g. `\"INR\"`."
  def currency_code(%__MODULE__{currency: label}),
    do: QuantumBilling.Currency.code_from_label(label)

  def currency_code(_organization), do: QuantumBilling.Currency.default()

  @doc "The business's tax regime, `\"gst\"` or `\"vat\"`."
  def tax_regime(%__MODULE__{tax_regime: "vat"}), do: "vat"
  def tax_regime(_organization), do: "gst"

  def vat?(organization), do: tax_regime(organization) == "vat"

  @doc "Whether invoice totals round to whole units: the setting, else yes for GST and no for VAT."
  def round_to_whole_units?(%__MODULE__{round_to_whole_units: round?}) when is_boolean(round?),
    do: round?

  def round_to_whole_units?(organization), do: not vat?(organization)

  @doc "The tax fields a new invoice snapshots from the business."
  def invoice_tax_snapshot(organization) do
    vat? = vat?(organization)

    %{
      tax_regime: tax_regime(organization),
      prices_include_tax: vat? and organization.prices_include_tax == true,
      round_to_whole_units: round_to_whole_units?(organization),
      company_tax_number: if(vat?, do: organization.vat_number)
    }
  end

  @doc "Whether the business charges Saudi VAT, and so issues ZATCA invoices."
  def saudi_vat?(organization), do: vat?(organization) and organization.vat_country == "SA"

  @doc """
  The Saudi e-invoicing fields a new invoice snapshots from the business: the
  Arabic name and address, and the VAT country. The country is kept only for
  a VAT business.
  """
  def zatca_snapshot(organization) do
    %{
      company_name_ar: organization.company_name_ar,
      company_address_ar: organization.address_ar,
      company_vat_country: if(vat?(organization), do: organization.vat_country)
    }
  end

  @payee @bank ++ ~w(upi_vpa upi_payee_name)a

  @doc "The fields that decide where customers pay: the bank details and the UPI ID."
  def payee_fields, do: @payee

  @doc """
  The payee details a new invoice snapshots from the business, with string
  keys as they come back from the database.
  """
  def payee_snapshot(organization) do
    Map.new(@payee, &{Atom.to_string(&1), Map.get(organization, &1)})
  end

  @doc """
  `organization` with the payee details `invoice` was issued with, so a later
  change in Settings can't change where an invoice already sent asks to be
  paid. An invoice without a snapshot (a quotation) takes the current details.
  """
  def with_payee(%__MODULE__{} = organization, %{payee_snapshot: %{} = snapshot}) do
    Enum.reduce(@payee, organization, fn field, acc ->
      Map.put(acc, field, Map.get(snapshot, Atom.to_string(field)))
    end)
  end

  def with_payee(organization, _invoice), do: organization

  def date_formats, do: @date_formats

  @doc """
  The time zones on offer as `{label, zone}` for a select, India first, then by
  country name.
  """
  def timezones do
    country_zones = Enum.map(@country_timezones, fn {country, zone} -> {zone, country} end)

    (country_zones ++ Map.to_list(@island_timezones))
    |> Enum.map(fn {zone, country} -> {"#{country_label(country)} (#{zone})", zone} end)
    |> Enum.sort_by(fn {label, zone} -> {zone != "Asia/Kolkata", label} end)
  end

  defp country_label("IN"), do: "India"
  defp country_label(code), do: Tax.country_name(code)

  @doc """
  The zone a business starts on for its tax country: `Asia/Kolkata` for GST,
  the country's zone for VAT, nil while a VAT business has no country.
  """
  def default_timezone(%{tax_regime: "vat", vat_country: country}),
    do: Map.get(@country_timezones, country)

  def default_timezone(_organization), do: Map.fetch!(@country_timezones, "IN")
  def languages, do: @languages
  def rows_per_page_options, do: @rows_per_page
end
