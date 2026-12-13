defmodule QuantumBillingWeb.CreditNoteDocument do
  @moduledoc "Print HTML for a credit or debit note, using its saved amounts and billing details."
  use QuantumBillingWeb, :html

  alias QuantumBilling.CreditNotes.CreditNote
  alias QuantumBilling.Currency
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Settings
  alias QuantumBilling.Tax
  alias QuantumBillingWeb.Format

  def html(%CreditNote{} = note, opts \\ []) do
    invoice = note.invoice || %Invoice{}
    organization = Settings.get_organization()
    vat? = note.tax_regime == "vat"
    reverse_charge? = reverse_charge?(note)

    assigns = %{
      note: note,
      currency: invoice.currency || Currency.default(),
      issuer: %{
        name: present(invoice.company_name) || organization.company_name,
        address: present(invoice.company_address) || organization.address,
        tax_number: present(if(vat?, do: invoice.company_tax_number, else: invoice.company_gstin))
      },
      recipient: %{
        name: invoice.client_name,
        address:
          if(Keyword.get(opts, :recipient_address?, false), do: invoice.client_billing_address),
        tax_number: if(vat?, do: invoice.client_tax_number, else: invoice.client_gstin)
      },
      tax_label: if(vat?, do: "VAT No. / TRN", else: "GSTIN"),
      taxes: tax_lines(note, reverse_charge?),
      reverse_charge_legend:
        Tax.reverse_charge_legend(%{tax_regime: note.tax_regime, reverse_charge: reverse_charge?})
    }

    assigns |> document() |> Phoenix.HTML.Safe.to_iodata() |> IO.iodata_to_binary()
  end

  # Only the number the invoice was issued under: today's Settings value may
  # differ, and a note must match the invoice it adjusts. None is printed if
  # the invoice carried none.
  defp present(value) when value in [nil, ""], do: nil
  defp present(value), do: value

  defp reverse_charge?(%CreditNote{tax_snapshot: %{"reverse_charge" => reverse_charge?}})
       when is_boolean(reverse_charge?),
       do: reverse_charge?

  defp reverse_charge?(%CreditNote{tax_regime: "vat", tax_breakdown: [_ | _] = rows}) do
    Enum.all?(rows, &match?(%{"category" => "reverse_charge"}, &1))
  end

  # Older GST notes only record a separately payable amount. Its presence is
  # evidence of reverse charge; the current invoice cannot certify old values.
  defp reverse_charge?(%CreditNote{rc_tax_amount: amount}), do: is_integer(amount) and amount > 0

  defp tax_lines(%CreditNote{tax_regime: "vat"} = note, reverse_charge?) do
    lines =
      case note.tax_breakdown do
        [_ | _] = rows -> Enum.map(rows, &{"VAT " <> Tax.breakdown_label(&1), &1["tax"]})
        _no_breakdown -> [{"VAT", note.tax_total}]
      end

    if reverse_charge? do
      Enum.reject(lines, fn {_label, amount} -> amount in [nil, 0] end)
    else
      lines
    end
  end

  defp tax_lines(note, true), do: [{"GST payable by recipient", note.rc_tax_amount}]

  defp tax_lines(note, false) do
    snapshot = note.tax_snapshot || %{}

    heads =
      [
        {"CGST", snapshot["cgst"]},
        {"SGST", snapshot["sgst"]},
        {"IGST", snapshot["igst"]},
        {"Cess", snapshot["cess"]}
      ]
      |> Enum.filter(fn {_label, amount} -> is_integer(amount) and amount > 0 end)

    total = note.tax_total || 0

    case heads do
      [] -> [{"GST", total}]
      _heads -> allocate_tax(heads, total)
    end
  end

  # GST notes store the total. Apportion it by the original invoice's tax
  # heads, rounding cumulative amounts so the printed lines sum to the note.
  defp allocate_tax(heads, total) do
    original_tax = Enum.sum(Enum.map(heads, &elem(&1, 1)))
    half = div(original_tax, 2)
    rounding = if total < 0, do: -half, else: half

    {lines, _totals} =
      Enum.map_reduce(heads, {0, 0}, fn {label, amount}, {original_so_far, note_so_far} ->
        cumulative = original_so_far + amount
        allocated = div(cumulative * total + rounding, original_tax)
        {{label, allocated - note_so_far}, {cumulative, allocated}}
      end)

    lines
  end

  defp document(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta
          http-equiv="Content-Security-Policy"
          content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'"
        />
        <title>{@note.note_type} Note {@note.note_number}</title>
        <style>
          @page { size: A4; margin: 16mm; }
          body { font: 12pt system-ui, sans-serif; color: #171717; }
          h1 { margin: 0 0 1rem; font-size: 22pt; }
          h2 { margin: 0 0 .35rem; font-size: 12pt; }
          .parties { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 1rem; }
          .party { padding: .65rem; border: 1px solid #bbb; overflow-wrap: anywhere; }
          .party p { margin: .2rem 0; white-space: pre-wrap; }
          dl { display: grid; grid-template-columns: max-content 1fr; gap: .35rem 1rem; }
          dd { margin: 0; overflow-wrap: anywhere; }
          .reason { white-space: pre-wrap; }
          table { width: 100%; border-collapse: collapse; margin-top: 1.5rem; }
          th, td { padding: .55rem 0; border-top: 1px solid #bbb; }
          th { text-align: left; }
          td { text-align: right; }
        </style>
      </head>
      <body>
        <h1>{@note.note_type} Note {@note.note_number}</h1>
        <div class="parties">
          <.party title="Supplier" party={@issuer} tax_label={@tax_label} />
          <.party
            :if={@recipient.name not in [nil, ""]}
            title="Recipient"
            party={@recipient}
            tax_label={@tax_label}
          />
        </div>
        <dl>
          <dt>Note date</dt>
          <dd>{Format.format_date(@note.note_date)}</dd>
          <dt>Status</dt>
          <dd>{@note.status}</dd>
          <dt :if={@note.invoice}>Original invoice</dt>
          <dd :if={@note.invoice}>
            {@note.invoice.invoice_number} · {Format.format_date(@note.invoice.invoice_date)}
          </dd>
          <dt :if={@note.reason not in [nil, ""]}>Reason</dt>
          <dd :if={@note.reason not in [nil, ""]} class="reason">{@note.reason}</dd>
          <dt>Currency</dt>
          <dd>{@currency}</dd>
        </dl>

        <p :if={@reverse_charge_legend}>{@reverse_charge_legend}</p>
        <table aria-label="Note amounts">
          <tbody>
            <tr>
              <th scope="row">Subtotal</th>
              <td>{Format.money(@note.subtotal, @currency, decimals: 2)}</td>
            </tr>
            <tr :for={{label, amount} <- @taxes}>
              <th scope="row">{label}</th>
              <td>{Format.money(amount, @currency, decimals: 2)}</td>
            </tr>
            <tr>
              <th scope="row">Total</th>
              <td><strong>{Format.money(@note.grand_total, @currency, decimals: 2)}</strong></td>
            </tr>
          </tbody>
        </table>
      </body>
    </html>
    """
  end

  defp party(assigns) do
    ~H"""
    <section class="party">
      <h2>{@title}</h2>
      <p :if={@party.name not in [nil, ""]}><strong>{@party.name}</strong></p>
      <p :if={@party.address not in [nil, ""]}>{@party.address}</p>
      <p :if={@party.tax_number not in [nil, ""]}>{@tax_label} {@party.tax_number}</p>
    </section>
    """
  end
end
