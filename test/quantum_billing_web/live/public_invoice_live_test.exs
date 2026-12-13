defmodule QuantumBillingWeb.PublicInvoiceLiveTest do
  use QuantumBillingWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Repo

  test "renders public invoice portal using valid token", %{conn: conn} do
    invoice = %Invoice{
      id: 501,
      invoice_number: "INV-9910",
      invoice_date: ~D[2026-03-01],
      place_of_supply: "Maharashtra",
      company_state: "Maharashtra",
      client_name: "Zeta Logistics",
      public_token: "tok_test_public_9910",
      grand_total: 75000,
      status: "Draft"
    }

    invoice = Repo.insert!(invoice)

    {:ok, view, html} = live(conn, ~p"/pay/#{invoice.public_token}")
    assert html =~ "INV-9910"
    assert html =~ "Zeta Logistics"
    assert html =~ "Issued on 01 Mar 2026"
    assert html =~ "Pay Now via UPI / Card"

    # Clicking pay_now triggers redirect or payment link creation
    assert render_click(view, "pay_now")
  end

  test "public invoice page sends noindex header and meta tag", %{conn: conn} do
    invoice =
      Repo.insert!(%Invoice{
        invoice_number: "INV-NOINDEX",
        invoice_date: ~D[2026-03-01],
        place_of_supply: "Maharashtra",
        company_state: "Maharashtra",
        client_name: "Private Customer",
        public_token: "tok_noindex_page",
        grand_total: 10000
      })

    conn = get(conn, ~p"/pay/#{invoice.public_token}")

    assert conn.status == 200
    assert get_resp_header(conn, "x-robots-tag") == ["noindex, nofollow"]
    assert html_response(conn, 200) =~ ~s(name="robots" content="noindex, nofollow")
  end

  test "robots.txt disallows public invoice routes" do
    robots = File.read!(Path.expand("../../../priv/static/robots.txt", __DIR__))

    assert robots =~ "Disallow: /p/"
    assert robots =~ "Disallow: /pay/"
  end

  test "the customer's document download does not require a login", %{conn: conn} do
    invoice =
      Repo.insert!(%Invoice{
        invoice_number: "INV-9911",
        invoice_date: ~D[2026-03-01],
        place_of_supply: "Maharashtra",
        company_state: "Maharashtra",
        client_name: "Zeta Logistics",
        public_token: "inv_public_download_9911",
        taxable_value: 10_000,
        cgst_amount: 900,
        sgst_amount: 900,
        grand_total: 11_800
      })

    # The public PDF route, not the authenticated `/invoices/:id/pdf`.
    conn = get(conn, ~p"/pay/#{invoice.public_token}/pdf")

    assert conn.status == 200
    assert get_resp_header(conn, "x-robots-tag") == ["noindex, nofollow"]
    refute redirected_to?(conn)

    case QuantumBillingWeb.InvoiceDoc.PDF.executable() do
      nil ->
        # Falls back to the print-styled page the customer's browser can save.
        assert response_content_type(conn, :html)
        assert response(conn, 200) =~ "INV-9911"

      _binary ->
        assert [disposition] = get_resp_header(conn, "content-disposition")
        assert disposition =~ "INV-9911.pdf"
        assert <<"%PDF-", _rest::binary>> = response(conn, 200)
    end
  end

  test "an unknown token is a 404 rather than an invoice", %{conn: conn} do
    conn = get(conn, ~p"/pay/inv_not_a_real_token/pdf")

    assert conn.status == 404
  end

  defp redirected_to?(conn), do: conn.status in 300..399

  test "redirects on invalid public token", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, "/pay/tok_invalid_does_not_exist")
  end

  test "an invoice in another currency shows its amount and no online payment", %{conn: conn} do
    invoice =
      Repo.insert!(%Invoice{
        invoice_number: "INV-AED-7",
        invoice_date: ~D[2026-03-01],
        client_name: "Gulf Traders",
        place_of_supply: "Maharashtra",
        company_state: "Maharashtra",
        public_token: "tok_public_aed_7",
        currency: "AED",
        grand_total: 105_000,
        status: "Draft"
      })

    {:ok, view, _html} = live(conn, ~p"/pay/#{invoice.public_token}")

    assert has_element?(view, "#payment-unavailable", "Online payment not available for AED")
    refute has_element?(view, ~s(button[phx-click="pay_now"]))
    assert render(view) =~ "AED 1,050"
  end

  test "a cancelled invoice says so and offers no way to pay", %{conn: conn} do
    invoice =
      Repo.insert!(%Invoice{
        invoice_number: "INV-9911",
        invoice_date: ~D[2026-03-01],
        place_of_supply: "Maharashtra",
        company_state: "Maharashtra",
        client_name: "Zeta Logistics",
        public_token: "tok_test_public_9911",
        grand_total: 75000,
        status: "Cancelled",
        razorpay_payment_link_id: "plink_old",
        razorpay_payment_url: "https://rzp.io/i/old"
      })

    {:ok, view, _html} = live(conn, ~p"/pay/#{invoice.public_token}")

    assert has_element?(view, "#invoice-cancelled")
    refute has_element?(view, "#pay-now")
    refute has_element?(view, "#upi-payment")
    refute has_element?(view, ~s(button[phx-click="pay_now"]))
  end

  test "refreshes the amount due after a note and pays it through a new link", %{conn: conn} do
    client = Repo.insert!(%QuantumBilling.Clients.Client{name: "Example Buyer"})

    invoice =
      Repo.insert!(%Invoice{
        invoice_number: "INV-9913",
        invoice_date: ~D[2026-03-01],
        place_of_supply: "Maharashtra",
        company_state: "Maharashtra",
        client_id: client.id,
        client_name: client.name,
        public_token: "tok_test_public_9913",
        taxable_value: 100_000,
        cgst_amount: 9_000,
        sgst_amount: 9_000,
        grand_total: 118_000,
        razorpay_payment_link_id: "plink_old",
        razorpay_payment_url: "https://rzp.io/i/old"
      })

    {:ok, view, _html} = live(conn, ~p"/pay/#{invoice.public_token}")

    assert {:ok, _note} =
             QuantumBilling.CreditNotes.create_credit_note_for_invoice(invoice, %{
               "grand_total" => "236"
             })

    assert has_element?(view, "#upi-payment h2", "944")
    assert {:error, {:redirect, %{to: url}}} = render_click(element(view, "#pay-now"))

    replaced = Repo.reload!(invoice)
    assert url == replaced.razorpay_payment_url
    assert replaced.razorpay_payment_link_amount == 94_400
    refute replaced.razorpay_payment_link_id == "plink_old"
  end

  test "an invoice cancelled while the page was open is not sent to pay", %{conn: conn} do
    invoice =
      Repo.insert!(%Invoice{
        invoice_number: "INV-9912",
        invoice_date: ~D[2026-03-01],
        place_of_supply: "Maharashtra",
        company_state: "Maharashtra",
        client_name: "Zeta Logistics",
        public_token: "tok_test_public_9912",
        grand_total: 75000,
        status: "Draft",
        razorpay_payment_url: "https://rzp.io/i/open"
      })

    {:ok, view, _html} = live(conn, ~p"/pay/#{invoice.public_token}")
    Repo.update!(Ecto.Changeset.change(invoice, status: "Cancelled"))

    render_click(element(view, "#pay-now"))

    assert has_element?(view, "#invoice-cancelled")
    refute has_element?(view, "#pay-now")
  end
end
