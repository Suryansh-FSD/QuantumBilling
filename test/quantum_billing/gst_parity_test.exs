defmodule QuantumBilling.GSTParityTest do
  use ExUnit.Case, async: true

  alias QuantumBilling.Tax.GST

  test "odd paisa intra-state tax has equal heads and preserves the total" do
    totals = GST.totals([%{quantity: 1, rate: 55_561, tax_rate: 18}], true)

    assert totals.cgst_amount == totals.sgst_amount
    assert totals.grand_total == 65_600

    assert totals.taxable_value + totals.cgst_amount + totals.sgst_amount + totals.round_off ==
             totals.grand_total
  end

  test "inter-state tax stays in IGST" do
    totals = GST.totals([%{quantity: 1, rate: 55_561, tax_rate: 18}], false)

    assert totals.cgst_amount == 0
    assert totals.sgst_amount == 0
    assert totals.igst_amount == 10_001
  end

  test "unrounded and reverse-charge totals use the same line tax" do
    items = [%{quantity: 1, rate: 55_561, tax_rate: 18}]
    totals = QuantumBilling.Tax.totals(items, %{round_to_whole_units: false, intra_state?: true})
    assert totals.grand_total == 65_561
    assert totals.round_off == 0
    rc = QuantumBilling.Tax.totals(items, %{reverse_charge: true, intra_state?: true})
    assert rc.rc_cgst_amount == 5_000
    assert rc.rc_sgst_amount == 5_000
  end

  test "historical invoice line allocations preserve unequal stored heads" do
    invoice = %QuantumBilling.Invoices.Invoice{
      items: [%QuantumBilling.Invoices.InvoiceItem{quantity: 1, rate: 55_561, tax_rate: 18}],
      cgst_amount: 5_000,
      sgst_amount: 5_001
    }

    assert GST.invoice_line_heads(invoice, true) == [{5_000, 5_001, 0}]
  end

  # Three lines of 555.61 at 18%. Each half is 50.00 now; before, the invoice
  # halved its total tax of 300.03 into 150.01 and 150.02.
  defp three_lines(cgst, sgst) do
    item = %QuantumBilling.Invoices.InvoiceItem{quantity: 1, rate: 55_561, tax_rate: 18}

    %QuantumBilling.Invoices.Invoice{
      items: [item, item, item],
      cgst_amount: cgst,
      sgst_amount: sgst
    }
  end

  test "an older invoice's rounding paise go on its last line" do
    assert GST.invoice_line_heads(three_lines(15_001, 15_002), true) ==
             [{5_000, 5_000, 0}, {5_000, 5_000, 0}, {5_001, 5_002, 0}]
  end

  test "a paisa a line is rounding; one more is not" do
    assert [_, _, {5_003, 5_000, 0}] = GST.invoice_line_heads(three_lines(15_003, 15_000), true)
    assert [_, _, {5_000, 5_000, 0}] = GST.invoice_line_heads(three_lines(15_004, 15_000), true)
  end

  # Settling this on the last line would make its CGST -100.00.
  test "a bigger gap is left where it shows, not moved onto the last line" do
    heads = GST.invoice_line_heads(three_lines(0, 15_000), true)

    assert heads == [{5_000, 5_000, 0}, {5_000, 5_000, 0}, {5_000, 5_000, 0}]
    assert GST.sum_heads(heads) != GST.stored_heads(three_lines(0, 15_000))
  end
end
