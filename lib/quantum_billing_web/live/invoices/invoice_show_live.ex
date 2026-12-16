defmodule QuantumBillingWeb.InvoiceShowLive do
  @moduledoc """
  A saved invoice shown as its document, with actions: IRN generation, PDF,
  email and e-invoice details.
  """
  use QuantumBillingWeb, :live_view

  import QuantumBillingWeb.CustomFieldComponents,
    only: [any_values?: 2, custom_details: 1, custom_inputs: 1]

  alias QuantumBilling.Accounts.Scope
  alias QuantumBilling.CreditNotes
  alias QuantumBilling.CreditNotes.CreditNote
  alias QuantumBilling.CustomFields
  alias QuantumBilling.EInvoice.IRPClient
  alias QuantumBilling.EWayBills
  alias QuantumBilling.EWayBills.EWayBill
  alias QuantumBilling.ErrorMessages
  alias QuantumBilling.InvoiceNotifier
  alias QuantumBilling.Invoices
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Payments
  alias QuantumBilling.Payments.QRCode
  alias QuantumBilling.Quotations
  alias QuantumBilling.Settings
  alias QuantumBilling.Tax
  alias QuantumBilling.Templates
  alias QuantumBillingWeb.InvoiceDoc.Extras
  alias QuantumBillingWeb.InvoiceDoc.Renderer
  alias QuantumBillingWeb.InvoicePdfGenerator

  def mount(%{"id" => id}, _session, socket) do
    case Invoices.get_invoice(id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "That invoice does not exist.")
         |> push_navigate(to: ~p"/invoices")}

      invoice ->
        # E-invoice registration runs in a job that reports back on this topic.
        if connected?(socket), do: Invoices.subscribe()

        {doc, accent, logo} = Templates.document_for(invoice)
        {logo, extras} = inline_images(invoice, doc, logo)

        {:ok,
         socket
         |> assign(:page_title, invoice.invoice_number)
         |> assign(:active_nav, :invoices)
         |> assign(:invoice, invoice)
         |> assign(:payable_amount, Payments.payable_amount(invoice))
         |> assign(
           :quotation,
           invoice.quotation_id && Quotations.get_quotation(invoice.quotation_id)
         )
         # Archived too: an issued invoice keeps the values it was issued with.
         |> assign(
           :custom_definitions,
           CustomFields.list_definitions("invoice", archived: :include)
         )
         |> assign(:doc, doc)
         |> assign(:accent, accent)
         |> assign(:logo, logo)
         |> assign(:extras, extras)
         |> assign(:e_way_bill, EWayBills.live_bill_for_invoice(invoice.id))
         |> assign(:gst_tools?, gst_tools?(socket.assigns.current_scope, invoice))
         |> assign(:ewb_defaults, Settings.get_organization())
         |> assign(:show_qr_modal, false)
         |> assign(:cancel_irn_form, nil)
         |> assign(:cn_creditable, 0)
         |> assign(:cn_definitions, CustomFields.active_definitions("credit_note"))
         |> assign_cn_form(CreditNote.changeset(%CreditNote{}, %{}))}
    end
  end

  # Queued: the IRP is slow and failures need retrying.
  def handle_event("generate_einvoice", _params, socket) do
    invoice = socket.assigns.invoice

    case Invoices.queue_einvoice(invoice) do
      {:ok, :queued} ->
        message =
          if IRPClient.live?(),
            do: "Registering #{invoice.invoice_number} with the IRP…",
            else:
              "Creating a demo IRN for #{invoice.invoice_number}. " <>
                "Demo mode: it will not be registered with the IRP."

        {:noreply,
         socket
         |> put_flash(:info, message)
         |> refresh_invoice()}

      {:ok, :already_registered} ->
        {:noreply, put_flash(socket, :info, "This invoice already has an IRN.")}

      {:error, :gst_only} ->
        {:noreply, put_flash(socket, :error, Tax.gst_only_message(:e_invoice))}

      # The action is hidden for these, but a page loaded earlier can still send it.
      {:error, {:einvoice_ineligible, message}} ->
        {:noreply, put_flash(socket, :error, message)}

      {:error, reason} ->
        {:noreply,
         put_flash(socket, :error, "Could not queue the E-Invoice: #{ErrorMessages.text(reason)}")}
    end
  end

  def handle_event("send_email", _params, socket) do
    invoice = socket.assigns.invoice

    case InvoiceNotifier.deliver_invoice_pdf_async(invoice.client_email, invoice) do
      {:ok, delivery} ->
        {:noreply,
         put_flash(
           socket,
           :info,
           "Invoice #{invoice.invoice_number} queued for delivery to #{delivery.to_email}."
         )}

      {:error, :invalid_recipient} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "This invoice has no valid client email address to send to."
         )}

      {:error, reason} ->
        {:noreply,
         put_flash(socket, :error, "Could not queue the email: #{ErrorMessages.text(reason)}")}
    end
  end

  def handle_event("generate_ewb", params, socket) do
    case EWayBills.generate_e_way_bill(socket.assigns.invoice, params) do
      {:ok, bill} ->
        {:noreply,
         socket
         |> put_flash(:info, "E-Way Bill #{bill.ewb_number} generated successfully!")
         |> assign(:e_way_bill, bill)
         |> assign(:show_ewb_modal, false)}

      {:error, :already_issued} ->
        {:noreply,
         socket
         |> put_flash(:error, "This invoice already carries a live e-way bill.")
         |> assign(:e_way_bill, EWayBills.live_bill_for_invoice(socket.assigns.invoice.id))
         |> assign(:show_ewb_modal, false)}

      {:error, :cancelled} ->
        {:noreply,
         put_flash(socket, :error, "A cancelled invoice cannot be given an e-way bill.")}

      {:error, :gst_only} ->
        {:noreply,
         socket
         |> put_flash(:error, Tax.gst_only_message(:e_way_bills))
         |> assign(:show_ewb_modal, false)}

      {:error, reason} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Could not generate the e-way bill: #{ErrorMessages.text(reason)}"
         )}
    end
  end

  def handle_event("generate_payment_link", _params, socket) do
    case QuantumBilling.Payments.generate_payment_link(socket.assigns.invoice) do
      {:ok, _updated_invoice} ->
        {:noreply,
         socket
         |> put_flash(:info, "Razorpay / UPI Payment link generated successfully!")
         |> refresh_invoice()}

      {:error, :unsupported_currency} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           QuantumBilling.Payments.unavailable_message(socket.assigns.invoice)
         )}

      {:error, :cancelled} ->
        {:noreply, put_flash(socket, :error, "A cancelled invoice cannot be paid online.")}

      {:error, :credited} ->
        {:noreply,
         put_flash(socket, :error, "Credit notes already cover this invoice; nothing is owed.")}

      {:error, :already_paid} ->
        {:noreply, put_flash(socket, :error, "This invoice is already paid.")}

      {:error, reason} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Could not create the payment link: #{ErrorMessages.text(reason)}"
         )}
    end
  end

  def handle_event("issue_credit_note", params, socket) do
    # Custom inputs are named credit_note[custom_fields][key].
    params =
      case params do
        %{"credit_note" => %{"custom_fields" => values}} ->
          Map.put(params, "custom_fields", values)

        _other ->
          params
      end

    case CreditNotes.create_credit_note_for_invoice(socket.assigns.invoice, params) do
      {:ok, cn} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{cn.note_type} Note #{cn.note_number} issued successfully!")
         |> assign(:show_cn_modal, false)
         |> assign_cn_form(CreditNote.changeset(%CreditNote{}, %{}))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> put_flash(:error, cn_error_message(changeset))
         |> assign_creditable()
         |> assign_cn_form(changeset)}

      {:error, reason} ->
        {:noreply,
         put_flash(socket, :error, "Could not issue the note: #{ErrorMessages.text(reason)}")}
    end
  end

  def handle_event("toggle_qr_modal", _params, socket) do
    {:noreply, assign(socket, :show_qr_modal, !socket.assigns.show_qr_modal)}
  end

  def handle_event("toggle_ewb_modal", _params, socket) do
    {:noreply, assign(socket, :show_ewb_modal, !Map.get(socket.assigns, :show_ewb_modal, false))}
  end

  def handle_event("toggle_cn_modal", _params, socket) do
    show? = !Map.get(socket.assigns, :show_cn_modal, false)
    socket = assign(socket, :show_cn_modal, show?)

    {:noreply, if(show?, do: assign_creditable(socket), else: socket)}
  end

  def handle_event("open_cancel_irn", _params, socket) do
    {:noreply, assign(socket, :cancel_irn_form, cancel_irn_form())}
  end

  def handle_event("close_cancel_irn", _params, socket) do
    {:noreply, assign(socket, :cancel_irn_form, nil)}
  end

  def handle_event("cancel_einvoice", %{"cancel_irn" => params}, socket) do
    %{"reason_code" => code, "remarks" => remarks} = params
    opts = [user_id: socket.assigns.current_scope.user.id]

    case Invoices.cancel_e_invoice(socket.assigns.invoice, code, remarks, opts) do
      {:ok, cancelled} ->
        {:noreply,
         socket
         |> refresh_invoice()
         |> assign(:cancel_irn_form, nil)
         |> put_flash(:info, irn_cancelled_message(cancelled))}

      # The form's own mistakes keep it open, with what was typed.
      {:error, reason}
      when reason in [
             :invalid_cancellation_reason,
             :blank_cancellation_remarks,
             :cancellation_remarks_too_long
           ] ->
        {:noreply,
         socket
         |> assign(:cancel_irn_form, cancel_irn_form(params))
         |> put_flash(:error, cancel_irn_error(reason))}

      {:error, reason} ->
        {:noreply,
         socket
         |> refresh_invoice()
         |> assign(:cancel_irn_form, nil)
         |> put_flash(:error, cancel_irn_error(reason))}
    end
  end

  def handle_info({:invoice_changed, %{id: id}}, socket) do
    if id == socket.assigns.invoice.id do
      {:noreply, refresh_invoice(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp refresh_invoice(socket) do
    case Invoices.get_invoice(socket.assigns.invoice.id) do
      nil ->
        socket

      invoice ->
        {doc, accent, logo} = Templates.document_for(invoice)
        {logo, extras} = inline_images(invoice, doc, logo)

        socket
        |> assign(:invoice, invoice)
        |> assign(:payable_amount, Payments.payable_amount(invoice))
        |> assign(:doc, doc)
        |> assign(:accent, accent)
        |> assign(:logo, logo)
        |> assign(:extras, extras)
    end
  end

  # Images are inlined, as on the PDF: an `/uploads` request after a session timeout would break.
  defp inline_images(invoice, doc, logo) do
    {InvoicePdfGenerator.inline_logo(logo), Extras.build(invoice, doc, inline: true)}
  end

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active_nav={@active_nav}
      notifications={@notifications}
      unread_count={@unread_count}
    >
      <nav class="mb-2 flex items-center gap-1.5 text-xs text-base-content/45" aria-label="Breadcrumb">
        <.link navigate={~p"/invoices"} class="hover:text-base-content">Invoices</.link>
        <.icon name="hero-chevron-right" class="size-3" />
        <span class="text-base-content/60">{@invoice.invoice_number}</span>
      </nav>

      <.header>
        {@invoice.invoice_number}
        <:subtitle>
          {@invoice.invoice_type}
          <.link
            :if={@quotation}
            id="invoice-quotation-link"
            navigate={~p"/quotations/#{@quotation}"}
            class="ml-2 inline-flex items-center gap-1 rounded-md bg-violet-500/10 px-2 py-0.5 text-xs font-medium text-violet-700 transition-colors hover:bg-violet-500/20 dark:text-violet-300"
          >
            <.icon name="hero-clipboard-document-list" class="size-3.5" />
            From quotation {@quotation.number}
          </.link>
        </:subtitle>

        <:actions>
          <button
            id="invoice-actions-toggle"
            type="button"
            phx-click={show_drawer()}
            aria-controls="invoice-actions-drawer"
            class={action_button_class()}
          >
            <.icon name="hero-bars-3-bottom-right" class="size-4" /> Actions
          </button>
        </:actions>
      </.header>

      <div class="mb-6 space-y-3">
        <div
          :if={@invoice.irn && !Invoice.demo_irn?(@invoice) && !Invoice.irn_cancelled?(@invoice)}
          id="irn-panel"
          class="rounded-xl border border-emerald-500/30 bg-emerald-500/10 p-4"
        >
          <div class="flex flex-col sm:flex-row sm:items-center justify-between gap-4">
            <div class="space-y-1">
              <div class="flex flex-wrap items-center gap-2">
                <span class="inline-flex items-center gap-1 rounded-md bg-emerald-600 px-2 py-0.5 text-xs font-bold text-white">
                  <.icon name="hero-check-badge" class="size-3.5" /> E-Invoice Verified (IRP)
                </span>
                <.portal_mode_badge id="irn-mode-badge" mode="live" />
                <span class="text-xs text-base-content/60">
                  Ack No: <strong class="text-base-content">{@invoice.ack_number}</strong>
                </span>
              </div>

              <p class="font-mono text-xs text-emerald-400 break-all">
                IRN: {@invoice.irn}
              </p>
            </div>

            <button
              :if={@invoice.signed_qr_code}
              type="button"
              phx-click="toggle_qr_modal"
              class="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-lg border border-emerald-500/40 text-xs font-medium hover:bg-emerald-500/20"
            >
              <.icon name="hero-qr-code" class="size-4" /> View Signed QR Code
            </button>
          </div>
        </div>
        <%!-- A demo IRN looks exactly like a real one; this panel must not. --%>
        <div
          :if={Invoice.demo_irn?(@invoice) && !Invoice.irn_cancelled?(@invoice)}
          id="demo-irn-panel"
          class="rounded-xl border border-amber-500/40 bg-amber-500/10 p-4"
        >
          <div class="flex flex-col sm:flex-row sm:items-center justify-between gap-4">
            <div class="space-y-1">
              <div class="flex flex-wrap items-center gap-2">
                <span class="inline-flex items-center gap-1 rounded-md bg-amber-600 px-2 py-0.5 text-xs font-bold text-white">
                  <.icon name="hero-beaker" class="size-3.5" /> Demo IRN – not registered with the IRP
                </span>
                <.portal_mode_badge id="irn-mode-badge" mode="demo" />
              </div>

              <p class="text-xs text-base-content/70">
                Generated locally in demo mode. This invoice has not been reported to the
                government; configure live IRP access to register it.
              </p>

              <p class="font-mono text-xs text-base-content/50 break-all">
                Demo IRN: {@invoice.irn}
              </p>
            </div>

            <button
              :if={@invoice.signed_qr_code}
              type="button"
              phx-click="toggle_qr_modal"
              class="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-lg border border-amber-500/40 text-xs font-medium hover:bg-amber-500/20"
            >
              <.icon name="hero-qr-code" class="size-4" /> View Demo QR Code
            </button>
          </div>
        </div>

        <div
          :if={Invoice.irn_cancelled?(@invoice)}
          id="irn-cancelled-panel"
          class="rounded-xl border border-rose-500/40 bg-rose-500/10 p-4"
        >
          <div class="space-y-1">
            <div class="flex flex-wrap items-center gap-2">
              <span class="inline-flex items-center gap-1 rounded-md bg-rose-600 px-2 py-0.5 text-xs font-bold text-white">
                <.icon name="hero-x-circle" class="size-3.5" /> e-Invoice Cancelled
              </span>
              <span class="text-xs text-base-content/60">
                Reason:
                <strong class="text-base-content">{Invoice.irn_cancellation_label(
                  @invoice.irn_cancellation_reason
                )}</strong>
                <span :if={@invoice.irn_cancelled_at} class="ml-2">
                  on {Calendar.strftime(@invoice.irn_cancelled_at, "%d %b %Y, %H:%M UTC")}
                </span>
              </span>
            </div>
            <p class="font-mono text-xs text-rose-400 break-all">
              IRN: {@invoice.irn}
            </p>
            <p :if={@invoice.irn_cancellation_remarks} class="text-xs text-base-content/70">
              Remarks: {@invoice.irn_cancellation_remarks}
            </p>
          </div>
        </div>

        <div
          :if={@e_way_bill}
          class="rounded-xl border border-cyan-500/30 bg-cyan-500/10 p-4"
        >
          <div class="flex flex-col sm:flex-row sm:items-center justify-between gap-4">
            <div class="space-y-1">
              <div class="flex flex-wrap items-center gap-2">
                <span class="inline-flex items-center gap-1 rounded-md bg-cyan-600 px-2 py-0.5 text-xs font-bold text-white">
                  <.icon name="hero-truck" class="size-3.5" /> {if EWayBill.demo?(@e_way_bill),
                    do: "Demo E-Way Bill",
                    else: "E-Way Bill Generated"}
                </span>
                <.portal_mode_badge id="ewb-mode-badge" mode={@e_way_bill.portal_mode} />
                <span class="text-xs text-base-content/60">
                  Vehicle:
                  <strong class="text-base-content">{@e_way_bill.vehicle_number || "—"}</strong>
                  | Distance:
                  <strong class="text-base-content">
                    {if @e_way_bill.distance_km, do: "#{@e_way_bill.distance_km} km", else: "—"}
                  </strong>
                </span>
              </div>

              <p class="font-mono text-xs text-cyan-400 break-all">
                EWB No: {@e_way_bill.ewb_number}
              </p>
            </div>

            <div class="flex flex-wrap items-center gap-2">
              <.link
                href={~p"/e-way-bills/#{@e_way_bill.id}/print"}
                target="_blank"
                class={secondary_button_class()}
              >
                <.icon name="hero-document-text" class="size-4" /> View E-Way Bill
              </.link>

              <.link
                href={~p"/e-way-bills/#{@e_way_bill.id}/print/download"}
                class={secondary_button_class()}
              >
                <.icon name="hero-arrow-down-tray" class="size-4" /> Download
              </.link>
            </div>
          </div>
        </div>

        <div
          :if={
            (@invoice.razorpay_payment_url || @invoice.razorpay_payment_link_id) &&
              Payments.open_for_payment?(@invoice) && Payments.online_payable?(@invoice) &&
              !Payments.current_payment_link?(@invoice, @payable_amount)
          }
          id="stale-payment-link"
          class="rounded-xl border border-warning/30 bg-warning/5 p-4 flex flex-col sm:flex-row sm:items-center justify-between gap-3 text-sm"
        >
          <p>
            The amount due is now {money(@payable_amount, @invoice.currency)}, so the Razorpay
            link for the old amount is no longer offered. A new link replaces it, and the old
            one is cancelled in Razorpay.
          </p>
          <button
            id="replace-payment-link"
            type="button"
            phx-click="generate_payment_link"
            phx-disable-with="Creating…"
            class="inline-flex shrink-0 items-center gap-1.5 rounded-field bg-primary px-3 py-1.5 text-xs font-semibold text-primary-content transition hover:opacity-90 active:scale-[0.98] focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
          >
            <.icon name="hero-arrow-path" class="size-4" /> New link for the balance
          </button>
        </div>

        <div
          :if={
            @invoice.razorpay_payment_url && @invoice.status != "Cancelled" &&
              Payments.current_payment_link?(@invoice, @payable_amount)
          }
          id="payment-link"
          class="rounded-xl border border-blue-500/30 bg-blue-500/10 p-4 flex flex-col sm:flex-row sm:items-center justify-between gap-4"
        >
          <div class="space-y-1">
            <div class="flex items-center gap-2">
              <span class="inline-flex items-center gap-1 rounded-md bg-blue-600 px-2 py-0.5 text-xs font-bold text-white">
                <.icon name="hero-qr-code" class="size-3.5" /> UPI & Card Payment Active
              </span>

              <span :if={@invoice.status == "Paid"} class="badge badge-success text-xs">
                Payment Received ({# {@invoice.razorpay_payment_id}})
              </span>
            </div>

            <p
              :if={QuantumBilling.Payments.safe_payment_url(@invoice.razorpay_payment_url)}
              class="text-xs text-base-content/70"
            >
              Payment URL:
              <a
                id="payment-link-url"
                href={QuantumBilling.Payments.safe_payment_url(@invoice.razorpay_payment_url)}
                target="_blank"
                rel="noopener noreferrer"
                class="text-blue-400 underline font-mono"
              >{@invoice.razorpay_payment_url}</a>
              <button
                id="copy-payment-link"
                type="button"
                phx-hook=".CopyPaymentLink"
                data-target="payment-link-url"
                aria-label="Copy payment link"
                class="ml-2 inline-flex items-center gap-1 rounded-field border border-base-300 px-2 py-1 text-xs font-medium text-base-content hover:bg-base-200 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
              >
                <.icon name="hero-clipboard-document" class="size-4" />
                <span data-label aria-live="polite">Copy</span>
              </button>
            </p>
          </div>
        </div>
      </div>

      <%!-- A portrait A4 sheet on a desk; aspect-ratio is only a minimum, so a long invoice grows downward. The id lets tests target the document rather than the notification bell. --%>
      <.card
        :if={any_values?(@custom_definitions, @invoice.custom_fields)}
        id="invoice-custom-fields"
        class="mb-3"
      >
        <h2 class="mb-3 text-sm font-semibold tracking-tight">Details</h2>

        <.custom_details
          id="invoice-custom-values"
          definitions={@custom_definitions}
          values={@invoice.custom_fields}
          currency={@invoice.currency}
          class="grid grid-cols-1 gap-x-6 gap-y-3 sm:grid-cols-2 lg:grid-cols-4"
        />
      </.card>

      <div id="invoice-sheet-desk" class="rounded-box bg-base-200 p-3 sm:p-8">
        <div
          id="invoice-document"
          class="mx-auto w-full bg-white p-4 text-black shadow-xl ring-1 ring-black/5 sm:p-[12mm]"
          style={Renderer.paper_style(@doc.page)}
        >
          <Renderer.stylesheet doc={@doc} />
          <Renderer.document
            doc={@doc}
            invoice={@invoice}
            accent={@accent}
            logo={@logo}
            extras={@extras}
          />
        </div>
      </div>
      <.actions_drawer invoice={@invoice} e_way_bill={@e_way_bill} gst_tools={@gst_tools?} />
      <div
        :if={@show_qr_modal}
        class="fixed inset-0 z-50 flex items-center justify-center bg-black/60 p-4"
      >
        <div class="w-full max-w-lg rounded-2xl border border-base-300 bg-base-100 p-6 shadow-2xl space-y-4 max-h-[90vh] overflow-y-auto">
          <div class="flex items-center justify-between border-b border-base-200 pb-3">
            <div>
              <h3 class="text-base font-bold">QR Codes & Payments</h3>

              <p class="text-xs text-base-content/60">
                Invoice {@invoice.invoice_number} &bull; Total Due:
                <strong class="text-emerald-600 dark:text-emerald-400">{money(
                  @invoice.grand_total,
                  @invoice.currency
                )}</strong>
              </p>
            </div>

            <button
              type="button"
              phx-click="toggle_qr_modal"
              class="text-base-content/50 hover:text-base-content"
            >
              <.icon name="hero-x-mark" class="size-5" />
            </button>
          </div>

          <div class="p-4 bg-base-200/50 rounded-xl border border-base-200 flex flex-col items-center justify-center space-y-3">
            <h4 class="text-xs font-bold uppercase tracking-wider text-base-content/70">
              Instant UPI Payment QR
            </h4>

            <.upi_qr
              invoice={@invoice}
              size_class="w-48 h-48"
              caption={"Scan with GPay, PhonePe, Paytm, BHIM or any UPI app to pay #{money(@payable_amount, @invoice.currency)}"}
              caption_class="mt-2 text-xs text-center font-medium text-base-content/80"
            />
          </div>

          <div
            :if={
              @invoice.signed_qr_code && !Invoice.demo_irn?(@invoice) &&
                !Invoice.irn_cancelled?(@invoice)
            }
            class="p-4 bg-emerald-500/10 border border-emerald-500/30 rounded-xl space-y-3"
          >
            <div class="flex items-center justify-between">
              <h4 class="text-xs font-bold uppercase tracking-wider text-emerald-600 dark:text-emerald-400">
                Government E-Invoice Verified QR
              </h4>
              <span class="badge badge-emerald text-2xs font-mono">IRN Verified</span>
            </div>

            <div class="w-36 h-36 mx-auto bg-white p-2 rounded-lg border border-emerald-500/20 shadow-sm">
              {raw(QRCode.generate_svg(@invoice.signed_qr_code))}
            </div>

            <div class="p-2 bg-base-100 rounded text-2xs font-mono break-all max-h-24 overflow-y-auto text-base-content/70 border border-base-200">
              {@invoice.signed_qr_code}
            </div>
          </div>

          <div
            :if={
              @invoice.signed_qr_code && Invoice.demo_irn?(@invoice) &&
                !Invoice.irn_cancelled?(@invoice)
            }
            id="demo-qr-panel"
            class="p-4 bg-amber-500/10 border border-amber-500/40 rounded-xl space-y-3"
          >
            <div class="flex items-center justify-between gap-2">
              <h4 class="text-xs font-bold uppercase tracking-wider text-amber-700 dark:text-amber-400">
                Demo QR – not verifiable
              </h4>
              <.portal_mode_badge mode="demo" compact />
            </div>

            <p class="text-2xs text-base-content/70">
              Simulated in demo mode. Government apps will not verify this code.
            </p>

            <div class="w-36 h-36 mx-auto bg-white p-2 rounded-lg border border-amber-500/30 shadow-sm">
              {raw(QRCode.generate_svg(@invoice.signed_qr_code))}
            </div>

            <div class="p-2 bg-base-100 rounded text-2xs font-mono break-all max-h-24 overflow-y-auto text-base-content/70 border border-base-200">
              {@invoice.signed_qr_code}
            </div>
          </div>

          <button
            type="button"
            phx-click="toggle_qr_modal"
            class="w-full py-2.5 bg-base-200 hover:bg-base-300 rounded-xl text-xs font-semibold"
          >
            Close
          </button>
        </div>
      </div>

      <div
        :if={Map.get(assigns, :show_ewb_modal, false)}
        class="fixed inset-0 z-50 flex items-center justify-center bg-black/60 p-4"
      >
        <div class="w-full max-w-md rounded-2xl border border-base-300 bg-base-100 p-6 shadow-2xl space-y-4">
          <div class="flex items-center justify-between border-b border-base-200 pb-3">
            <h3 class="text-base font-bold">Generate Government E-Way Bill</h3>

            <button
              type="button"
              phx-click="toggle_ewb_modal"
              class="text-base-content/50 hover:text-base-content"
            >
              <.icon name="hero-x-mark" class="size-5" />
            </button>
          </div>

          <%!-- No sample vehicle or distance prefilled: these go straight to the NIC portal. Transporter and mode come from saved defaults. --%>
          <form phx-submit="generate_ewb" class="space-y-3">
            <div>
              <label class="block text-xs font-semibold mb-1">Distance (in KM)</label>
              <input
                type="number"
                name="distance_km"
                min="1"
                max="4000"
                placeholder="Road distance to the delivery address"
                class="input input-bordered w-full text-xs"
                required
              />
            </div>

            <div>
              <label class="block text-xs font-semibold mb-1">Vehicle Number</label>
              <input
                type="text"
                name="vehicle_number"
                placeholder="e.g. MH12AB1234"
                class="input input-bordered w-full text-xs uppercase"
                required
              />
            </div>

            <div>
              <label class="block text-xs font-semibold mb-1">Transporter ID (GSTIN)</label>
              <input
                type="text"
                name="transporter_id"
                value={@ewb_defaults.ewb_transporter_id}
                placeholder="15-digit GSTIN of the transporter"
                class="input input-bordered w-full text-xs uppercase"
              />
            </div>

            <div>
              <label class="block text-xs font-semibold mb-1">Mode of Transport</label>
              <select name="mode_of_transport" class="select select-bordered w-full text-xs">
                <option
                  :for={mode <- ~w(Road Rail Air Ship)}
                  value={mode}
                  selected={mode == (@ewb_defaults.ewb_transport_mode || "Road")}
                >
                  {mode}
                </option>
              </select>
            </div>

            <div class="flex justify-end gap-2 pt-3 border-t border-base-200">
              <button type="button" phx-click="toggle_ewb_modal" class="btn btn-sm btn-ghost">Cancel</button>
              <button type="submit" phx-disable-with="Generating…" class="btn btn-sm btn-primary">Generate EWB</button>
            </div>
          </form>
        </div>
      </div>

      <div
        :if={Map.get(assigns, :show_cn_modal, false)}
        class="fixed inset-0 z-50 flex items-center justify-center bg-black/60 p-4"
      >
        <div class="w-full max-w-md rounded-2xl border border-base-300 bg-base-100 p-6 shadow-2xl space-y-4">
          <div class="flex items-center justify-between border-b border-base-200 pb-3">
            <h3 class="text-base font-bold">Issue Credit / Debit Note</h3>

            <button
              type="button"
              phx-click="toggle_cn_modal"
              class="text-base-content/50 hover:text-base-content"
            >
              <.icon name="hero-x-mark" class="size-5" />
            </button>
          </div>

          <p
            id="cn-allowance"
            class={[
              "flex items-start gap-2 rounded-xl px-3 py-2 text-xs",
              if(@cn_creditable > 0,
                do: "bg-info/10 text-info",
                else: "bg-base-200 text-base-content/70"
              )
            ]}
          >
            <.icon name="hero-information-circle" class="size-4 shrink-0" />
            <span :if={@cn_creditable > 0}>
              Up to
              <strong>{currency_symbol(@invoice.currency)}{money_input(
                @cn_creditable,
                @invoice.currency
              )}</strong>
              can still be credited on this invoice.
            </span>

            <span :if={@cn_creditable == 0}>
              Fully credited. Only a debit note can be issued.
            </span>
          </p>

          <form id="credit-note-form" phx-submit="issue_credit_note" class="space-y-3">
            <div>
              <label class="block text-xs font-semibold mb-1">Note Type</label>
              <select name="note_type" class="select select-bordered w-full text-xs">
                <option value="Credit" selected={@cn_creditable > 0}>Credit Note (CN)</option>

                <option value="Debit" selected={@cn_creditable == 0}>Debit Note (DN)</option>
              </select>
            </div>

            <div>
              <label class="block text-xs font-semibold mb-1">Reason for Issue</label>
              <input
                type="text"
                name="reason"
                placeholder="e.g. Price adjustment, discount, goods returned"
                class="input input-bordered w-full text-xs"
                required
              />
            </div>

            <div>
              <label class="block text-xs font-semibold mb-1">Grand Total Amount ({currency_symbol(
                @invoice.currency
              )})</label>
              <input
                type="number"
                name="grand_total"
                min="0"
                step={QuantumBilling.Currency.step(@invoice.currency)}
                value={
                  money_input(
                    if(@cn_creditable > 0, do: @cn_creditable, else: @invoice.grand_total),
                    @invoice.currency
                  )
                }
                class="input input-bordered w-full text-xs"
                required
              />
            </div>

            <.custom_inputs
              :if={@cn_definitions != []}
              form={@cn_form}
              definitions={@cn_definitions}
              class="grid grid-cols-1 gap-3 border-t border-base-200 pt-3 sm:grid-cols-2"
            />
            <div class="flex justify-end gap-2 pt-3 border-t border-base-200">
              <button type="button" phx-click="toggle_cn_modal" class="btn btn-sm btn-ghost">Cancel</button>
              <button type="submit" phx-disable-with="Issuing…" class="btn btn-sm btn-warning">Issue Note</button>
            </div>
          </form>
        </div>
      </div>

      <div
        :if={@cancel_irn_form}
        id="cancel-irn-modal"
        class="fixed inset-0 z-50 flex items-center justify-center bg-black/60 p-4"
      >
        <div class="w-full max-w-md rounded-2xl border border-base-300 bg-base-100 p-6 shadow-2xl space-y-4">
          <div class="flex items-center justify-between border-b border-base-200 pb-3">
            <h3 class="text-base font-bold text-error flex items-center gap-2">
              <.icon name="hero-exclamation-triangle" class="size-5" /> Cancel e-Invoice (IRN)
            </h3>
            <button
              type="button"
              phx-click="close_cancel_irn"
              class="text-base-content/50 transition-colors hover:text-base-content"
              aria-label="Close"
            >
              <.icon name="hero-x-mark" class="size-5" />
            </button>
          </div>

          <p class="text-xs text-base-content/70">
            An IRN can only be cancelled within <strong>24 hours</strong>
            of registration (Rule 48(4), CGST Rules). This cancels the invoice too, and
            the IRP won't accept this invoice number again.
          </p>
          <p :if={Invoice.demo_irn?(@invoice)} class="text-xs text-base-content/70">
            This is a demo IRN that was never registered with the IRP, so nothing is sent there.
          </p>

          <.form
            for={@cancel_irn_form}
            id="cancel-irn-form"
            phx-submit="cancel_einvoice"
            class="space-y-3"
          >
            <.input
              field={@cancel_irn_form[:reason_code]}
              type="select"
              label="Cancellation reason"
              prompt="Choose a reason"
              options={
                Enum.map(Invoice.irn_cancellation_reasons(), fn {code, label} -> {label, code} end)
              }
              required
            />

            <.input
              field={@cancel_irn_form[:remarks]}
              type="text"
              label="Remarks"
              maxlength="100"
              placeholder="Sent to the IRP (up to 100 characters)"
              required
            />

            <div class="flex justify-end gap-2 pt-3 border-t border-base-200">
              <button
                type="button"
                phx-click="close_cancel_irn"
                class="inline-flex h-8 items-center rounded-lg border border-base-300 px-3 text-xs font-medium transition-colors hover:bg-base-200"
              >
                Back
              </button>
              <button
                type="submit"
                id="cancel-irn-submit"
                phx-disable-with="Cancelling…"
                class="inline-flex h-8 items-center rounded-lg bg-rose-600 px-3 text-xs font-semibold text-white transition-colors hover:bg-rose-700"
              >
                Cancel IRN
              </button>
            </div>
          </.form>
        </div>
      </div>
    </Layouts.app>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".CopyPaymentLink">
      export default {
        mounted() {
          this.handleCopy = async () => {
            const source = document.getElementById(this.el.dataset.target)
            const label = this.el.querySelector("[data-label]")

            if (!source || !label || !navigator.clipboard || !navigator.clipboard.writeText) return

            try {
              await navigator.clipboard.writeText(source.textContent.trim())
              label.textContent = "Copied"
              clearTimeout(this.copyTimeout)
              this.copyTimeout = setTimeout(() => {
                label.textContent = "Copy"
              }, 2000)
            } catch (_error) {
              // Keep the payment URL available for manual selection.
            }
          }

          this.el.addEventListener("click", this.handleCopy)
        },
        destroyed() {
          this.el.removeEventListener("click", this.handleCopy)
          clearTimeout(this.copyTimeout)
        }
      }
    </script>
    """
  end

  # IRN and e-way bills are India GST: off for a VAT business or a VAT invoice.
  defp gst_tools?(scope, invoice), do: not Scope.vat?(scope) and invoice.tax_regime != "vat"

  # Read when the modal opens, so it counts notes issued since the page loaded.
  defp assign_creditable(socket),
    do: assign(socket, :cn_creditable, CreditNotes.creditable(socket.assigns.invoice))

  # The modal's plain inputs show no field errors, so the flash names the problem.
  defp cn_error_message(changeset) do
    errors = changeset.errors

    cond do
      # The number comes from Settings, not the form.
      Keyword.has_key?(errors, :note_number) ->
        "The note number would break GST's 16-character limit. Shorten the note prefix or padding in Settings → Invoice."

      Keyword.has_key?(errors, :invoice_id) ->
        "This invoice #{error_text(changeset, :invoice_id)}."

      Keyword.has_key?(errors, :grand_total) ->
        "The amount #{error_text(changeset, :grand_total)}."

      true ->
        "Please fix the highlighted fields before issuing the note."
    end
  end

  defp error_text(changeset, field) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Map.fetch!(field)
    |> List.first()
  end

  defp cancel_irn_form(params \\ %{"reason_code" => "", "remarks" => ""}),
    do: to_form(params, as: :cancel_irn, id: "cancel-irn")

  # Offered only when it can work. `Invoices.cancel_e_invoice/4` checks again
  # under the invoice's lock, credit and debit notes included.
  defp irn_cancellable?(invoice, e_way_bill) do
    is_binary(invoice.irn) and not Invoice.irn_cancelled?(invoice) and is_nil(e_way_bill) and
      invoice.status not in ["Paid", "Credited", "Cancelled", "Pending E-Invoice"] and
      Invoice.within_24_hour_irn_window?(invoice)
  end

  defp irn_cancelled_message(%Invoice{irn_mode: "demo"}),
    do: "Demo IRN cancelled. It was never registered with the IRP, so nothing was sent there."

  defp irn_cancelled_message(_invoice),
    do: "IRN cancelled on the IRP, and the invoice is now Cancelled."

  defp cancel_irn_error(:invalid_cancellation_reason), do: "Choose a cancellation reason."
  defp cancel_irn_error(:blank_cancellation_remarks), do: "Enter remarks for the IRP."

  defp cancel_irn_error(:cancellation_remarks_too_long),
    do: "The IRP accepts remarks of at most 100 characters."

  defp cancel_irn_error(:statutory_window_expired),
    do:
      "An IRN can only be cancelled within 24 hours of registration. Raise a credit note instead."

  defp cancel_irn_error(:live_e_way_bill),
    do: "Cancel the e-way bill first: an IRN can't be cancelled while an e-way bill uses it."

  defp cancel_irn_error(:has_notes),
    do: "This invoice has a credit or debit note. Cancel the note before cancelling the IRN."

  defp cancel_irn_error(:paid),
    do: "A paid invoice's IRN can't be cancelled. Raise a credit note instead."

  defp cancel_irn_error(:credited),
    do: "This invoice is fully credited; its credit notes already reverse it."

  defp cancel_irn_error(:already_cancelled), do: "This invoice is already cancelled."

  defp cancel_irn_error(:pending_einvoice),
    do: "The IRN request is still in progress. Try again once it finishes."

  defp cancel_irn_error(:no_irn), do: "This invoice has no IRN to cancel."
  defp cancel_irn_error(:not_found), do: "That invoice no longer exists."

  defp cancel_irn_error(:live_cancellation_unavailable),
    do:
      "This IRN is registered with the IRP, but live IRP access isn't set up on this server, " <>
        "so it can't be cancelled from here. Nothing was changed."

  defp cancel_irn_error(:irn_cancelled_unrecorded),
    do:
      "The IRP cancelled this IRN, but saving that here failed. Don't cancel it again; " <>
        "ask your administrator to check the server log."

  defp cancel_irn_error(message) when is_binary(message),
    do: "The IRN wasn't cancelled: #{message}"

  defp cancel_irn_error(reason), do: "The IRN wasn't cancelled (#{inspect(reason)})."

  defp assign_cn_form(socket, changeset),
    do: assign(socket, :cn_form, to_form(changeset, as: "credit_note", id: "cn-form"))

  attr :invoice, :map, required: true
  attr :e_way_bill, :map, default: nil
  attr :gst_tools, :boolean, default: true, doc: "whether IRN and e-way bill actions apply"

  # Every action on the invoice, in a panel that slides in from the right.
  # Opening and closing are client-only JS, so they survive LiveView patches.
  defp actions_drawer(assigns) do
    ~H"""
    <div
      id="invoice-actions-backdrop"
      class="fixed inset-0 z-40 hidden bg-black/40"
      phx-click={hide_drawer()}
      aria-hidden="true"
    />
    <aside
      id="invoice-actions-drawer"
      class="fixed inset-y-0 right-0 z-50 hidden w-full max-w-sm flex-col border-l border-base-300 bg-base-100 shadow-2xl"
      role="dialog"
      aria-modal="true"
      aria-labelledby="invoice-actions-title"
      phx-window-keydown={hide_drawer()}
      phx-key="Escape"
    >
      <div class="flex items-start justify-between gap-3 border-b border-base-300 px-4 py-3">
        <div class="min-w-0">
          <p class="text-xs font-medium uppercase tracking-wide text-base-content/45">
            Invoice actions
          </p>

          <h2 id="invoice-actions-title" class="truncate text-base font-semibold tracking-tight">
            {@invoice.invoice_number}
          </h2>

          <div id="invoice-actions-status" class="mt-1.5">
            <.status_badge status={@invoice.status} />
          </div>
        </div>

        <button
          id="invoice-actions-close"
          type="button"
          phx-click={hide_drawer()}
          class={row_action_class()}
          aria-label="Close actions"
        >
          <.icon name="hero-x-mark" class="size-5" />
        </button>
      </div>

      <div class="flex-1 space-y-4 overflow-y-auto p-3">
        <section
          :if={@gst_tools and (@invoice.status != "E-Invoice Generated" or is_nil(@e_way_bill))}
          id="drawer-gst-tools"
        >
          <h3 class={drawer_group_class()}>E-Invoice &amp; E-Way Bill</h3>

          <.drawer_item
            :if={
              @invoice.status != "E-Invoice Generated" and QuantumBilling.EInvoice.eligible?(@invoice)
            }
            id="drawer-generate-irn"
            icon="hero-bolt"
            label="1-Click Generate IRN"
            hint="Register this invoice with the IRP"
            phx-click={JS.push("generate_einvoice") |> hide_drawer()}
          />
          <.drawer_item
            :if={irn_cancellable?(@invoice, @e_way_bill)}
            id="drawer-cancel-irn"
            icon="hero-x-circle"
            label="Cancel e-Invoice (IRN)"
            hint="Allowed within 24 hours of registration"
            phx-click={JS.push("open_cancel_irn") |> hide_drawer()}
          />
          <.drawer_item
            :if={is_nil(@e_way_bill)}
            id="drawer-generate-ewb"
            icon="hero-truck"
            label="Generate E-Way Bill"
            hint="Vehicle and distance for the consignment"
            phx-click={JS.push("toggle_ewb_modal") |> hide_drawer()}
          />
        </section>

        <section>
          <h3 class={drawer_group_class()}>Payments</h3>

          <.drawer_item
            :if={
              !@invoice.razorpay_payment_url and QuantumBilling.Payments.open_for_payment?(@invoice) and
                QuantumBilling.Payments.online_payable?(@invoice)
            }
            id="drawer-payment-link"
            icon="hero-qr-code"
            label="Razorpay / UPI Link"
            hint="Create a payment link for the client"
            phx-click={JS.push("generate_payment_link") |> hide_drawer()}
          />
          <.drawer_item
            :if={@invoice.status != "Cancelled"}
            id="drawer-credit-note"
            icon="hero-document-duplicate"
            label="Issue Credit/Debit Note"
            hint="Adjust the value of this invoice"
            phx-click={JS.push("toggle_cn_modal") |> hide_drawer()}
          />
        </section>

        <section>
          <h3 class={drawer_group_class()}>Share</h3>

          <.drawer_item
            id="drawer-public-link"
            icon="hero-globe-alt"
            label="Public Portal Link"
            hint="Opens the client's view in a new tab"
            trailing="hero-arrow-top-right-on-square"
            href={QuantumBillingWeb.PublicInvoiceLive.path(@invoice)}
            target="_blank"
          />
          <.drawer_item
            id="drawer-send-email"
            icon="hero-paper-airplane"
            label="Send PDF via Email"
            hint="Email the invoice to the client"
            phx-click={JS.push("send_email") |> hide_drawer()}
          />
          <.drawer_item
            id="drawer-download-pdf"
            icon="hero-arrow-down-tray"
            label="Download PDF"
            hint="Save a print-ready copy"
            trailing="hero-arrow-down-tray"
            href={~p"/invoices/#{@invoice.id}/pdf/download"}
          />
        </section>
      </div>

      <div class="border-t border-base-300 p-3">
        <.link
          id="drawer-back"
          navigate={~p"/invoices"}
          class={[secondary_button_class(), "w-full justify-center"]}
        >
          <.icon name="hero-arrow-left" class="size-4" /> Back to Invoices
        </.link>
      </div>
    </aside>
    """
  end

  attr :id, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :hint, :string, default: nil
  attr :trailing, :string, default: "hero-chevron-right"
  attr :rest, :global, include: ~w(href navigate target)

  defp drawer_item(assigns) do
    ~H"""
    <%= if @rest[:href] || @rest[:navigate] do %>
      <.link id={@id} class={drawer_item_class()} {@rest}>
        <.drawer_item_body icon={@icon} label={@label} hint={@hint} trailing={@trailing} />
      </.link>
    <% else %>
      <button id={@id} type="button" class={drawer_item_class()} {@rest}>
        <.drawer_item_body icon={@icon} label={@label} hint={@hint} trailing={@trailing} />
      </button>
    <% end %>
    """
  end

  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :hint, :string, default: nil
  attr :trailing, :string, required: true

  defp drawer_item_body(assigns) do
    ~H"""
    <span class="flex size-9 shrink-0 items-center justify-center rounded-field bg-base-200 text-base-content/70 transition-colors group-hover:bg-base-300 group-hover:text-base-content">
      <.icon name={@icon} class="size-4" />
    </span>

    <span class="min-w-0 flex-1">
      <span class="block truncate text-sm font-medium">{@label}</span>
      <span :if={@hint} class="block truncate text-xs text-base-content/50">{@hint}</span>
    </span>

    <.icon
      name={@trailing}
      class="size-4 shrink-0 text-base-content/30 transition-transform duration-150 group-hover:translate-x-0.5 group-hover:text-base-content/60"
    />
    """
  end

  defp drawer_item_class do
    "group flex w-full items-center gap-3 rounded-field px-2.5 py-2 text-left transition-colors hover:bg-base-200 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/40"
  end

  defp drawer_group_class do
    "mb-1 px-2.5 text-[11px] font-semibold uppercase tracking-wide text-base-content/45"
  end

  defp show_drawer(js \\ %JS{}) do
    js
    |> JS.show(
      to: "#invoice-actions-backdrop",
      transition: {"transition-opacity ease-out duration-200", "opacity-0", "opacity-100"}
    )
    |> JS.show(
      to: "#invoice-actions-drawer",
      display: "flex",
      time: 200,
      transition:
        {"transition-transform ease-out duration-200", "translate-x-full", "translate-x-0"}
    )
    |> JS.focus_first(to: "#invoice-actions-drawer")
  end

  defp hide_drawer(js \\ %JS{}) do
    js
    |> JS.hide(
      to: "#invoice-actions-backdrop",
      transition: {"transition-opacity ease-in duration-150", "opacity-100", "opacity-0"}
    )
    |> JS.hide(
      to: "#invoice-actions-drawer",
      time: 150,
      transition:
        {"transition-transform ease-in duration-150", "translate-x-0", "translate-x-full"}
    )
  end
end
