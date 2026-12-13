defmodule QuantumBillingWeb.API.CreditNotePDFTest do
  use QuantumBillingWeb.ConnCase, async: false

  import QuantumBilling.ApiFixtures

  alias QuantumBilling.{Businesses, CreditNotes, Repo}
  alias QuantumBillingWeb.CreditNoteDocument
  alias QuantumBillingWeb.InvoiceDoc.PDF

  test "downloads a note created through the API using a read-only key" do
    {writer, _} = api_key_fixture(["credit_notes:write"])
    {reader, _} = api_key_fixture(["credit_notes:read"])

    invoice =
      invoice_with_client(%{
        company_name: "Northwind Supplies",
        company_address: "10 Market Road, Mumbai",
        company_gstin: "27AAACA1234A1Z5",
        client_name: "Contoso Traders",
        client_billing_address: "21 Station Road, Pune",
        client_gstin: "27AAAAA0000A1Z5",
        client_email: "billing@contoso.example",
        cgst_amount: 9_000,
        sgst_amount: 9_000
      })

    created =
      writer
      |> api_conn()
      |> api_post(~p"/api/v1/invoices/#{invoice.id}/credit-notes", %{
        "type" => "credit",
        "reason" => "Returned stock",
        "grand_total" => 500
      })
      |> json_response(201)

    note = CreditNotes.get_listed_credit_note(created["data"]["id"])
    assert note.reason == "Returned stock"

    html = CreditNoteDocument.html(note)
    assert html =~ "Northwind Supplies"
    assert html =~ "10 Market Road, Mumbai"
    assert html =~ "GSTIN 27AAACA1234A1Z5"
    assert html =~ "Contoso Traders"
    assert html =~ "GSTIN 27AAAAA0000A1Z5"
    assert html =~ ~r{CGST</th>\s*<td>₹0\.38</td>}
    assert html =~ ~r{SGST</th>\s*<td>₹0\.38</td>}
    refute html =~ "21 Station Road, Pune"
    refute html =~ note.invoice.client_email
    assert CreditNoteDocument.html(note, recipient_address?: true) =~ "21 Station Road, Pune"

    conn = download(reader, note.id)

    if PDF.executable() do
      assert <<"%PDF-", _rest::binary>> = response(conn, 200)
      assert response_content_type(conn, :pdf) == "application/pdf"

      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "attachment"
      assert disposition =~ note.note_number <> ".pdf"
    else
      assert json_response(conn, 503)["error"]["code"] == "pdf_unavailable"
    end

    assert CreditNotes.get_listed_credit_note(note.id) == note
    assert Repo.reload!(invoice) == note.invoice

    invoice
    |> Ecto.Changeset.change(reverse_charge: true, cgst_amount: 0, sgst_amount: 0)
    |> Repo.update!()

    after_edit = note.id |> CreditNotes.get_listed_credit_note() |> CreditNoteDocument.html()
    assert after_edit =~ ~r{CGST</th>\s*<td>₹0\.38</td>}
    refute after_edit =~ "Tax payable on reverse charge basis"
  end

  # A note must match the invoice it adjusts, so today's Settings GSTIN is not borrowed.
  test "prints only the GSTIN the invoice was issued under" do
    {:ok, _} =
      QuantumBilling.Settings.update_section(
        QuantumBilling.Settings.ensure_organization(),
        %{
          "company_name" => "Quantum Billing Tech",
          "gstin" => "27AABCQ9999Q1Z5",
          "pan" => "AABCQ9999Q",
          "state" => "Maharashtra (27)",
          "address" => "Unit 401, Tech Park"
        },
        :general
      )

    invoice = invoice_with_client(%{company_gstin: nil, client_name: "Contoso Traders"})
    {:ok, note} = CreditNotes.create_credit_note_for_invoice(invoice, %{"grand_total" => "100"})

    html = note.id |> CreditNotes.get_listed_credit_note() |> CreditNoteDocument.html()
    refute html =~ "27AABCQ9999Q1Z5"
  end

  test "formats a debit note with its invoice reference and all three currency places" do
    invoice =
      invoice_with_client(%{
        currency: "KWD",
        tax_regime: "vat",
        invoice_number: "INV-1042",
        company_tax_number: "VAT-SELLER-01",
        client_tax_number: "VAT-BUYER-02",
        vat_amount: 18_000,
        tax_breakdown: [
          %{
            "name" => "Standard",
            "category" => "standard",
            "rate_bp" => 1_800,
            "taxable" => 100_000,
            "tax" => 18_000
          }
        ]
      })

    {:ok, note} =
      CreditNotes.create_credit_note_for_invoice(invoice, %{
        "note_type" => "Debit",
        "reason" => "Additional service & materials",
        "grand_total" => "1.234"
      })

    html = note.id |> CreditNotes.get_listed_credit_note() |> CreditNoteDocument.html()
    assert html =~ "Debit Note"
    assert html =~ "INV-1042"
    assert html =~ "01 Mar 2026"
    assert html =~ "Additional service &amp; materials"
    assert html =~ "KWD 1.234"
    assert html =~ "VAT No. / TRN VAT-SELLER-01"
    assert html =~ "VAT No. / TRN VAT-BUYER-02"
    assert html =~ "VAT Standard (18%)"
  end

  test "shows the saved reverse-charge amount separately from the note total" do
    invoice =
      invoice_with_client(%{reverse_charge: true, rc_igst_amount: 18_000, grand_total: 100_000})

    {:ok, note} =
      CreditNotes.create_credit_note_for_invoice(invoice, %{"grand_total" => "100.00"})

    assert note.tax_total == 0
    assert note.rc_tax_amount == 1_800
    invoice |> Ecto.Changeset.change(reverse_charge: false, rc_igst_amount: 0) |> Repo.update!()

    html = note.id |> CreditNotes.get_listed_credit_note() |> CreditNoteDocument.html()
    assert html =~ "GST payable by recipient"
    assert html =~ "₹18.00"
    assert html =~ "₹100.00"
    assert html =~ "Tax payable on reverse charge basis: Yes"
  end

  test "legacy VAT notes use their saved reverse-charge category" do
    invoice =
      invoice_with_client(%{
        tax_regime: "vat",
        reverse_charge: true,
        taxable_value: 10_000,
        grand_total: 10_000,
        tax_breakdown: [
          %{
            "name" => "Reverse charge",
            "category" => "reverse_charge",
            "rate_bp" => 0,
            "taxable" => 10_000,
            "tax" => 0
          }
        ]
      })

    {:ok, note} = CreditNotes.create_credit_note_for_invoice(invoice, %{"grand_total" => "5.00"})

    assert {:ok, taxed_note} =
             CreditNotes.create_credit_note_for_invoice(invoice, %{
               "subtotal" => "9.00",
               "tax_total" => "1.00",
               "grand_total" => "10.00"
             })

    for legacy_note <- [note, taxed_note] do
      legacy_note |> Ecto.Changeset.change(tax_snapshot: nil) |> Repo.update!()
    end

    invoice |> Ecto.Changeset.change(reverse_charge: false) |> Repo.update!()
    html = note.id |> CreditNotes.get_listed_credit_note() |> CreditNoteDocument.html()

    taxed_html =
      taxed_note.id |> CreditNotes.get_listed_credit_note() |> CreditNoteDocument.html()

    assert html =~ "Reverse charge: the customer is to account for the VAT."
    refute html =~ "VAT Reverse charge"
    assert taxed_html =~ "Reverse charge: the customer is to account for the VAT."
    assert taxed_html =~ "VAT Reverse charge"
    assert taxed_html =~ "₹1.00"
  end

  test "backup preview and restore validate stored note tax snapshots" do
    alias QuantumBilling.Backup

    {:ok, note} =
      CreditNotes.create_credit_note_for_invoice(invoice_with_client(), %{"grand_total" => "5.00"})

    backup = Backup.export_json() |> Jason.decode!()
    assert {:ok, _} = Backup.preview_json(Jason.encode!(backup))

    for snapshot <- [%{"reverse_charge" => "false"}, %{"reverse_charge" => false, "igst" => 1.5}] do
      invalid = put_in(backup, ["credit_notes", Access.at(0), "tax_snapshot"], snapshot)

      assert {:error, {:invalid_backup, diagnostics}} =
               Backup.preview_json(Jason.encode!(invalid))

      assert "credit_notes[1].tax_snapshot: invalid type" in diagnostics

      assert {:error, "credit_notes[1].tax_snapshot: invalid type"} =
               Backup.restore_json(Jason.encode!(invalid))
    end

    legacy = put_in(backup, ["credit_notes", Access.at(0), "tax_snapshot"], nil)
    assert {:ok, _} = Backup.preview_json(Jason.encode!(legacy))
    assert CreditNotes.get_listed_credit_note(note.id).tax_snapshot == note.tax_snapshot
  end

  test "uses the same access and visibility as JSON detail" do
    {writer, _} = api_key_fixture(["credit_notes:write"])
    {reader, _} = api_key_fixture(["credit_notes:read"])
    invoice = invoice_with_client()
    {:ok, note} = CreditNotes.create_credit_note_for_invoice(invoice, %{"grand_total" => "5.00"})
    owner = QuantumBilling.AccountsFixtures.owner_fixture()
    {:ok, other} = Businesses.create(owner, %{"name" => "Another Business"})
    {other_reader, _} = api_key_fixture(["credit_notes:read"], %{business: other, owner: owner})

    assert json_response(download(writer, note.id), 403)["error"]["code"] == "insufficient_scope"
    assert json_response(download(other_reader, note.id), 404)["error"]["code"] == "not_found"

    Repo.put_business(Businesses.default!())
    Repo.update!(Ecto.Changeset.change(invoice, deleted_at: DateTime.utc_now(:second)))

    assert json_response(download(reader, note.id), 404)["error"]["code"] == "not_found"
    assert json_response(download(reader, "missing"), 404)["error"]["code"] == "not_found"
  end

  @tag :tmp_dir
  test "reports an unavailable or unlaunchable renderer as JSON", %{tmp_dir: tmp_dir} do
    previous = System.get_env("PDF_CHROME_PATH")

    on_exit(fn ->
      if previous,
        do: System.put_env("PDF_CHROME_PATH", previous),
        else: System.delete_env("PDF_CHROME_PATH")
    end)

    {reader, _} = api_key_fixture(["credit_notes:read"])

    {:ok, note} =
      CreditNotes.create_credit_note_for_invoice(invoice_with_client(), %{"grand_total" => "5.00"})

    renderer = Path.join(tmp_dir, "chromium")
    System.put_env("PDF_CHROME_PATH", renderer)
    assert json_response(download(reader, note.id), 503)["error"]["code"] == "pdf_unavailable"

    File.write!(renderer, "not an executable")
    assert json_response(download(reader, note.id), 503)["error"]["code"] == "pdf_unavailable"
  end

  defp invoice_with_client(attrs \\ %{}) do
    invoice_fixture(Map.put(attrs, :client_id, client_fixture().id))
  end

  defp download(key, note_id) do
    key
    |> api_conn()
    |> put_req_header("accept", "application/pdf")
    |> get(~p"/api/v1/credit-notes/#{note_id}/pdf")
  end
end
