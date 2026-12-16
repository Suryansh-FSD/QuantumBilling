defmodule QuantumBillingWeb.InvoiceDocumentPdfTest do
  use QuantumBilling.DataCase, async: false

  import ExUnit.CaptureLog

  alias QuantumBilling.DesignAssets
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Settings
  alias QuantumBillingWeb.InvoiceDoc.PDF
  alias QuantumBillingWeb.InvoicePdfGenerator

  @uploads Path.join([:code.priv_dir(:quantum_billing), "static", "uploads"])

  # A 1×1 PNG, so the logo under test is a real image file.
  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
       )

  defp invoice(attrs \\ %{}) do
    Repo.insert!(
      struct(
        %Invoice{
          invoice_number: "INV-9001-#{System.unique_integer([:positive])}",
          invoice_type: "Tax Invoice",
          invoice_date: ~D[2026-03-01],
          place_of_supply: "Maharashtra",
          company_state: "Maharashtra",
          company_name: "Quantum Billing Tech",
          client_name: "Acme Corp",
          taxable_value: 10_000,
          cgst_amount: 900,
          sgst_amount: 900,
          grand_total: 11_800
        },
        attrs
      )
    )
  end

  defp with_logo(fun) do
    File.mkdir_p!(@uploads)
    name = "test-logo-#{System.unique_integer([:positive])}.png"
    File.write!(Path.join(@uploads, name), @png)

    {:ok, _organization} =
      Settings.update_section(
        Settings.get_organization(),
        %{"doc_logo_path" => "/uploads/#{name}"},
        :customization
      )

    try do
      fun.("/uploads/#{name}")
    after
      File.rm(Path.join(@uploads, name))
    end
  end

  describe "generate_html/2" do
    test "carries the stylesheet and the invoice's own figures" do
      html = InvoicePdfGenerator.generate_html(invoice())

      assert html =~ "<!DOCTYPE html>"
      assert html =~ "Acme Corp"
      assert html =~ "<style"
    end

    # A4 and 14mm are the defaults; a design prints on its own paper and margin.
    test "prints on the design's paper size and margin" do
      assert InvoicePdfGenerator.generate_html(invoice()) =~ "@page { size: A4; margin: 14mm; }"

      a5 = fn doc -> %{doc | page: %{doc.page | size: "A5", margin: "6mm"}} end

      assert InvoicePdfGenerator.generate_html(invoice(), adapt: a5) =~
               "@page { size: A5; margin: 6mm; }"
    end

    # A hand-built page map never puts an unchecked value into the CSS.
    test "falls back to the default margin for a value outside the list" do
      odd = fn doc -> %{doc | page: %{doc.page | margin: "0; } body { color: red"}} end

      html = InvoicePdfGenerator.generate_html(invoice(), adapt: odd)

      assert html =~ "@page { size: A4; margin: 14mm; }"
      refute html =~ "color: red"
    end

    # The page has no margin, so the letterhead reaches the paper's edge; the
    # sheet keeps the design's margin as its own padding.
    test "runs a letterhead to the paper's edge" do
      # Stored as the app stores an upload, so the path is one it would serve.
      source =
        Path.join(System.tmp_dir!(), "letterhead-#{System.unique_integer([:positive])}.png")

      File.write!(source, @png <> :crypto.strong_rand_bytes(8))
      {:ok, path} = QuantumBilling.Uploads.store(source, "image/png")
      File.rm(source)
      remove_upload_on_exit(path)

      :ok = DesignAssets.record(path, "background")
      letterhead = fn doc -> %{doc | page: %{doc.page | background: path, margin: "18mm"}} end

      html = InvoicePdfGenerator.generate_html(invoice(), adapt: letterhead)

      assert html =~ "@page { size: A4; margin: 0; }"
      assert html =~ "padding: calc(18mm + 0mm) 18mm calc(18mm + 0mm);"

      assert html
             |> LazyHTML.from_document()
             |> LazyHTML.query(".qb-doc--letterhead")
             |> Enum.count() == 1
    end

    # A letterhead whose image is gone is no letterhead: the margin stays.
    test "keeps the page margin when the letterhead image is missing" do
      missing = "/uploads/missing-#{System.unique_integer([:positive])}.png"
      letterhead = fn doc -> %{doc | page: %{doc.page | background: missing}} end

      html = InvoicePdfGenerator.generate_html(invoice(), adapt: letterhead)

      assert html =~ "@page { size: A4; margin: 14mm; }"

      assert html
             |> LazyHTML.from_document()
             |> LazyHTML.query(".qb-doc--letterhead")
             |> Enum.empty?()
    end

    test "leaves the print button out of a document meant for attaching" do
      assert InvoicePdfGenerator.generate_html(invoice()) =~ "Print / Save as PDF"

      refute InvoicePdfGenerator.generate_html(invoice(), print_button: false) =~
               "Print / Save as PDF"
    end

    test "inlines the logo so it survives leaving the server" do
      with_logo(fn _path ->
        html = InvoicePdfGenerator.generate_html(invoice())

        # Inlined so emailed and printed copies show the logo.
        assert html =~ "data:image/png;base64,"
        refute html =~ ~s(src="/uploads/)
      end)
    end
  end

  describe "inline_logo/1" do
    test "preserves external URLs and omits missing uploads" do
      assert InvoicePdfGenerator.inline_logo(nil) == nil

      assert InvoicePdfGenerator.inline_logo("https://cdn.example.test/logo.png") ==
               "https://cdn.example.test/logo.png"

      # Missing file: the document still has to render, and the log says why
      # the logo is gone.
      log =
        capture_log(fn ->
          assert is_nil(InvoicePdfGenerator.inline_logo("/uploads/does-not-exist.png"))
        end)

      assert log =~ "could not inline logo /uploads/does-not-exist.png"
    end
  end

  describe "generate_pdf/2" do
    test "produces a real PDF when a browser is available, or says why not" do
      case PDF.executable() do
        nil ->
          # The attachment path is what matters then, and it is covered below.
          assert {:error, :no_renderer} = InvoicePdfGenerator.generate_pdf(invoice())

        _binary ->
          assert {:ok, pdf} = InvoicePdfGenerator.generate_pdf(invoice())
          # Must be a real PDF, not HTML.
          assert <<"%PDF-", _rest::binary>> = pdf
          assert byte_size(pdf) > 1_000
      end
    end

    test "reports a missing renderer rather than inventing one" do
      previous_config = Application.get_env(:quantum_billing, :pdf_chrome_path)
      previous_env = System.get_env("PDF_CHROME_PATH")

      Application.put_env(:quantum_billing, :pdf_chrome_path, "/nonexistent/chrome")
      System.put_env("PDF_CHROME_PATH", "/nonexistent/chrome")

      on_exit(fn ->
        # Restored rather than deleted: this environment variable is global, and
        # wiping it would leave every later test in the run without a renderer.
        if previous_env,
          do: System.put_env("PDF_CHROME_PATH", previous_env),
          else: System.delete_env("PDF_CHROME_PATH")

        if previous_config,
          do: Application.put_env(:quantum_billing, :pdf_chrome_path, previous_config),
          else: Application.delete_env(:quantum_billing, :pdf_chrome_path)
      end)

      assert PDF.executable() == nil
      assert {:error, :no_renderer} = InvoicePdfGenerator.generate_pdf(invoice())
    end
  end

  describe "the email attachment" do
    test "is a PDF when one can be printed, and honest HTML when it cannot" do
      invoice = invoice()

      {:ok, email} = QuantumBilling.InvoiceNotifier.build_email("client@example.com", invoice)

      assert [attachment] = email.attachments

      case PDF.executable() do
        nil ->
          # Named for what it is: never an HTML file called `.pdf`.
          assert attachment.filename == "#{invoice.invoice_number}.html"
          assert attachment.content_type == "text/html"

        _binary ->
          assert attachment.filename == "#{invoice.invoice_number}.pdf"
          assert attachment.content_type == "application/pdf"
      end
    end
  end
end
