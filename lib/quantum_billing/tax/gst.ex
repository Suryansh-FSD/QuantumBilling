defmodule QuantumBilling.Tax.GST do
  @moduledoc """
  India GST totals: CGST and SGST within the company's state, IGST otherwise.
  Each line carries a whole-percent slab (`InvoiceItem.tax_rate`).
  """

  alias QuantumBilling.Invoices.InvoiceItem
  alias QuantumBilling.Money

  @doc """
  A line's `{cgst, sgst, igst}`. Within the state CGST and SGST are each
  worked out at half the rate and rounded on their own, so they are always
  equal; otherwise the whole tax is IGST.
  """
  def line_heads(item, true) do
    half = Money.tax_bp(InvoiceItem.amount(item), (item.tax_rate || 0) * 50)
    {half, half, 0}
  end

  def line_heads(item, false), do: {0, 0, InvoiceItem.tax(item)}

  @doc """
  Each line's `{cgst, sgst, igst}` on a saved invoice, settled to the tax the
  invoice stores: what it charged, plus under reverse charge what the
  recipient pays. The e-invoice and GSTR-1 both report these, so their lines
  add up to what was issued.

  An invoice saved before each half was rounded on its own halved its total
  tax instead, so a head can differ from its lines by up to a paisa a line;
  the last line takes that. A bigger gap is not rounding: that head is left
  as its lines work out, so the mismatch shows rather than being hidden on
  one line.
  """
  def invoice_line_heads(invoice, intra_state?) do
    heads = Enum.map(invoice.items, &line_heads(&1, intra_state?))
    {cgst, sgst, igst} = sum_heads(heads)
    {stored_cgst, stored_sgst, stored_igst} = stored_heads(invoice)
    tolerance = length(heads)

    settle = fn diff -> if abs(diff) <= tolerance, do: diff, else: 0 end
    dc = settle.(stored_cgst - cgst)
    ds = settle.(stored_sgst - sgst)
    di = settle.(stored_igst - igst)

    if heads == [],
      do: [],
      else: List.update_at(heads, -1, fn {c, s, i} -> {c + dc, s + ds, i + di} end)
  end

  @doc "The `{cgst, sgst, igst}` an invoice stores, reverse-charge tax included."
  def stored_heads(invoice) do
    {(invoice.cgst_amount || 0) + (invoice.rc_cgst_amount || 0),
     (invoice.sgst_amount || 0) + (invoice.rc_sgst_amount || 0),
     (invoice.igst_amount || 0) + (invoice.rc_igst_amount || 0)}
  end

  @doc "Adds up a list of `{cgst, sgst, igst}`."
  def sum_heads(heads) do
    Enum.reduce(heads, {0, 0, 0}, fn {c, s, i}, {ac, as, ai} -> {ac + c, as + s, ai + i} end)
  end

  @doc "The totals for `items`; `intra_state?` picks CGST/SGST or IGST."
  def totals(items, intra_state?) do
    items = Enum.reject(items, &is_nil/1)

    taxable_value = Enum.reduce(items, 0, &(InvoiceItem.amount(&1) + &2))

    total_quantity =
      Enum.reduce(items, Decimal.new(0), &Decimal.add(Money.quantity(&1.quantity) || 0, &2))

    {cgst, sgst, igst} = items |> Enum.map(&line_heads(&1, intra_state?)) |> sum_heads()

    # No cess rate is entered yet, so this is always zero.
    cess = 0

    # The total is billed in whole rupees; the difference is printed, not lost.
    {grand_total, round_off} = Money.round_to_rupee(taxable_value + cgst + sgst + igst + cess)

    %{
      total_items: length(items),
      total_quantity: total_quantity,
      taxable_value: taxable_value,
      cgst_amount: cgst,
      sgst_amount: sgst,
      igst_amount: igst,
      cess_amount: cess,
      round_off: round_off,
      grand_total: grand_total
    }
  end
end
