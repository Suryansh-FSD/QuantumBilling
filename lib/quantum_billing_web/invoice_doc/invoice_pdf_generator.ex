defmodule QuantumBillingWeb.InvoicePdfGenerator do
  @moduledoc """
  The standalone invoice document: one self-contained HTML page, and its PDF.

  The stylesheet and logo are inlined (`inline_logo/1`), so the page works in
  mail clients and saved files. `generate_pdf/1` prints it through `InvoiceDoc.PDF`.
  """
  use QuantumBillingWeb, :html

  require Logger

  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Templates
  alias QuantumBilling.Uploads
  alias QuantumBillingWeb.InvoiceDoc.Extras
  alias QuantumBillingWeb.InvoiceDoc.PDF
  alias QuantumBillingWeb.InvoiceDoc.Renderer

  @doc """
  A standalone HTML string of the invoice, with stylesheet and logo inlined.

  Options: `:print_button` (default `true`), off for anything printed or
  attached; `:adapt`, a function applied to the parsed layout (a quotation
  passes `InvoiceDoc.QuotationLayout.adapt/1`).
  """
  def generate_html(%Invoice{} = invoice, opts \\ []) do
    invoice = ensure_associations_loaded(invoice)
    {doc, accent, logo} = Templates.document_for(invoice)
    doc = Keyword.get(opts, :adapt, & &1).(doc)

    assigns = %{
      doc: doc,
      invoice: invoice,
      accent: accent,
      logo: inline_logo(logo),
      extras: Extras.build(invoice, doc, inline: true),
      print_button: Keyword.get(opts, :print_button, true)
    }

    rendered = render("document.html", assigns)
    {:safe, iodata} = Phoenix.HTML.html_escape(rendered)
    IO.iodata_to_binary(iodata)
  end

  @doc """
  Reads a stored logo from the configured uploads directory as a data URI.
  Missing, unreadable or oversized uploads are omitted.
  """
  def inline_logo("/uploads/" <> name = path) do
    with {:ok, file, content_type} <- Uploads.locate(name),
         {:ok, %File.Stat{size: size}} when size <= 2_000_000 <- File.stat(file),
         {:ok, contents} <- File.read(file) do
      "data:#{content_type};base64,#{Base.encode64(contents)}"
    else
      _missing_unreadable_or_too_large ->
        Logger.warning("[InvoicePdfGenerator] could not inline logo #{path}")
        nil
    end
  end

  def inline_logo(path), do: path

  defp ensure_associations_loaded(%Invoice{} = invoice) do
    items =
      case invoice.items do
        %Ecto.Association.NotLoaded{} ->
          if invoice.id, do: QuantumBilling.Repo.preload(invoice, :items).items, else: []

        nil ->
          []

        list when is_list(list) ->
          list

        _ ->
          []
      end

    client =
      case invoice.client do
        %Ecto.Association.NotLoaded{} ->
          if invoice.id, do: QuantumBilling.Repo.preload(invoice, :client).client, else: nil

        other ->
          other
      end

    %{invoice | items: items, client: client}
  end

  @doc """
  Prints the invoice to a PDF binary: `{:ok, pdf}` or `{:error, reason}`.

  On `{:error, :no_renderer}` callers fall back to the HTML document.
  `:adapt` is passed to `generate_html/2`; the rest go to `InvoiceDoc.PDF`.
  """
  def generate_pdf(%Invoice{} = invoice, opts \\ []) do
    {html_opts, pdf_opts} = Keyword.split(opts, [:adapt])

    invoice
    |> generate_html([print_button: false] ++ html_opts)
    |> PDF.render(pdf_opts)
  end

  # The design's paper and margin. Both are cast against fixed lists before they
  # get here; the guards keep anything else out of the CSS all the same.
  defp paper_size(%{page: %{size: size}}) when size in ~w(A4 Letter A5 Legal), do: size
  defp paper_size(_doc), do: "A4"

  defp page_margin(%{page: %{margin: margin}})
       when margin in ~w(6mm 10mm 14mm 18mm 22mm 26mm),
       do: margin

  defp page_margin(_doc), do: "14mm"

  # A letterhead runs to the paper's edge, so the page has no margin and the
  # sheet pads itself by the design's margin instead (Stylesheet's `:pdf` mode).
  # Only when the image resolved: without it the sheet is not a letterhead and
  # keeps the page margin.
  defp pdf_margin(doc, extras) do
    if letterhead?(doc, extras), do: "0", else: page_margin(doc)
  end

  defp letterhead?(%{page: %{background: "/" <> _ = path}}, %{images: images})
       when is_map(images),
       do: Map.get(images, path) != nil

  defp letterhead?(_doc, _extras), do: false

  def render("document.html", assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>{@invoice.invoice_number}</title>
        <style>
          @page { size: <%= paper_size(@doc) %>; margin: <%= pdf_margin(@doc, @extras) %>; }
          body { margin: 0; padding: 16px; font-family: system-ui, -apple-system, sans-serif; background: #ffffff; color: #000000; }
          @media print {
            body { padding: 0; }
            .no-print { display: none !important; }
          }
        </style>
        <Renderer.stylesheet doc={@doc} mode={:pdf} fonts={:inline} />
      </head>
      <body>
        <div :if={@print_button} class="no-print" style="margin-bottom: 16px; text-align: right;">
          <button
            onclick="window.print()"
            style="padding: 8px 16px; background: #2563eb; color: #fff; border: none; border-radius: 6px; cursor: pointer; font-weight: 500;"
          >
            Print / Save as PDF
          </button>
        </div>
        <Renderer.document
          doc={@doc}
          invoice={@invoice}
          accent={@accent}
          logo={@logo}
          extras={@extras}
        />
      </body>
    </html>
    """
  end
end
