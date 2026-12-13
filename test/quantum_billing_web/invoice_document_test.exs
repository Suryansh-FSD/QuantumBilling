defmodule QuantumBillingWeb.InvoiceDocumentTest do
  @moduledoc """
  Screen and print renderings of an invoice agree (both use
  `InvoiceDoc.Renderer`). Helpers edit the template layout, as the design pad does.
  """
  # Not async: concurrent default-template seeders deadlock on the partial unique
  # index inside sandbox transactions.
  use QuantumBillingWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias QuantumBilling.Invoices
  alias QuantumBilling.Settings
  alias QuantumBilling.Templates
  alias QuantumBillingWeb.InvoiceDoc.Catalog
  alias QuantumBillingWeb.InvoiceDoc.Document
  alias QuantumBillingWeb.InvoiceDoc.Extras
  alias QuantumBillingWeb.InvoiceDoc.Layout
  alias QuantumBillingWeb.InvoiceDoc.QuotationLayout
  alias QuantumBillingWeb.InvoicePdfGenerator

  setup :register_and_log_in_user

  setup do
    {:ok, invoice} =
      Invoices.create_invoice(%{
        "invoice_date" => Date.to_iso8601(~D[2026-04-18]),
        "place_of_supply" => "Maharashtra (27)",
        "client_name" => "Northwind Traders",
        "remarks" => "Delivered against PO-8842.",
        "items" => %{
          "0" => %{
            "description" => "Design retainer",
            "hsn_sac" => "998311",
            "quantity" => "2",
            "unit" => "Hrs",
            "rate" => "500",
            "tax_rate" => "18"
          }
        }
      })

    %{invoice: invoice}
  end

  # Re-saves the draft so it picks up the change; non-drafts are covered in TemplatesTest.
  defp relayout(invoice, fun) do
    template = Templates.ensure_default()
    document = fun.(Templates.document_of(template))

    {:ok, _template} =
      Templates.update_template(template, %{"layout_xml" => Layout.to_xml(document)})

    {:ok, invoice} = Invoices.update_invoice(invoice, %{})
    invoice
  end

  # Branding is read live, so no re-save is needed.
  defp recolour(accent) do
    {:ok, template} = Templates.update_template(Templates.ensure_default(), %{"accent" => accent})
    template
  end

  defp drop_block(document, type) do
    %{document | blocks: Enum.reject(document.blocks, &(&1.type == type))}
  end

  # The stock layout has no footer block until one is added.
  defp add_block(document, type) do
    block = Catalog.new(type, Document.next_id(document))
    %{document | blocks: document.blocks ++ [block]}
  end

  defp drop_columns(document, fields) do
    update_block(document, :items, fn block ->
      %{block | children: Enum.reject(block.children, &(&1.field in fields))}
    end)
  end

  defp put_opt(document, type, key, value) do
    update_block(document, type, fn block -> %{block | opts: Map.put(block.opts, key, value)} end)
  end

  defp put_text(document, type, text) do
    update_block(document, type, fn block -> %{block | text: text} end)
  end

  defp update_block(document, type, fun) do
    %{document | blocks: Enum.map(document.blocks, &if(&1.type == type, do: fun.(&1), else: &1))}
  end

  defp set_logo(path) do
    {:ok, organization} =
      Settings.update_section(
        Settings.get_organization(),
        %{"doc_logo_path" => path},
        :customization
      )

    organization
  end

  # Both renderings of the same invoice, so every assertion below is made twice.
  defp both(conn, invoice) do
    {:ok, _view, screen} = live(conn, ~p"/invoices/#{invoice.id}")
    printed = conn |> get(~p"/invoices/#{invoice.id}/pdf") |> html_response(200)

    %{screen: screen, printed: printed}
  end

  # The item table's column headers, in render order.
  defp item_columns(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("table thead th")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
  end

  describe "column toggles" do
    test "HSN, Unit and Tax % show by default", %{conn: conn, invoice: invoice} do
      %{screen: screen, printed: printed} = both(conn, invoice)

      for html <- [screen, printed] do
        assert html =~ "HSN / SAC"
        assert html =~ "Unit"
        assert html =~ "998311"
        assert html =~ "Hrs"
      end
    end

    test "turning them off removes them from both documents", %{conn: conn, invoice: invoice} do
      invoice = relayout(invoice, &drop_columns(&1, ["hsn_sac", "unit", "tax_rate"]))

      %{screen: screen, printed: printed} = both(conn, invoice)

      for {label, html} <- [{"screen", screen}, {"printed", printed}] do
        refute html =~ "HSN / SAC", "HSN column still on the #{label} document"
        refute html =~ "998311", "HSN value still on the #{label} document"
        refute html =~ ">Hrs<", "Unit value still on the #{label} document"

        # The columns that make it an invoice are never optional.
        assert html =~ "Design retainer"
        assert html =~ "Amount"
      end
    end
  end

  describe "branding" do
    test "the accent reaches both documents", %{conn: conn, invoice: invoice} do
      recolour("#1D4ED8")

      %{screen: screen, printed: printed} = both(conn, invoice)

      assert screen =~ "#1D4ED8"
      assert printed =~ "#1D4ED8"
    end

    test "a heading overrides the invoice type on both", %{conn: conn, invoice: invoice} do
      invoice = relayout(invoice, &put_opt(&1, :heading, :text, "ORIGINAL FOR RECIPIENT"))

      %{screen: screen, printed: printed} = both(conn, invoice)

      assert screen =~ "ORIGINAL FOR RECIPIENT"
      assert printed =~ "ORIGINAL FOR RECIPIENT"
    end

    test "without a heading each document falls back to the invoice's own type",
         %{conn: conn, invoice: invoice} do
      %{screen: screen, printed: printed} = both(conn, invoice)

      assert screen =~ invoice.invoice_type
      assert printed =~ invoice.invoice_type
    end

    test "a footer reaches both documents", %{conn: conn, invoice: invoice} do
      invoice =
        relayout(invoice, fn document ->
          document |> add_block(:footer) |> put_text(:footer, "Thank you for your business.")
        end)

      %{screen: screen, printed: printed} = both(conn, invoice)

      assert screen =~ "Thank you for your business."
      assert printed =~ "Thank you for your business."
    end

    # Counts the document's own mark, not the sidebar's.
    defp marks(html), do: html |> String.split("qb-doc__brand\"") |> length() |> Kernel.-(1)

    test "the fallback mark shows while no logo is uploaded", %{conn: conn, invoice: invoice} do
      %{screen: screen, printed: printed} = both(conn, invoice)

      assert marks(screen) == 1, "the document should draw its own mark"
      assert marks(printed) == 1
      assert printed =~ "QuantumBilling"
    end
  end

  describe "branding with an external uploads directory" do
    @describetag :tmp_dir

    setup %{tmp_dir: directory} do
      previous = Application.fetch_env(:quantum_billing, :uploads_dir)
      Application.put_env(:quantum_billing, :uploads_dir, directory)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:quantum_billing, :uploads_dir, value)
          :error -> Application.delete_env(:quantum_billing, :uploads_dir)
        end
      end)

      encoded = "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=="
      File.write!(Path.join(directory, "company.gif"), Base.decode64!(encoded))
      path = "/uploads/company.gif"
      set_logo(path)
      %{logo_path: path, logo_src: "data:image/gif;base64,#{encoded}"}
    end

    test "the logo replaces the fallback mark on screen and in print", context do
      %{screen: screen, printed: printed} = both(context.conn, context.invoice)
      assert screen =~ context.logo_src
      assert printed =~ context.logo_path
      assert marks(screen) == 0
      assert marks(printed) == 0
      refute printed =~ "QuantumBilling"
    end

    test "public pages and PDF HTML embed the uploaded logo", %{invoice: invoice, logo_src: src} do
      quotation = QuantumBilling.QuotationsFixtures.quotation_fixture(via: "test")
      document = QuantumBilling.Quotations.as_document(quotation)
      assert InvoicePdfGenerator.generate_html(invoice) =~ src
      assert InvoicePdfGenerator.generate_html(document, adapt: &QuotationLayout.adapt/1) =~ src

      {:ok, invoice_view, _} =
        live(build_conn(), QuantumBillingWeb.PublicInvoiceLive.path(invoice))

      {:ok, quote_view, _} =
        live(build_conn(), QuantumBillingWeb.PublicQuotationLive.path(quotation.public_token))

      assert has_element?(invoice_view, ~s(img[src="#{src}"]))
      assert has_element?(quote_view, ~s(img[src="#{src}"]))
    end

    test "inlines a template background from the uploads directory", context do
      path = "/uploads/background.gif"

      File.cp!(
        Path.join(context.tmp_dir, "company.gif"),
        Path.join(context.tmp_dir, "background.gif")
      )

      :ok = QuantumBilling.DesignAssets.record(path)
      layout = Templates.document_of(Templates.ensure_default())
      layout = %{layout | page: Map.put(layout.page, :background, path)}
      assert Extras.build(context.invoice, layout, inline: true).images[path] == context.logo_src
    end
  end

  describe "optional blocks" do
    test "remarks render on both, and hide on both", %{conn: conn, invoice: invoice} do
      %{screen: screen, printed: printed} = both(conn, invoice)
      assert screen =~ "Delivered against PO-8842."
      assert printed =~ "Delivered against PO-8842."

      invoice = relayout(invoice, &drop_block(&1, :remarks))

      %{screen: screen, printed: printed} = both(conn, invoice)
      refute screen =~ "Delivered against PO-8842."
      refute printed =~ "Delivered against PO-8842."
    end

    test "amount in words hides on both", %{conn: conn, invoice: invoice} do
      %{screen: screen, printed: printed} = both(conn, invoice)
      assert screen =~ "Amount in Words"
      assert printed =~ "Amount in Words"

      invoice = relayout(invoice, &drop_block(&1, :amount_in_words))

      %{screen: screen, printed: printed} = both(conn, invoice)
      refute screen =~ "Amount in Words"
      refute printed =~ "Amount in Words"
    end

    # A zero cess row stays hidden even though the layout carries the line.
    test "cess stays hidden when the figure is zero", %{conn: conn, invoice: invoice} do
      %{screen: screen, printed: printed} = both(conn, invoice)

      assert invoice.cess_amount == 0
      refute screen =~ ">Cess<"
      refute printed =~ ">Cess<"
    end
  end

  # The parts no setting governs must match across both documents too.
  describe "parity of the parts no setting governs" do
    test "the item columns render in the same order on both", %{conn: conn, invoice: invoice} do
      %{screen: screen, printed: printed} = both(conn, invoice)

      expected = [
        "S.No",
        "Item / Description",
        "HSN / SAC",
        "Qty",
        "Unit",
        "Rate (₹)",
        "Tax (%)",
        "Amount (₹)"
      ]

      assert item_columns(screen) == expected
      assert item_columns(printed) == expected
    end

    test "dropping a column shifts neither document's remaining order",
         %{conn: conn, invoice: invoice} do
      invoice = relayout(invoice, &drop_columns(&1, ["unit"]))

      %{screen: screen, printed: printed} = both(conn, invoice)

      expected = [
        "S.No",
        "Item / Description",
        "HSN / SAC",
        "Qty",
        "Rate (₹)",
        "Tax (%)",
        "Amount (₹)"
      ]

      assert item_columns(screen) == expected
      assert item_columns(printed) == expected
    end

    test "the identifying fields reach both", %{conn: conn, invoice: invoice} do
      %{screen: screen, printed: printed} = both(conn, invoice)

      for html <- [screen, printed] do
        assert html =~ invoice.invoice_number
        assert html =~ "Maharashtra (27)"
        assert html =~ "Place of Supply"
        assert html =~ "Invoice Date"
        assert html =~ "Due Date"
        assert html =~ "Northwind Traders"
        assert html =~ "Bill To"
        assert html =~ "18 Apr 2026"
      end
    end

    test "every totals row reaches both", %{conn: conn, invoice: invoice} do
      %{screen: screen, printed: printed} = both(conn, invoice)

      for html <- [screen, printed] do
        assert html =~ "Taxable Value"
        assert html =~ "Round Off"
        assert html =~ "Grand Total"
      end
    end

    # The tax type follows the supply, not the template.
    test "an intra-state supply shows CGST and SGST and no IGST on both",
         %{conn: conn, invoice: invoice} do
      %{screen: screen, printed: printed} = both(conn, invoice)

      for html <- [screen, printed] do
        assert html =~ "CGST"
        assert html =~ "SGST"
        refute html =~ "IGST"
      end
    end

    test "an inter-state supply shows IGST and no CGST or SGST on both", %{conn: conn} do
      # The snapshot is taken at issue, so the company's state has to be set
      # before the invoice is created rather than after.
      {:ok, _organization} =
        Settings.update_section(
          Settings.get_organization(),
          %{"company_name" => "Your Company", "state" => "Karnataka (29)"},
          :general
        )

      {:ok, invoice} =
        Invoices.create_invoice(%{
          "invoice_date" => Date.to_iso8601(~D[2026-04-18]),
          "place_of_supply" => "Maharashtra (27)",
          "client_name" => "Northwind Traders",
          "items" => %{
            "0" => %{"description" => "Design retainer", "quantity" => "2", "rate" => "500"}
          }
        })

      %{screen: screen, printed: printed} = both(conn, invoice)

      for html <- [screen, printed] do
        assert html =~ "IGST"
        refute html =~ "CGST"
        refute html =~ "SGST"
      end
    end

    # HEEx does not interpolate inside <style>, and escaping breaks the `>`
    # combinator; both fail silently.
    test "the stylesheet reaches both surfaces unescaped", %{conn: conn, invoice: invoice} do
      %{screen: screen, printed: printed} = both(conn, invoice)

      for {label, html} <- [{"screen", screen}, {"printed", printed}] do
        assert html =~ "qb-doc__row > .qb-doc__cell",
               "the child combinator did not survive on the #{label} document"

        refute html =~ "{Phoenix.HTML.raw",
               "the #{label} document emitted the interpolation as literal text"
      end

      # The paper rules belong only to the page that is actually printed.
      assert printed =~ "@page"
      refute screen =~ "@page"
    end

    test "the line figures reach both", %{conn: conn, invoice: invoice} do
      %{screen: screen, printed: printed} = both(conn, invoice)

      # Two hours at ₹500 — the rate, the quantity and the line total.
      for html <- [screen, printed] do
        assert html =~ "500.00"
        assert html =~ "1,000.00"
      end
    end
  end

  describe "currency" do
    test "an INR invoice prints rupees as before", %{conn: conn, invoice: invoice} do
      %{screen: screen, printed: printed} = both(conn, invoice)

      for html <- [screen, printed] do
        assert "Rate (₹)" in item_columns(html)
        assert html =~ "Rupees One Thousand One Hundred Eighty Only"
      end
    end

    test "another currency prints its symbol and units", %{conn: conn, invoice: invoice} do
      # A saved invoice keeps its currency, so the stored row is changed directly.
      invoice = invoice |> Ecto.Changeset.change(currency: "AED") |> QuantumBilling.Repo.update!()
      %{screen: screen, printed: printed} = both(conn, invoice)

      for html <- [screen, printed] do
        assert "Rate (AED)" in item_columns(html)
        assert html =~ "AED 1,180.00"
        assert html =~ "Dirhams One Thousand One Hundred Eighty Only"
        refute html =~ "Rupees"
        refute "Rate (₹)" in item_columns(html)
      end
    end
  end
end
