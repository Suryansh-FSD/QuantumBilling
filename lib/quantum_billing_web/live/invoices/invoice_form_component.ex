defmodule QuantumBillingWeb.InvoiceFormComponent do
  @moduledoc """
  The invoice editor in the Invoices list's side panel, for new and saved
  invoices alike. The summary uses `Invoice.recalculate/1`, the same
  arithmetic that is stored.

  Picking a client, or typing its exact name, copies its details, which stay
  editable. An empty PAN is filled from the GSTIN. Under VAT each line picks
  one of the business's rates, place of supply is not asked, and the summary
  shows a row per rate.

  A draft saves as it goes, like a client:

    * a new invoice is written only once it is valid (client, date and a
      complete line), on the first field left after that, so it takes its
      financial-year number only then;
    * from then on each field left saves, and a leave that changed nothing
      writes nothing.

  An issued invoice, and a quotation being converted, save only when asked,
  as before: an issued one keeps its rules, and a conversion may need the
  changed total confirmed.

  Submitting saves. "Done" (`after=close`) closes the panel; otherwise the
  invoice opens.

  The parent hears `{__MODULE__, message}`: `{:created, invoice}` and
  `{:updated, invoice}` from autosave, and `{:done, invoice, :created | :saved}`.
  """
  use QuantumBillingWeb, :live_component

  import QuantumBillingWeb.CustomFieldComponents, only: [custom_fields_section: 1]
  import QuantumBillingWeb.DocumentFormComponents
  import QuantumBillingWeb.SettingsComponents, only: [toggle: 1]

  alias QuantumBilling.Clients
  alias QuantumBilling.Compliance
  alias QuantumBilling.CustomFields
  alias QuantumBilling.EWayBills.EWayBillForm
  alias QuantumBilling.GST
  alias QuantumBilling.Invoices
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Quotations
  alias QuantumBilling.Quotations.Quotation
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.Organization
  alias QuantumBilling.TaxRates
  alias QuantumBilling.Templates
  alias QuantumBillingWeb.DocumentForm
  alias QuantumBillingWeb.Format
  alias QuantumBillingWeb.HsnSuggestions

  @impl true
  def update(%{clear_hsn_notice: note}, socket),
    do: {:ok, HsnSuggestions.clear_notice(socket, note)}

  def update(%{invoice: invoice} = assigns, socket) do
    socket =
      socket
      |> assign(Map.drop(assigns, [:invoice, :from_quotation]))
      |> assign_settings()

    from_quotation = Map.get(assigns, :from_quotation)

    # The same record coming back (the URL patched to it after the create, or
    # the list reloaded) keeps what is being typed. A new one is the same only
    # from the same source: "+ Add New" beside an open conversion starts over,
    # so a plain-looking invoice never saves as quotation A's conversion.
    if same_record?(socket.assigns[:invoice], invoice) and
         same_source?(socket.assigns[:from_quotation], from_quotation, invoice) do
      {:ok, socket}
    else
      {:ok, init(socket, invoice, from_quotation)}
    end
  end

  defp same_record?(%Invoice{id: id}, %Invoice{id: id}), do: true
  defp same_record?(_held, _given), do: false

  defp same_source?(held, given, %Invoice{id: nil}), do: source_id(held) == source_id(given)
  defp same_source?(_held, _given, _saved), do: true

  defp source_id(%Quotation{id: id}), do: id
  defp source_id(_none), do: nil

  defp assign_settings(%{assigns: %{organization: _}} = socket), do: socket

  defp assign_settings(socket) do
    assign(socket,
      organization: Settings.get_organization(),
      custom_definitions: CustomFields.active_definitions("invoice"),
      item_definitions: CustomFields.active_definitions("invoice_item"),
      # Read-only: opening the form must not create a design.
      template_options:
        Enum.map(Templates.list_templates(), fn template -> {template.name, template.id} end)
    )
  end

  defp init(socket, %Invoice{id: nil}, from_quotation) do
    organization = socket.assigns.organization
    socket = socket |> assign(:from_quotation, from_quotation) |> assign(:status, :draft)

    socket =
      case from_quotation do
        %Quotation{} = quotation ->
          client = quotation.client_id && Clients.get_client(quotation.client_id)
          params = Quotations.invoice_params(quotation)

          socket
          |> DocumentForm.init_client_picker(params["client_id"], client)
          |> init_new(organization, params)
          |> assign(:currency, quotation.currency)

        nil ->
          socket |> DocumentForm.init_client_picker() |> init_new(organization, %{})
      end

    remember_saved(socket)
  end

  defp init(socket, %Invoice{} = invoice, _from_quotation) do
    client = invoice.client_id && Clients.get_client(invoice.client_id)

    socket
    |> assign(:from_quotation, nil)
    |> assign(:invoice, invoice)
    |> assign(:status, :saved)
    |> assign(:currency, invoice.currency || QuantumBilling.Currency.default())
    |> DocumentForm.init_client_picker(invoice.client_id, client)
    |> assign_tax(Invoice.vat?(invoice))
    |> assign_form(Invoices.change_invoice(invoice, missing_tax_ids(invoice, client)))
    |> remember_saved()
  end

  defp init_new(socket, organization, overrides) do
    today = Compliance.local_date()

    params =
      Map.merge(
        %{
          "invoice_date" => Date.to_iso8601(today),
          "payment_terms" => default_term(organization),
          "due_date" => Date.to_iso8601(Date.add(today, organization.invoice_due_days || 30)),
          "place_of_supply" => organization.state,
          "terms" => organization.invoice_terms,
          "items" => %{"0" => DocumentForm.blank_item(0)}
        },
        overrides
      )

    socket
    |> assign(:invoice, %Invoice{})
    |> assign(:currency, Organization.currency_code(organization))
    |> assign_tax(Organization.vat?(organization))
    |> assign_form(
      Invoices.change_invoice(%Invoice{}, params, preview_trusted(organization, %Invoice{}))
    )
  end

  # The rate picker offers active rates; an archived one stays listed for the lines using it.
  defp assign_tax(socket, vat?) do
    socket
    |> assign(:vat?, vat?)
    |> assign(:tax_rates, if(vat?, do: TaxRates.list_rates(archived: :include), else: []))
    |> HsnSuggestions.init(vat?)
  end

  # The company goes in as trusted, so the live preview splits the tax correctly;
  # the save takes its own snapshot. A new invoice also previews the business's
  # tax settings, which an existing one keeps from when it was created.
  defp preview_trusted(organization, %Invoice{id: nil}) do
    organization
    |> Invoices.company_snapshot()
    |> Map.merge(Organization.invoice_tax_snapshot(organization))
  end

  defp preview_trusted(organization, _invoice), do: Invoices.company_snapshot(organization)

  # Offers tax ids the client record can supply; saved only if the user saves.
  defp missing_tax_ids(%Invoice{tax_regime: "vat"} = invoice, client) do
    put_missing(%{}, "client_tax_number", invoice.client_tax_number, client && client.tax_number)
  end

  defp missing_tax_ids(%Invoice{} = invoice, client) do
    gstin = present(invoice.client_gstin) || present(client && client.gstin)

    pan =
      present(invoice.client_pan) || present(client && client.pan) || GST.pan_from_gstin(gstin)

    %{}
    |> put_missing("client_gstin", invoice.client_gstin, gstin)
    |> put_missing("client_pan", invoice.client_pan, pan)
  end

  defp put_missing(params, key, stored, found) do
    if present(stored) == nil and found != nil, do: Map.put(params, key, found), else: params
  end

  defp present(value), do: DocumentForm.present(value)

  @impl true
  def handle_event("search_clients", %{"value" => search}, socket) do
    {:noreply, DocumentForm.search_clients(socket, search)}
  end

  def handle_event("validate", %{"invoice" => params} = event, socket) do
    {params, socket} =
      params
      |> DocumentForm.match_typed_client(event["_target"], "invoice")
      |> DocumentForm.apply_client_choice(socket)

    params =
      params |> DocumentForm.pan_from_gstin() |> apply_payment_term(term_moved?(event["_target"]))

    {:noreply,
     socket
     |> preview(params)
     |> HsnSuggestions.on_change(
       "invoice",
       Map.put(params, "hsn_lookup", event["hsn_lookup"]),
       event["_target"]
     )}
  end

  # HSN/SAC suggestions on the item rows (GST only).
  def handle_event("pick_hsn", %{"index" => index, "code" => code, "rate" => rate}, socket) do
    params = HsnSuggestions.pick_params(socket.assigns.form.params, index, code, rate)

    {:noreply, socket |> preview(params) |> HsnSuggestions.picked(index, code, rate)}
  end

  def handle_event("hsn_lookup_open", %{"index" => index}, socket),
    do: {:noreply, HsnSuggestions.open_lookup(socket, index)}

  def handle_event("close_hsn", _params, socket),
    do: {:noreply, HsnSuggestions.close_all(socket)}

  # A field was left, or the panel is closing.
  def handle_event("autosave", _params, socket), do: {:noreply, autosave(socket)}

  def handle_event("save", %{"invoice" => params} = event, socket) do
    {params, _socket} = DocumentForm.apply_client_choice(params, socket)

    params =
      params
      |> DocumentForm.pan_from_gstin()
      |> apply_payment_term(term_changed?(params, socket.assigns))

    # Leaving the field for the footer button may have autosaved this already:
    # a second write of the same values would only repeat the webhook.
    if saved_draft_unchanged?(socket, params) do
      saved(socket, socket.assigns.invoice, :saved, after_save(event))
    else
      persist(params, nil, after_save(event), socket)
    end
  end

  def handle_event("confirm_quotation_total", _params, socket) do
    case socket.assigns.pending_quotation_save do
      %{params: params, totals: %{proposed: confirmed}, after: after_save} ->
        persist(params, confirmed, after_save, socket)

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("cancel_quotation_confirmation", _params, socket) do
    {:noreply, assign(socket, :pending_quotation_save, nil)}
  end

  defp after_save(%{"after" => "close"}), do: :close
  defp after_save(_event), do: :open

  defp saved_draft_unchanged?(%{assigns: %{invoice: %Invoice{id: id}} = assigns} = socket, params)
       when id != nil do
    changeset = preview_changeset(socket, params)
    autosaves?(assigns) and changeset.valid? and changeset.changes == %{}
  end

  defp saved_draft_unchanged?(_socket, _params), do: false

  # Saves the form as last validated, when it is a draft that changed and is
  # valid. Never a conversion or an issued invoice: those save when asked.
  defp autosave(socket) do
    %{invoice: invoice, form: form} = socket.assigns

    cond do
      not autosaves?(socket.assigns) ->
        socket

      form.params == socket.assigns.saved_params ->
        socket

      not form.source.valid? ->
        assign(socket, :status, :invalid)

      invoice.id == nil ->
        socket |> written(Invoices.create_invoice(form.params), :created) |> elem(1)

      form.source.changes == %{} ->
        socket |> assign(:status, :saved) |> remember_saved()

      # Draft-only under the write lock: never onto an invoice another
      # session issued or binned since it opened.
      true ->
        socket
        |> written(Invoices.update_invoice(invoice, form.params, draft_only: true), :updated)
        |> elem(1)
    end
  end

  defp autosaves?(%{from_quotation: %Quotation{}}), do: false
  defp autosaves?(%{invoice: %Invoice{id: nil}}), do: true
  defp autosaves?(%{invoice: %Invoice{status: "Draft"}}), do: true
  defp autosaves?(_issued), do: false

  # The form is rebuilt from what was stored, so new lines carry their ids
  # into the next save instead of being added again.
  defp written(socket, {:ok, saved}, event) do
    invoice = Invoices.get_invoice(saved.id) || saved
    notify({event, invoice})

    socket =
      socket
      |> assign(:invoice, invoice)
      |> assign(:status, :saved)
      |> assign_form(
        Invoices.change_invoice(
          invoice,
          %{},
          preview_trusted(socket.assigns.organization, invoice)
        )
      )
      |> remember_saved()

    {:ok, socket}
  end

  defp written(socket, {:error, %Ecto.Changeset{} = changeset}, _event) do
    {:error, socket |> assign(:status, :invalid) |> assign_form(changeset)}
  end

  # Issued or binned elsewhere: what was typed stays, unsaved, and the header
  # says so. An issued one now reads as issued, so autosave stops.
  defp written(socket, {:error, reason}, _event) when reason in [:not_draft, :not_found] do
    socket =
      case Invoices.get_invoice(socket.assigns.invoice.id) do
        nil -> assign(socket, :status, :binned)
        current -> socket |> assign(:invoice, current) |> assign(:status, :not_draft)
      end

    {:error, socket}
  end

  defp remember_saved(socket), do: assign(socket, :saved_params, socket.assigns.form.params)

  defp persist(params, confirmation, after_save, socket) do
    existing = socket.assigns.invoice

    case save_invoice(existing, params, socket, confirmation) do
      {:ok, invoice} ->
        outcome = if existing.id, do: :saved, else: :created
        saved(socket, invoice, outcome, after_save)

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, socket |> assign_form(changeset) |> assign(:status, :error)}

      {:error, {:quotation_total_changed, totals}} ->
        {:noreply,
         assign(socket, :pending_quotation_save, %{
           params: params,
           totals: totals,
           after: after_save
         })}

      {:error, :quotation_not_convertible} ->
        quotation = socket.assigns.from_quotation

        {:noreply,
         socket
         |> put_flash(:error, "This quotation can no longer be converted.")
         |> push_navigate(to: ~p"/quotations/#{quotation.id}")}
    end
  end

  defp saved(socket, invoice, outcome, :close) do
    notify({:done, invoice, outcome})
    {:noreply, socket |> assign(:invoice, invoice) |> assign(:status, :saved)}
  end

  defp saved(socket, invoice, outcome, :open) do
    {:noreply,
     socket
     |> put_flash(:info, saved_message(outcome, invoice))
     |> push_navigate(to: ~p"/invoices/#{invoice.id}")}
  end

  @doc "The flash after a save."
  def saved_message(:created, invoice), do: "Invoice #{invoice.invoice_number} saved as a draft."
  def saved_message(:saved, invoice), do: "Invoice #{invoice.invoice_number} updated."

  # The quotation comes from the assigns, never from the submitted params.
  defp save_invoice(%Invoice{id: nil}, params, socket, confirmation) do
    opts =
      case socket.assigns.from_quotation do
        %Quotation{id: id} ->
          [
            quotation_id: id,
            user_id: socket.assigns.current_scope.user.id,
            confirmed_quotation_total: confirmation
          ]

        nil ->
          []
      end

    Invoices.create_invoice(params, opts)
  end

  defp save_invoice(%Invoice{} = invoice, params, _socket, _confirmation),
    do: Invoices.update_invoice(invoice, params)

  defp notify(message), do: send(self(), {__MODULE__, message})

  # The form as typed, validated for the live summary; nothing is saved.
  defp preview(socket, params), do: assign_form(socket, preview_changeset(socket, params))

  defp preview_changeset(socket, params) do
    %{invoice: invoice, organization: organization} = socket.assigns

    invoice
    |> Invoices.change_invoice(params, preview_trusted(organization, invoice))
    |> Map.put(:action, :validate)
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    invoice = Ecto.Changeset.apply_changes(changeset)

    socket
    |> assign(:form, to_form(changeset, as: "invoice"))
    |> assign(:summary, invoice)
    |> assign(:pending_quotation_save, nil)
    |> assign(
      :quotation_total_change,
      Quotations.conversion_total_change(socket.assigns.from_quotation, invoice)
    )
    |> assign(:intra_state?, Invoice.intra_state?(changeset))
  end

  # A named term implies the due date; "Custom" leaves whatever is in the box.
  # Only when the term or the invoice date moved: a due date set by hand (the
  # list's inline editor allows it) survives an edit to anything else.
  defp apply_payment_term(params, false), do: params

  defp apply_payment_term(params, true) do
    with {:ok, invoice_date} <- Date.from_iso8601(params["invoice_date"] || ""),
         %Date{} = due <- Invoice.due_date_for(invoice_date, params["payment_terms"]) do
      Map.put(params, "due_date", Date.to_iso8601(due))
    else
      _custom_or_invalid -> params
    end
  end

  defp term_moved?(["invoice", field]) when field in ["payment_terms", "invoice_date"], do: true
  defp term_moved?(_target), do: false

  # A submit carries what was last validated, so it moves the due date only if
  # the term or date differ from that, or from the stored invoice when nothing
  # was validated yet (a submit with no change event first).
  defp term_changed?(params, %{form: form, invoice: invoice}) do
    Enum.any?(["payment_terms", "invoice_date"], fn key ->
      params[key] != (form.params[key] || stored_param(invoice, key))
    end)
  end

  defp stored_param(invoice, "payment_terms"), do: invoice.payment_terms
  defp stored_param(%{invoice_date: nil}, "invoice_date"), do: nil
  defp stored_param(invoice, "invoice_date"), do: Date.to_iso8601(invoice.invoice_date)

  defp default_term(%Organization{invoice_due_days: days}) do
    Enum.find(Invoice.payment_terms(), "Net 30 Days", &(&1 == "Net #{days} Days"))
  end

  defp quotation_totals(%{totals: totals}, _preview), do: totals
  defp quotation_totals(nil, preview), do: preview

  defp format_conversion_total({total, currency}),
    do: Format.money(total, currency, decimals: 2, space: true)

  @impl true
  def render(assigns) do
    assigns =
      assigns
      |> assign(
        :conversion_totals,
        quotation_totals(assigns.pending_quotation_save, assigns.quotation_total_change)
      )
      |> assign(:autosaves?, autosaves?(assigns))

    ~H"""
    <div id={@id} class="flex min-h-full flex-col">
      <.document_panel_header
        id="invoice"
        icon="hero-document-text"
        number={@invoice.invoice_number}
        name_field={@form[:client_name]}
        form="invoice-form"
        new?={is_nil(@invoice.id)}
        kind={if @vat?, do: "Invoice", else: "GST invoice"}
        state={@status}
        status={status(@status, @autosaves?, @from_quotation)}
        open_path={@invoice.id && ~p"/invoices/#{@invoice.id}"}
        open_label="Open invoice"
      />

      <div class="flex-1 space-y-3 p-3">
        <div
          :if={@from_quotation}
          id="from-quotation-banner"
          class="flex flex-wrap items-center gap-2 rounded-box border border-primary/30 bg-primary/5 px-3 py-2 text-xs"
        >
          <.icon name="hero-clipboard-document-list" class="size-4 text-primary" />
          <span>
            From quotation
            <.link
              navigate={~p"/quotations/#{@from_quotation.id}"}
              class="font-semibold hover:underline"
            >
              {@from_quotation.number}
            </.link>
            — saving links this invoice to it.
          </span>
        </div>

        <div
          :if={@conversion_totals}
          id="quotation-total-change"
          class="flex gap-3 rounded-box border border-amber-200 bg-amber-50 px-3 py-2.5 text-sm text-amber-800 transition-colors dark:border-amber-900 dark:bg-amber-950 dark:text-amber-200"
        >
          <.icon
            name="hero-exclamation-triangle"
            class="mt-0.5 size-4 shrink-0 text-amber-600 dark:text-amber-400"
          />
          <div class="min-w-0 flex-1">
            <div aria-live="polite">
              <p class="font-semibold">The invoice total differs from the accepted quotation.</p>
              <p class="mt-1">
                Accepted quotation:
                <strong>{format_conversion_total(@conversion_totals.accepted)}</strong>
                <span class="mx-1" aria-hidden="true">·</span>
                Invoice total: <strong>{format_conversion_total(@conversion_totals.proposed)}</strong>
              </p>
              <p class="mt-1 text-amber-700 dark:text-amber-300">
                Edits to the lines and the current tax settings, such as rounding, can both change it.
              </p>
              <p :if={@pending_quotation_save} class="mt-1 font-medium">
                Confirm the new total to finish saving.
              </p>
            </div>
            <div :if={@pending_quotation_save} class="mt-3 flex flex-wrap gap-2">
              <button
                type="button"
                id="cancel-quotation-total"
                phx-click="cancel_quotation_confirmation"
                phx-target={@myself}
                class={secondary_button_class()}
              >
                Keep editing
              </button>
              <button
                type="button"
                id="confirm-quotation-total"
                phx-click="confirm_quotation_total"
                phx-target={@myself}
                phx-disable-with="Saving…"
                class={action_button_class()}
              >
                Save with changed total
              </button>
            </div>
          </div>
        </div>

        <div class="grid grid-cols-1 gap-3 @4xl:grid-cols-3 @4xl:items-start">
          <.form
            :let={f}
            for={@form}
            id="invoice-form"
            phx-change="validate"
            phx-submit="save"
            phx-target={@myself}
            phx-hook=".SaveOnLeave"
            class="@4xl:col-span-2"
          >
            <.panel_section id="invoice-section-details" title="Details" icon="hero-document-text">
              <.field
                field={f[:invoice_type]}
                label="Invoice Type"
                type="select"
                layout="row"
                required
                options={Invoices.invoice_types()}
              />
              <%!-- Frozen onto the invoice on save, so editable only while a draft. --%>
              <.field
                :if={@template_options != []}
                field={f[:template_id]}
                label="Design"
                type="select"
                layout="row"
                options={@template_options}
                disabled={@invoice.status != "Draft"}
                hint={
                  if @invoice.status != "Draft",
                    do: "Locked — this invoice keeps the design it was issued with."
                }
              />
              <.number_row
                id="invoice-number"
                label="Invoice No."
                value={
                  @invoice.invoice_number ||
                    Settings.next_invoice_number(@organization, f[:invoice_date].value)
                }
                hint={
                  if @invoice.id,
                    do: "Fixed once issued — it belongs to the numbering series.",
                    else: "Assigned on save. Change the series in Settings."
                }
              />
              <.field
                field={f[:invoice_date]}
                label="Invoice Date"
                type="date"
                layout="row"
                required
              />
              <.field
                :if={!@vat?}
                field={f[:place_of_supply]}
                label="Place of Supply"
                type="select"
                layout="row"
                required
                prompt="Select state"
                options={EWayBillForm.states()}
              />
              <.field
                field={f[:payment_terms]}
                label="Payment Terms"
                type="select"
                layout="row"
                options={Invoices.payment_terms()}
              />
              <.field field={f[:due_date]} label="Due Date" type="date" layout="row" />

              <div id="invoice-reverse-charge" class="px-2 pt-2">
                <.toggle
                  field={f[:reverse_charge]}
                  label="Reverse charge"
                  hint={
                    if @vat?,
                      do: "The customer accounts for the VAT, so none is charged on this invoice.",
                      else:
                        "The buyer pays the GST to the government (Section 9(3) / IGST 5(3)). " <>
                          "The tax is printed but not charged. Needs the buyer's GSTIN."
                  }
                />
              </div>

              <.custom_fields_section
                id="invoice-custom-fields"
                form={f}
                definitions={@custom_definitions}
                object="invoice"
                current_scope={@current_scope}
                class="mt-3 border-t border-base-300 px-2 pt-3"
              />
            </.panel_section>

            <.panel_section id="invoice-section-client" title="Client" icon="hero-user">
              <.client_section
                form={f}
                vat?={@vat?}
                clients={@clients}
                client_search={@client_search}
                truncated?={@client_options_truncated?}
                gstin_hint={@gstin_hint}
                target={@myself}
              />
            </.panel_section>

            <.panel_section id="invoice-section-items" title="Items" icon="hero-list-bullet">
              <.items_section
                form={f}
                vat?={@vat?}
                hsn={@hsn}
                tax_rates={@tax_rates}
                currency={@currency}
                summary={@summary}
                item_definitions={@item_definitions}
                target={@myself}
              />
            </.panel_section>

            <.panel_section id="invoice-section-notes" title="Notes" icon="hero-pencil-square">
              <.field
                field={f[:remarks]}
                label="Remarks"
                type="textarea"
                layout="row"
                rows="3"
                placeholder="Enter remarks (if any)"
              />
              <.field
                field={f[:terms]}
                label="Terms & Conditions"
                type="textarea"
                layout="row"
                rows="3"
                placeholder="Enter terms and conditions (if any)"
              />
              <div class="grid grid-cols-[8.5rem_minmax(0,1fr)] items-start gap-x-2">
                <span class="flex min-h-8 items-center text-sm text-base-content/55">
                  Attachments
                </span>
                <p class="flex h-8 items-center gap-1.5 px-2 text-sm text-base-content/45">
                  <.icon name="hero-paper-clip" class="size-4" /> Needs file storage
                </p>
              </div>
            </.panel_section>
          </.form>

          <div class="space-y-3 @4xl:sticky @4xl:top-3">
            <.summary_card
              prefix="invoice"
              title="Invoice Summary"
              summary={@summary}
              currency={@currency}
              vat?={@vat?}
              intra_state?={@intra_state?}
            />

            <.company_card organization={@organization} vat?={@vat?} />
          </div>
        </div>
      </div>

      <.document_panel_footer
        form="invoice-form"
        done_id="invoice-form-done"
        save_id="invoice-form-save"
        error?={@status == :error}
        save_label={if @invoice.id, do: "Save & open", else: "Save & preview"}
      />

      <script :type={Phoenix.LiveView.ColocatedHook} name=".SaveOnLeave">
        // Leaving a field saves the document. LiveView sends the field's own
        // change first (a debounced input flushes on blur), so the save sees it.
        // The server skips it when nothing changed, or when this document only
        // saves when asked. Focus going to one of this form's own submit buttons
        // (the footer's, outside the form) skips it: the submit saves instead.
        export default {
          mounted() {
            const leave = (e) => {
              const to = e.relatedTarget
              if (to && to.type === "submit" && to.form === this.el) return
              this.pushEventTo(this.el, "autosave", {})
            }
            this.el.addEventListener("focusout", leave)
            // Fields outside the form that join it with form="..." (the client
            // name in the panel heading) save on leaving too.
            this.leaveOutside = (e) => {
              if (e.target.form === this.el && !this.el.contains(e.target)) leave(e)
            }
            document.addEventListener("focusout", this.leaveOutside)
          },
          destroyed() {
            document.removeEventListener("focusout", this.leaveOutside)
          }
        }
      </script>
    </div>
    """
  end

  defp status(:error, _autosaves?, _from), do: {:error, "Please fix the highlighted fields."}
  defp status(:invalid, _autosaves?, _from), do: {:error, "Fix the highlighted fields to save"}

  defp status(:not_draft, _autosaves?, _from),
    do: {:error, "Not saved — it was issued elsewhere. Save to keep your edits."}

  defp status(:binned, _autosaves?, _from),
    do: {:error, "Not saved — this invoice was moved to the Bin."}

  defp status(_status, false, %Quotation{}), do: {:muted, "Saves when you press Save"}
  defp status(:saved, false, _from), do: {:muted, "Issued — changes save when you press Save"}
  defp status(:draft, _autosaves?, _from), do: {:muted, "Not saved yet"}
  defp status(:saved, true, _from), do: {:ok, "Saved"}
end
