defmodule QuantumBillingWeb.InvoiceShowLiveTest do
  use QuantumBillingWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias QuantumBilling.Invoices
  alias QuantumBilling.Settings

  setup :register_and_log_in_user

  defp create_invoice(over \\ %{}) do
    {:ok, _} =
      Settings.update_section(
        Settings.get_organization(),
        %{
          "company_name" => "ABC Solutions Private Limited",
          "gstin" => "27AABCA1234A1Z5",
          "pan" => "AABCA1234A",
          "state" => "Maharashtra (27)",
          "address" => "123 Business Park\nAndheri East, Mumbai"
        },
        :general
      )

    attrs =
      Map.merge(
        %{
          "invoice_date" => "2024-05-28",
          "due_date" => "2024-06-12",
          "payment_terms" => "Net 15 Days",
          "place_of_supply" => "Maharashtra (27)",
          "client_name" => "V2V Technologies",
          "client_gstin" => "27AAACP8542D1ZS",
          "client_email" => "billing@v2v.in",
          "client_billing_address" => "123 Business Park\nMumbai",
          "remarks" => "Thanks for your business",
          "terms" => "Payment due within 15 days",
          "items" => %{
            "0" => %{
              "description" => "Web Development Services",
              "hsn_sac" => "998313",
              "quantity" => "1",
              "unit" => "Nos",
              "rate" => "50000",
              "tax_rate" => "18",
              "position" => "0"
            },
            "1" => %{
              "description" => "Hosting Services",
              "hsn_sac" => "998422",
              "quantity" => "1",
              "unit" => "Nos",
              "rate" => "10000",
              "tax_rate" => "18",
              "position" => "1"
            }
          }
        },
        over
      )

    {:ok, invoice} = Invoices.create_invoice(attrs)
    invoice
  end

  describe "payment link copying" do
    test "shows a copy button when the invoice has a payment link", %{conn: conn} do
      invoice = create_invoice()

      invoice =
        QuantumBilling.Repo.update!(
          Ecto.Changeset.change(invoice,
            razorpay_payment_url: "https://rzp.io/i/AbC123xyz"
          )
        )

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert has_element?(view, "#copy-payment-link")
      assert has_element?(view, "#payment-link-url", "https://rzp.io/i/AbC123xyz")
    end

    test "a link for an amount no longer due is replaced with one for the balance", %{
      conn: conn
    } do
      invoice = create_invoice()

      stale =
        QuantumBilling.Repo.update!(
          Ecto.Changeset.change(invoice,
            razorpay_payment_link_id: "plink_sandbox_old",
            razorpay_payment_url: "https://rzp.io/i/old",
            razorpay_payment_link_amount: invoice.grand_total - 100
          )
        )

      {:ok, view, _html} = live(conn, ~p"/invoices/#{stale.id}")
      assert has_element?(view, "#stale-payment-link")

      view |> element("#replace-payment-link") |> render_click()

      replaced = QuantumBilling.Repo.reload!(stale)
      assert replaced.razorpay_payment_link_amount == invoice.grand_total
      assert replaced.razorpay_payment_link_id != "plink_sandbox_old"
      refute has_element?(view, "#stale-payment-link")
      assert has_element?(view, "#payment-link-url", replaced.razorpay_payment_url)
    end

    test "does not show a copy button when the invoice has no payment link", %{conn: conn} do
      invoice = create_invoice()

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      refute has_element?(view, "#copy-payment-link")
    end
  end

  describe "the document" do
    test "renders the invoice's real figures", %{conn: conn} do
      invoice = create_invoice()

      {:ok, view, html} = live(conn, ~p"/invoices/#{invoice.id}")

      # Against the document, not the page: creating the invoice also wrote a
      # notification, and the bell in the header names the invoice number too.
      assert has_element?(view, "#invoice-document", invoice.invoice_number)
      assert html =~ "Tax Invoice"
      assert html =~ "₹ 60,000.00"
      assert html =~ "₹ 5,400.00"
      assert html =~ "₹ 70,800.00"
      assert html =~ "Rupees Seventy Thousand Eight Hundred Only"
    end

    test "shows both parties from the snapshot", %{conn: conn} do
      invoice = create_invoice()

      {:ok, view, html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert html =~ "ABC Solutions Private Limited"
      assert html =~ "27AABCA1234A1Z5"
      assert has_element?(view, "#invoice-document", "V2V Technologies")
      assert html =~ "27AAACP8542D1ZS"
    end

    test "lists every line item", %{conn: conn} do
      invoice = create_invoice()

      {:ok, _view, html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert html =~ "Web Development Services"
      assert html =~ "998313"
      assert html =~ "Hosting Services"
      assert html =~ "998422"
    end

    test "shows a Draft badge", %{conn: conn} do
      invoice = create_invoice()

      {:ok, _view, html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert html =~ "Draft"
    end

    test "shows remarks and terms when present", %{conn: conn} do
      invoice = create_invoice()

      {:ok, _view, html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert html =~ "Thanks for your business"
      assert html =~ "Payment due within 15 days"
    end

    test "links back to the list", %{conn: conn} do
      invoice = create_invoice()

      {:ok, _view, html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert html =~ "Back to Invoices"
      assert html =~ ~s(href="/invoices")
    end
  end

  describe "the logo" do
    test "is inline, so it never depends on a second request", %{conn: conn} do
      name = "#{String.duplicate("c", 32)}.png"
      path = Path.join(QuantumBilling.Uploads.directory(), name)
      File.mkdir_p!(QuantumBilling.Uploads.directory())
      File.write!(path, <<0x89, "PNG\r\n", 0x1A, "\n", "invoice-show-logo">>)
      on_exit(fn -> File.rm(path) end)

      {:ok, _} =
        Settings.update_section(
          Settings.get_organization(),
          %{"doc_logo_path" => "/uploads/#{name}"},
          :customization
        )

      invoice = create_invoice()
      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert has_element?(
               view,
               "#invoice-document img.qb-doc__logo[src^='data:image/png;base64,']"
             )
    end
  end

  describe "the actions drawer" do
    test "hides the IRN action for a domestic consumer", %{conn: conn} do
      invoice = create_invoice(%{"client_gstin" => nil})
      {:ok, view, _} = live(conn, ~p"/invoices/#{invoice.id}")
      refute has_element?(view, "#drawer-generate-irn")
    end

    # A buyer abroad has no GSTIN either, but an export needs an IRN.
    test "offers the IRN action for an export", %{conn: conn} do
      invoice = create_invoice(%{"client_gstin" => nil, "invoice_type" => "Export Invoice"})
      {:ok, view, _} = live(conn, ~p"/invoices/#{invoice.id}")
      assert has_element?(view, "#drawer-generate-irn")
    end

    # A tab opened before the action was hidden can still send the event.
    test "a stale IRN request for a domestic consumer says why it was refused", %{conn: conn} do
      invoice = create_invoice(%{"client_gstin" => nil})
      {:ok, view, _} = live(conn, ~p"/invoices/#{invoice.id}")

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          render_hook(view, "generate_einvoice", %{})
        end)

      assert has_element?(view, "#flash-error", "not applicable to domestic B2C")
      refute log =~ "unexpected error"
      assert Invoices.get_invoice!(invoice.id).status == invoice.status
    end

    test "in live IRP mode, an invoice issued without a GSTIN is refused with the reason", %{
      conn: conn
    } do
      saved = Map.new(~w(IRP_CLIENT_ID IRP_CLIENT_SECRET IRP_SANDBOX), &{&1, System.get_env(&1)})

      on_exit(fn ->
        Enum.each(saved, fn
          {key, nil} -> System.delete_env(key)
          {key, value} -> System.put_env(key, value)
        end)
      end)

      System.put_env("IRP_CLIENT_ID", "id")
      System.put_env("IRP_CLIENT_SECRET", "secret")
      System.put_env("IRP_SANDBOX", "false")

      invoice =
        QuantumBilling.Repo.update!(Ecto.Changeset.change(create_invoice(), company_gstin: nil))

      {:ok, view, _} = live(conn, ~p"/invoices/#{invoice.id}")
      view |> element("#drawer-generate-irn") |> render_click()

      assert has_element?(view, "#flash-error", "issued without your GSTIN")
      assert Invoices.get_invoice!(invoice.id).status == invoice.status
    end

    test "holds the status and every action, behind one header button", %{conn: conn} do
      invoice = create_invoice()

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert has_element?(view, "#invoice-actions-toggle")
      assert has_element?(view, "#invoice-actions-drawer #invoice-actions-status", "Draft")

      for id <- ~w(drawer-generate-irn drawer-generate-ewb drawer-payment-link drawer-credit-note
                   drawer-public-link drawer-send-email drawer-download-pdf drawer-back) do
        assert has_element?(view, "#invoice-actions-drawer ##{id}"), "missing ##{id}"
      end
    end

    test "an action in the drawer still reaches the server", %{conn: conn} do
      invoice = create_invoice()

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      html = view |> element("#drawer-send-email") |> render_click()

      assert html =~ "queued for delivery to billing@v2v.in"
    end
  end

  describe "the credit-note modal" do
    # A note is raised to the invoice's client.
    defp billed_invoice do
      client =
        QuantumBilling.Repo.insert!(%QuantumBilling.Clients.Client{
          name: "V2V Technologies",
          email: "billing@v2v.in"
        })

      create_invoice()
      |> Ecto.Changeset.change(client_id: client.id)
      |> QuantumBilling.Repo.update!()
    end

    test "shows what can still be credited", %{conn: conn} do
      invoice = billed_invoice()

      {:ok, _} =
        QuantumBilling.CreditNotes.create_credit_note_for_invoice(invoice, %{
          "grand_total" => Decimal.new("800")
        })

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")
      render_click(view, "toggle_cn_modal", %{})

      assert has_element?(view, "#cn-allowance", "70000.00")
      assert has_element?(view, ~s(#credit-note-form input[name="grand_total"][value="70000.00"]))
    end

    test "refuses a credit over the limit, and says why", %{conn: conn} do
      invoice = create_invoice()

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")
      render_click(view, "toggle_cn_modal", %{})

      html =
        view
        |> form("#credit-note-form", %{
          "note_type" => "Credit",
          "reason" => "Goods returned",
          "grand_total" => "70800.01"
        })
        |> render_submit()

      assert html =~ "left to credit on this invoice"
      assert QuantumBilling.CreditNotes.list_credit_notes() == []
    end

    test "says a fully credited invoice takes only a debit note", %{conn: conn} do
      invoice = billed_invoice()
      {:ok, _} = QuantumBilling.CreditNotes.create_credit_note_for_invoice(invoice, %{})

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")
      render_click(view, "toggle_cn_modal", %{})

      assert has_element?(view, "#cn-allowance", "Only a debit note")
      assert has_element?(view, "#invoice-actions-status", "Credited")
    end

    test "is not offered on a cancelled invoice", %{conn: conn} do
      invoice = create_invoice()
      {:ok, _} = Invoices.cancel_invoice(invoice, "Duplicate")

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      refute has_element?(view, "#drawer-credit-note")
    end
  end

  describe "tax presentation" do
    test "an intra-state invoice shows CGST and SGST, not IGST", %{conn: conn} do
      invoice = create_invoice()

      {:ok, _view, html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert html =~ "CGST"
      assert html =~ "SGST"
      refute html =~ ">IGST<"
    end

    test "an inter-state invoice shows IGST instead", %{conn: conn} do
      invoice = create_invoice(%{"place_of_supply" => "Karnataka (29)"})

      {:ok, _view, html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert html =~ "IGST"
      assert html =~ "₹ 10,800.00"
      refute html =~ ">CGST<"
    end
  end

  describe "access" do
    test "requires authentication" do
      invoice = create_invoice()

      assert {:error, {:redirect, %{to: "/users/log-in"}}} =
               live(build_conn(), ~p"/invoices/#{invoice.id}")
    end

    test "an invoice that does not exist redirects rather than crashing", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/invoices"}}} = live(conn, ~p"/invoices/999999")
    end

    test "a nonsense id redirects rather than crashing", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/invoices"}}} = live(conn, ~p"/invoices/not-an-id")
    end
  end

  # A demo IRN or e-way bill number looks exactly like a filed one; the page must not.
  describe "portal mode" do
    defp with_irn(invoice, mode) do
      invoice
      |> QuantumBilling.Invoices.Invoice.einvoice_changeset(%{
        irn: String.duplicate("a", 64),
        ack_number: "112010000000001",
        signed_qr_code: "qr",
        signed_invoice: "jwt",
        irn_mode: mode,
        status: "E-Invoice Generated"
      })
      |> QuantumBilling.Repo.update!()
    end

    test "a demo IRN is labelled demo, not verified", %{conn: conn} do
      invoice = create_invoice() |> with_irn("demo")

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert has_element?(view, "#demo-irn-panel")
      assert has_element?(view, ~s(#irn-mode-badge[data-mode="demo"]))
      refute has_element?(view, "#irn-panel")
    end

    test "an IRN the IRP registered keeps the verified panel", %{conn: conn} do
      invoice = create_invoice() |> with_irn("live")

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert has_element?(view, "#irn-panel")
      assert has_element?(view, ~s(#irn-mode-badge[data-mode="live"]))
      refute has_element?(view, "#demo-irn-panel")
    end

    # Issue #80: the page used `Repo.one/1` and crashed on two non-cancelled bills.
    test "an expired e-way bill offers a new one, and the replacement is shown", %{conn: conn} do
      invoice = create_invoice()
      {:ok, old} = QuantumBilling.EWayBills.generate_e_way_bill(invoice, %{})

      old
      |> Ecto.Changeset.change(valid_until: ~N[2020-01-01 00:00:00])
      |> QuantumBilling.Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      refute has_element?(view, "#ewb-mode-badge")
      assert has_element?(view, "#drawer-generate-ewb")

      {:ok, new} = QuantumBilling.EWayBills.generate_e_way_bill(invoice, %{})

      {:ok, _view, html} = live(conn, ~p"/invoices/#{invoice.id}")

      # The panel shows the replacement; the old number may still appear in
      # the invoice's activity history.
      assert html =~ "EWB No: #{new.ewb_number}"
      refute html =~ "EWB No: #{old.ewb_number}"
    end

    test "an e-way bill shows the mode that issued it", %{conn: conn} do
      invoice = create_invoice()
      {:ok, _bill} = QuantumBilling.EWayBills.generate_e_way_bill(invoice, %{})

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert has_element?(view, ~s(#ewb-mode-badge[data-mode="demo"]))
    end
  end

  describe "e-invoice IRN cancellation" do
    defp with_irn(invoice, mode, ack_date) do
      invoice
      |> QuantumBilling.Invoices.Invoice.einvoice_changeset(%{
        irn: String.duplicate("b", 64),
        ack_number: "112010000000002",
        ack_date: ack_date,
        signed_qr_code: "qr",
        signed_invoice: "jwt",
        irn_mode: mode,
        status: "E-Invoice Generated"
      })
      |> QuantumBilling.Repo.update!()
    end

    test "cancels e-invoice within 24 hours and displays cancelled state", %{conn: conn} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      invoice = create_invoice() |> with_irn("demo", DateTime.add(now, -3600, :second))

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert has_element?(view, "#demo-irn-panel")
      refute has_element?(view, "#irn-cancelled-panel")

      # Open modal
      view |> element("#drawer-cancel-irn") |> render_click()

      # Submit cancellation
      view
      |> form("#cancel-irn-form", %{
        "cancel_irn" => %{
          "reason_code" => "1",
          "remarks" => "Duplicate entry created accidentally"
        }
      })
      |> render_submit()

      # Panel now shows cancelled state and hides QR
      refute has_element?(view, "#cancel-irn-modal")
      refute has_element?(view, "#drawer-cancel-irn")
      assert has_element?(view, "#irn-cancelled-panel")
      refute has_element?(view, "#demo-irn-panel")
      refute has_element?(view, "#demo-qr-panel")
      rendered = render(view)
      assert rendered =~ "Duplicate"
      assert rendered =~ "Duplicate entry created accidentally"
    end

    test "offers no cancel once the 24-hour window has passed", %{conn: conn} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      invoice = create_invoice() |> with_irn("demo", DateTime.add(now, -26 * 3600, :second))

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")

      assert has_element?(view, "#demo-irn-panel")
      refute has_element?(view, "#drawer-cancel-irn")
    end

    test "keeps the form open, with what was typed, when remarks are missing", %{conn: conn} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      invoice = create_invoice() |> with_irn("demo", DateTime.add(now, -3600, :second))

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")
      view |> element("#drawer-cancel-irn") |> render_click()

      view
      |> form("#cancel-irn-form", %{"cancel_irn" => %{"reason_code" => "3", "remarks" => "  "}})
      |> render_submit()

      assert has_element?(view, "#cancel-irn-modal")
      assert has_element?(view, "#cancel-irn-form option[value='3'][selected]")
      refute has_element?(view, "#irn-cancelled-panel")
    end

    test "explains why a live IRN can't be cancelled without IRP access", %{conn: conn} do
      saved = System.get_env("IRP_SANDBOX")

      on_exit(fn ->
        if saved, do: System.put_env("IRP_SANDBOX", saved), else: System.delete_env("IRP_SANDBOX")
      end)

      System.put_env("IRP_SANDBOX", "true")

      now = DateTime.utc_now() |> DateTime.truncate(:second)
      invoice = create_invoice() |> with_irn("live", DateTime.add(now, -3600, :second))

      {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}")
      view |> element("#drawer-cancel-irn") |> render_click()

      html =
        view
        |> form("#cancel-irn-form", %{
          "cancel_irn" => %{"reason_code" => "1", "remarks" => "Duplicate"}
        })
        |> render_submit()

      assert html =~ "live IRP access isn&#39;t set up"
      refute has_element?(view, "#cancel-irn-modal")
      refute has_element?(view, "#irn-cancelled-panel")
      assert QuantumBilling.Invoices.get_invoice!(invoice.id).status == "E-Invoice Generated"
    end

    test "refuses cancellation when invoice has active credit or debit notes" do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      # A note is raised against a client, so the invoice needs one.
      client =
        QuantumBilling.Repo.insert!(%QuantumBilling.Clients.Client{name: "V2V Technologies"})

      invoice =
        create_invoice()
        |> Ecto.Changeset.change(client_id: client.id)
        |> QuantumBilling.Repo.update!()
        |> with_irn("demo", DateTime.add(now, -3600, :second))

      assert {:ok, _note} =
               QuantumBilling.CreditNotes.create_credit_note_for_invoice(invoice, %{
                 "grand_total" => "100"
               })

      assert {:error, :has_notes} =
               QuantumBilling.Invoices.cancel_e_invoice(invoice, "1", "Duplicate")
    end

    test "re-checks locked invoice status before calling IRP" do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      stale_invoice = create_invoice() |> with_irn("demo", DateTime.add(now, -3600, :second))

      stale_invoice
      |> Ecto.Changeset.change(status: "Paid")
      |> QuantumBilling.Repo.update!()

      assert {:error, :paid} =
               QuantumBilling.Invoices.cancel_e_invoice(stale_invoice, "1", "Duplicate")
    end
  end
end
