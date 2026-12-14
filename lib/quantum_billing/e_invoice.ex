defmodule QuantumBilling.EInvoice do
  @moduledoc """
  The GST e-invoice (INV-01) data export, as a file.

  This is the invoice's data in the e-invoice schema, not a registered
  e-invoice: no `Irn`, `AckNo` or `SignedQRCode` is emitted and the invoice
  status is not changed. `validate/2` returns every problem at once. GSTINs are
  checked by format only, so passing doesn't guarantee the IRP accepts it.
  """

  alias QuantumBilling.EInvoice.Payload
  alias QuantumBilling.GST
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Money
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.Organization
  alias QuantumBilling.Tax

  @doc """
  The XML for `invoice`, or every reason it cannot be produced.
  """
  @spec xml_for(Invoice.t()) :: {:ok, binary()} | {:error, [String.t()]}
  def xml_for(%Invoice{} = invoice) do
    organization = Settings.get_organization()

    case validate(invoice, organization) do
      :ok ->
        xml =
          invoice
          |> Payload.build(organization)
          |> Saxy.encode!(version: "1.0", encoding: :utf8)

        {:ok, xml <> "\n"}

      {:error, problems} ->
        {:error, problems}
    end
  end

  @doc """
  Converts the invoice into the official NIC JSON payload format for the IRP API.
  """
  def to_json(%Invoice{} = invoice) do
    organization = Settings.get_organization()
    sup_typ = supply_type(invoice)
    export? = sup_typ in ["EXPWP", "EXPWOP"]

    buyer_details =
      if export? do
        %{
          "Gstin" => "URP",
          "LglName" => invoice.client_name,
          "Pos" => "96",
          "Addr1" => invoice.client_billing_address,
          "Loc" => invoice.client_city,
          "Pin" => 999_999,
          "Stcd" => "96"
        }
      else
        %{
          "Gstin" => invoice.client_gstin,
          "LglName" => invoice.client_name,
          "Pos" => GST.state_code(invoice.place_of_supply),
          "Addr1" => invoice.client_billing_address,
          "Loc" => invoice.client_city,
          "Pin" => invoice.client_pincode,
          "Stcd" => GST.state_code(invoice.client_state || invoice.place_of_supply)
        }
      end

    payload = %{
      "Version" => "1.1",
      "TranDetails" => %{
        "TaxSch" => "GST",
        "SupTyp" => sup_typ,
        "RegRev" => if(Invoice.gst_reverse_charge?(invoice), do: "Y", else: "N")
      },
      "DocDetails" => %{
        "Typ" => "INV",
        "No" => invoice.invoice_number,
        "Dt" => to_string(invoice.invoice_date)
      },
      "SellerDetails" => %{
        "Gstin" => organization.gstin,
        "LglName" => organization.company_name,
        "Addr1" => organization.address,
        "Loc" => organization.city,
        "Pin" => organization.pincode,
        "Stcd" => GST.state_code(organization.state)
      },
      "BuyerDetails" => buyer_details,
      "ItemList" =>
        Enum.map(invoice.items || [], fn item ->
          %{
            "SlNo" => to_string(item.position || 1),
            "PrdDesc" => item.description,
            "HsnCd" => item.hsn_sac,
            "Qty" => quantity(item.quantity),
            "Unit" => item.unit,
            "UnitPrice" => rupees(item.rate),
            "TotAmt" => rupees(item.amount),
            "GstRt" => item.tax_rate,
            "TotItemVal" => rupees(item.amount)
          }
        end),
      "ValDetails" => %{
        # On a reverse-charge invoice the tax is reported though not charged:
        # the charged columns are 0 and the recipient's tax is in rc_*.
        "AssVal" => rupees(invoice.taxable_value),
        "CgstVal" => rupees(Payload.reported_tax(invoice, :cgst)),
        "SgstVal" => rupees(Payload.reported_tax(invoice, :sgst)),
        "IgstVal" => rupees(Payload.reported_tax(invoice, :igst)),
        "CesVal" => rupees(Payload.reported_tax(invoice, :cess)),
        "RndOffAmt" => rupees(invoice.round_off),
        "TotInvVal" => rupees(invoice.grand_total)
      }
    }

    if export? do
      Map.put(payload, "ExpDetails", %{
        "ForCur" => invoice.currency || "INR",
        "RefClm" => if(sup_typ == "EXPWP", do: "Y", else: "N")
      })
    else
      payload
    end
  end

  defp supply_type(%Invoice{export_type: "EXPORT_WITH_PAY"}), do: "EXPWP"
  defp supply_type(%Invoice{export_type: "EXPORT_WITHOUT_PAY"}), do: "EXPWOP"
  defp supply_type(%Invoice{invoice_type: "Export Invoice"}), do: "EXPWOP"

  defp supply_type(%Invoice{client_gstin: gstin}) do
    if present?(gstin), do: "B2B", else: "B2C"
  end

  @doc """
  The GSTIN a live IRN request is made under: the one saved on the invoice.

  Refused when the invoice was issued without a valid GSTIN, or under one that
  no longer matches Settings, which the payload sends as the seller. There is
  no fallback: registering under any other GSTIN would file the supply for
  someone else.
  """
  @spec registration_gstin(Invoice.t(), Organization.t()) ::
          {:ok, String.t()} | {:error, String.t()}
  def registration_gstin(%Invoice{company_gstin: gstin}, %Organization{} = organization) do
    cond do
      not GST.valid_gstin?(gstin) ->
        {:error,
         "This invoice was issued without your GSTIN, so it can't be registered with the IRP. " <>
           "Add your GSTIN in Settings → General, then issue a new invoice."}

      gstin != organization.gstin ->
        {:error,
         "This invoice was issued under GSTIN #{gstin}, but your GSTIN in Settings is now " <>
           "#{organization.gstin || "blank"}. The IRP needs them to match."}

      true ->
        {:ok, gstin}
    end
  end

  @doc "Whether the buyer is registered for domestic e-invoicing."
  def eligible?(%Invoice{} = invoice), do: present?(invoice.client_gstin)

  @doc """
  Why an invoice that is not `eligible?/1` gets no IRN. A domestic B2C supply
  needs none; an export does, but export e-invoicing is not supported yet.
  """
  def not_applicable_message(%Invoice{} = invoice) do
    if export?(invoice),
      do: "E-invoicing for exports is not supported yet.",
      else: "E-invoicing is not applicable to domestic B2C supplies."
  end

  # The form marks an export by its type; the API can also set export_type.
  defp export?(%Invoice{invoice_type: "Export Invoice"}), do: true
  defp export?(%Invoice{export_type: type}), do: present?(type) and type != "DOMESTIC"

  # The IRP takes rupees and quantities as JSON numbers; amounts are stored in paise.
  defp rupees(nil), do: 0
  defp rupees(paise) when is_integer(paise), do: paise / 100

  defp quantity(quantity) do
    case Money.quantity(quantity) do
      nil -> 0
      decimal -> Decimal.to_float(decimal)
    end
  end

  @doc """
  Everything that would stop this invoice being submitted, in one list.
  """
  @spec validate(Invoice.t(), Organization.t()) :: :ok | {:error, [String.t()]}
  def validate(%Invoice{tax_regime: "vat"}, _organization),
    do: {:error, [Tax.gst_only_message(:e_invoice)]}

  def validate(%Invoice{} = invoice, %Organization{} = organization) do
    if Organization.vat?(organization),
      do: {:error, [Tax.gst_only_message(:e_invoice)]},
      else: gst_problems(invoice, organization)
  end

  defp gst_problems(invoice, organization) do
    problems =
      [
        status(invoice),
        unless(eligible?(invoice), do: not_applicable_message(invoice)),
        document_type(invoice),
        seller(organization),
        buyer(invoice),
        place_of_supply(invoice),
        items(invoice),
        line_tax(invoice)
      ]
      |> List.flatten()
      |> Enum.reject(&is_nil/1)

    if problems == [], do: :ok, else: {:error, problems}
  end

  defp status(%Invoice{status: "Cancelled"}) do
    "This invoice is cancelled, so there is nothing to report."
  end

  defp status(_invoice), do: nil

  # Not coerced to INV: calling either a tax invoice would misstate it.
  defp document_type(%Invoice{invoice_type: type}) do
    if Payload.type_code(type) do
      nil
    else
      "A #{type} cannot be reported as an e-invoice — only " <>
        Enum.join(Payload.exportable_types(), ", ") <> " can."
    end
  end

  defp seller(%Organization{} = organization) do
    [
      unless(GST.valid_gstin?(organization.gstin),
        do: "Your GSTIN is missing or invalid. Add it in Settings → General."
      ),
      unless(present?(organization.company_name), do: "Your company name is missing."),
      unless(present?(organization.address), do: "Your address is missing."),
      unless(present?(organization.city),
        do: "Your city is missing. Add it in Settings → General."
      ),
      unless(pincode?(organization.pincode),
        do: "Your six-digit PIN code is missing. Add it in Settings → General."
      ),
      unless(GST.state_code(organization.state), do: "Your state is missing.")
    ]
  end

  # GSTIN checked only when present; B2C buyers have none.
  defp buyer(%Invoice{} = invoice) do
    [
      unless(present?(invoice.client_name), do: "The client's name is missing."),
      if(present?(invoice.client_gstin) and not GST.valid_gstin?(invoice.client_gstin),
        do: "The client's GSTIN is not valid."
      ),
      unless(present?(invoice.client_billing_address), do: "The client's address is missing."),
      unless(present?(invoice.client_city),
        do: "The client's city is missing. Add it to the client and re-save the invoice."
      ),
      unless(pincode?(invoice.client_pincode),
        do:
          "The client's six-digit PIN code is missing. Add it to the client and re-save the invoice."
      )
    ]
  end

  defp place_of_supply(%Invoice{place_of_supply: place}) do
    unless GST.state_code(place) do
      "The place of supply is missing or is not a recognised state."
    end
  end

  # Must come before the is_list clause, which [] also matches.
  defp items(%Invoice{items: []}), do: "This invoice has no line items."

  defp items(%Invoice{items: items}) when is_list(items) do
    missing =
      items
      |> Enum.with_index(1)
      |> Enum.reject(fn {item, _index} -> present?(item.hsn_sac) end)
      |> Enum.map(fn {_item, index} -> index end)

    case missing do
      [] ->
        nil

      lines ->
        "Every line needs an HSN or SAC code; #{numbered(lines)} " <>
          "#{if length(lines) == 1, do: "has", else: "have"} none. " <>
          "The HSN Finder can look them up."
    end
  end

  defp items(_invoice), do: "This invoice has no line items."

  # The lines must add up to the invoice. A rounding paisa a line is settled
  # on the last line; a bigger gap is not rounding, so it is reported, not hidden.
  defp line_tax(%Invoice{items: [_ | _]} = invoice) do
    lines = Tax.GST.invoice_line_heads(invoice, Invoice.intra_state?(invoice))

    if Tax.GST.sum_heads(lines) != Tax.GST.stored_heads(invoice) do
      "The tax on this invoice's lines does not add up to the CGST, SGST and IGST " <>
        "it records. Edit the invoice and check its lines."
    end
  end

  defp line_tax(_invoice), do: nil

  defp numbered([one]), do: "line #{one}"
  defp numbered(lines), do: "lines " <> Enum.map_join(lines, ", ", &to_string/1)

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(_value), do: false

  defp pincode?(value) when is_binary(value), do: Regex.match?(~r/^\d{6}$/, value)
  defp pincode?(_value), do: false
end
