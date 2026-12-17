defmodule QuantumBillingWeb.QuotationFormComponent do
  @moduledoc """
  The quotation editor in the Quotations list's side panel, for new and saved
  quotations: the same client picker, lines and live tax summary as the
  invoice editor (`DocumentFormComponents`), with a validity date in place of
  payment terms.

  A draft saves as it goes, like an invoice draft: a new quotation is written
  only once it is valid, on the first field left after that, and from then on
  each field left saves. A Sent quotation saves only when asked, since every
  save makes a new revision the client has to review.

  Submitting saves. "Done" (`after=close`) closes the panel; otherwise the
  quotation opens.

  The parent hears `{__MODULE__, message}`: `{:created, quotation}` and
  `{:updated, quotation}` from autosave, and `{:done, quotation, :created | :saved}`.
  Only a Draft or Sent quotation is given to it; the parent sends any other
  back to its page.
  """
  use QuantumBillingWeb, :live_component

  import QuantumBillingWeb.CustomFieldComponents, only: [custom_fields_section: 1]
  import QuantumBillingWeb.DocumentFormComponents
  import QuantumBillingWeb.SettingsComponents, only: [toggle: 1]

  alias QuantumBilling.Clients
  alias QuantumBilling.CustomFields
  alias QuantumBilling.EWayBills.EWayBillForm
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Quotations
  alias QuantumBilling.Quotations.Quotation
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.Organization
  alias QuantumBilling.TaxRates
  alias QuantumBilling.Templates
  alias QuantumBillingWeb.DocumentForm
  alias QuantumBillingWeb.HsnSuggestions

  @impl true
  def update(%{clear_hsn_notice: note}, socket),
    do: {:ok, HsnSuggestions.clear_notice(socket, note)}

  def update(%{quotation: quotation} = assigns, socket) do
    socket =
      socket
      |> assign(Map.delete(assigns, :quotation))
      |> assign_settings()

    # The same record coming back (the URL patched to it after the create, or
    # the list reloaded) keeps what is being typed.
    if same_record?(socket.assigns[:quotation], quotation) do
      {:ok, socket}
    else
      {:ok, init(socket, quotation)}
    end
  end

  defp same_record?(%Quotation{id: id}, %Quotation{id: id}), do: true
  defp same_record?(_held, _given), do: false

  defp assign_settings(%{assigns: %{organization: _}} = socket), do: socket

  defp assign_settings(socket) do
    assign(socket,
      organization: Settings.get_organization(),
      custom_definitions: CustomFields.active_definitions("quotation"),
      item_definitions: CustomFields.active_definitions("quotation_item"),
      template_options:
        Enum.map(Templates.list_templates(), fn template -> {template.name, template.id} end)
    )
  end

  defp init(socket, %Quotation{id: nil} = quotation) do
    organization = socket.assigns.organization
    today = Quotations.today()

    params = %{
      "quotation_date" => Date.to_iso8601(today),
      "valid_until" => Date.to_iso8601(Quotations.default_valid_until(organization, today)),
      "place_of_supply" => organization.state,
      "terms" => organization.invoice_terms,
      "items" => %{"0" => DocumentForm.blank_item(0)}
    }

    socket
    |> assign(:quotation, quotation)
    |> assign(:status, :draft)
    |> assign(:currency, Organization.currency_code(organization))
    |> DocumentForm.init_client_picker()
    |> assign_tax(Organization.vat?(organization))
    |> assign_form(
      Quotations.change_quotation(
        quotation,
        params,
        Quotations.preview_trusted(organization, quotation)
      )
    )
    |> remember_saved()
  end

  defp init(socket, %Quotation{} = quotation) do
    client = quotation.client_id && Clients.get_client(quotation.client_id)

    socket
    |> assign(:quotation, quotation)
    |> assign(:status, :saved)
    |> assign(:currency, quotation.currency || QuantumBilling.Currency.default())
    |> DocumentForm.init_client_picker(quotation.client_id, client)
    |> assign_tax(Quotation.vat?(quotation))
    |> assign_form(Quotations.change_quotation(quotation))
    |> remember_saved()
  end

  defp assign_tax(socket, vat?) do
    socket
    |> assign(:vat?, vat?)
    |> assign(:tax_rates, if(vat?, do: TaxRates.list_rates(archived: :include), else: []))
    |> HsnSuggestions.init(vat?)
  end

  @impl true
  def handle_event("search_clients", %{"value" => search}, socket) do
    {:noreply, DocumentForm.search_clients(socket, search)}
  end

  def handle_event("validate", %{"quotation" => params} = event, socket) do
    {params, socket} =
      params
      |> DocumentForm.match_typed_client(event["_target"], "quotation")
      |> DocumentForm.apply_client_choice(socket)

    params = DocumentForm.pan_from_gstin(params)

    {:noreply,
     socket
     |> preview(params)
     |> HsnSuggestions.on_change(
       "quotation",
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

  def handle_event("save", %{"quotation" => params} = event, socket) do
    {params, _socket} = DocumentForm.apply_client_choice(params, socket)
    params = DocumentForm.pan_from_gstin(params)
    existing = socket.assigns.quotation

    # Leaving the field for the footer button may have autosaved this already:
    # writing the same values again would only add a revision and a webhook.
    result =
      if saved_draft_unchanged?(socket, params),
        do: {:ok, existing},
        else: write(socket, params)

    case result do
      {:ok, quotation} ->
        outcome = if existing.id, do: :saved, else: :created
        {:noreply, saved(socket, quotation, outcome, after_save(event))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, socket |> assign_form(changeset) |> assign(:status, :error)}

      {:error, reason} ->
        {:noreply, refused(socket, reason)}
    end
  end

  defp after_save(%{"after" => "close"}), do: :close
  defp after_save(_event), do: :open

  defp saved_draft_unchanged?(
         %{assigns: %{quotation: %Quotation{id: id} = quotation}} = socket,
         params
       )
       when id != nil do
    changeset = preview_changeset(socket, params)
    autosaves?(quotation) and changeset.valid? and changeset.changes == %{}
  end

  defp saved_draft_unchanged?(_socket, _params), do: false

  defp write(socket, params, opts \\ []) do
    scope = socket.assigns.current_scope

    case socket.assigns.quotation do
      %Quotation{id: nil} -> Quotations.create_quotation(scope, params)
      quotation -> Quotations.update_quotation(scope, quotation, params, opts)
    end
  end

  # Saves the form as last validated, when it is a draft that changed and is
  # valid. Never a Sent quotation: each of its saves is a new revision.
  defp autosave(socket) do
    %{quotation: quotation, form: form} = socket.assigns

    cond do
      not autosaves?(quotation) ->
        socket

      form.params == socket.assigns.saved_params ->
        socket

      not form.source.valid? ->
        assign(socket, :status, :invalid)

      quotation.id != nil and form.source.changes == %{} ->
        socket |> assign(:status, :saved) |> remember_saved()

      true ->
        event = if quotation.id, do: :updated, else: :created

        # Draft-only under the write lock: a quotation sent elsewhere since it
        # opened never gets a Sent revision without Save being pressed.
        case write(socket, form.params, draft_only: true) do
          {:ok, saved} ->
            written(socket, saved, event)

          {:error, %Ecto.Changeset{} = cs} ->
            socket |> assign(:status, :invalid) |> assign_form(cs)

          {:error, :not_draft} ->
            no_longer_draft(socket)

          {:error, reason} ->
            refused(socket, reason)
        end
    end
  end

  defp autosaves?(%Quotation{id: nil}), do: true
  defp autosaves?(%Quotation{status: "Draft"}), do: true
  defp autosaves?(_sent), do: false

  # The form is rebuilt from what was stored, so new lines carry their ids
  # (and the quotation its new revision) into the next save.
  defp written(socket, saved, event) do
    quotation = Quotations.get_quotation(saved.id) || saved
    notify({event, quotation})

    socket
    |> assign(:quotation, quotation)
    |> assign(:status, :saved)
    |> assign_form(
      Quotations.change_quotation(
        quotation,
        %{},
        Quotations.preview_trusted(socket.assigns.organization, quotation)
      )
    )
    |> remember_saved()
  end

  defp remember_saved(socket), do: assign(socket, :saved_params, socket.assigns.form.params)

  defp saved(socket, quotation, outcome, :close) do
    notify({:done, quotation, outcome})
    socket |> assign(:quotation, quotation) |> assign(:status, :saved)
  end

  defp saved(socket, quotation, outcome, :open) do
    socket
    |> put_flash(:info, saved_message(outcome, quotation))
    |> push_navigate(to: ~p"/quotations/#{quotation}")
  end

  # Sent from another session while open: what was typed stays, unsaved, and
  # autosave stops (the quotation now reads as Sent); Save still makes the
  # revision on purpose.
  defp no_longer_draft(socket) do
    case Quotations.get_quotation(socket.assigns.quotation.id) do
      nil ->
        refused(socket, :not_found)

      current ->
        socket |> assign(:quotation, current) |> assign(:status, :not_draft)
    end
  end

  # Someone else changed or locked it: show the quotation as it now stands.
  defp refused(socket, :stale_revision) do
    socket
    |> put_flash(
      :error,
      "This quotation changed while you were editing. Reload it and review the latest version."
    )
    |> push_navigate(to: ~p"/quotations/#{socket.assigns.quotation}")
  end

  defp refused(socket, :locked) do
    socket
    |> put_flash(:error, "This quotation can no longer be edited.")
    |> push_navigate(to: ~p"/quotations/#{socket.assigns.quotation}")
  end

  defp refused(socket, _reason) do
    socket
    |> put_flash(:error, "The quotation could not be saved. Try again.")
    |> assign(:status, :failed)
  end

  @doc "The flash after a save."
  def saved_message(:created, quotation), do: "Quotation #{quotation.number} saved."
  def saved_message(:saved, quotation), do: "Quotation #{quotation.number} updated."

  defp notify(message), do: send(self(), {__MODULE__, message})

  # The form as typed, validated for the live summary; nothing is saved.
  defp preview(socket, params), do: assign_form(socket, preview_changeset(socket, params))

  defp preview_changeset(socket, params) do
    %{quotation: quotation, organization: organization} = socket.assigns

    quotation
    |> Quotations.change_quotation(params, Quotations.preview_trusted(organization, quotation))
    |> Map.put(:action, :validate)
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    socket
    |> assign(:form, to_form(changeset, as: "quotation"))
    |> assign(:summary, Ecto.Changeset.apply_changes(changeset))
    |> assign(:intra_state?, Invoice.intra_state?(changeset))
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :autosaves?, autosaves?(assigns.quotation))

    ~H"""
    <div id={@id} class="flex min-h-full flex-col">
      <.document_panel_header
        id="quotation"
        icon="hero-clipboard-document-list"
        number={@quotation.number}
        name_field={@form[:client_name]}
        form="quotation-form"
        new?={is_nil(@quotation.id)}
        kind="Quotation"
        state={@status}
        status={status(@status, @autosaves?)}
        open_path={@quotation.id && ~p"/quotations/#{@quotation}"}
        open_label="Open quotation"
      />

      <div class="flex-1 space-y-3 p-3">
        <div
          :if={@quotation.status == "Sent"}
          id="quotation-revision-warning"
          class="flex items-start gap-2 rounded-field border border-warning/30 bg-warning/10 px-3 py-2.5 text-sm text-base-content/80"
          role="status"
        >
          <.icon name="hero-information-circle" class="mt-0.5 size-4 shrink-0 text-warning" />
          <p>
            Saving edits creates a new quotation revision. Anyone with an open client link will see
            the updated version and must review it before answering.
          </p>
        </div>

        <div class="grid grid-cols-1 gap-3 @4xl:grid-cols-3 @4xl:items-start">
          <.form
            :let={f}
            for={@form}
            id="quotation-form"
            phx-change="validate"
            phx-submit="save"
            phx-target={@myself}
            phx-hook=".SaveOnLeave"
            class="@4xl:col-span-2"
          >
            <.panel_section
              id="quotation-section-details"
              title="Details"
              icon="hero-document-text"
            >
              <.number_row
                id="quotation-number"
                label="Quotation No."
                value={
                  @quotation.number ||
                    Settings.next_quotation_number(@organization, f[:quotation_date].value)
                }
                hint={
                  if @quotation.id,
                    do: "Fixed once saved.",
                    else: "Assigned on save. Change the series in Settings."
                }
              />
              <.field
                field={f[:quotation_date]}
                label="Quotation Date"
                type="date"
                layout="row"
                required
              />
              <.field
                field={f[:valid_until]}
                label="Valid Until"
                type="date"
                layout="row"
                required
                hint="After this date it shows as Expired until you extend it."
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
                :if={@template_options != []}
                field={f[:template_id]}
                label="Design"
                type="select"
                layout="row"
                options={@template_options}
              />

              <div id="quotation-reverse-charge" class="px-2 pt-2">
                <.toggle
                  field={f[:reverse_charge]}
                  label="Reverse charge"
                  hint={
                    if @vat?,
                      do: "The customer accounts for the VAT, so none is charged.",
                      else:
                        "The buyer pays the GST to the government (Section 9(3) / IGST 5(3)). " <>
                          "The tax is printed but not charged. Needs the buyer's GSTIN."
                  }
                />
              </div>

              <.custom_fields_section
                id="quotation-custom-fields"
                form={f}
                definitions={@custom_definitions}
                object="quotation"
                current_scope={@current_scope}
                class="mt-3 border-t border-base-300 px-2 pt-3"
              />
            </.panel_section>

            <.panel_section id="quotation-section-client" title="Client" icon="hero-user">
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

            <.panel_section id="quotation-section-items" title="Items" icon="hero-list-bullet">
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

            <.panel_section id="quotation-section-notes" title="Notes" icon="hero-pencil-square">
              <.field
                field={f[:remarks]}
                label="Remarks"
                type="textarea"
                layout="row"
                rows="3"
                placeholder="Scope, delivery time, anything the client should know"
              />
              <.field
                field={f[:terms]}
                label="Terms & Conditions"
                type="textarea"
                layout="row"
                rows="3"
                placeholder="Enter terms and conditions (if any)"
              />
            </.panel_section>
          </.form>

          <div class="space-y-3 @4xl:sticky @4xl:top-3">
            <.summary_card
              prefix="quotation"
              title="Quotation Summary"
              summary={@summary}
              currency={@currency}
              vat?={@vat?}
              intra_state?={@intra_state?}
            />

            <.company_card organization={@organization} vat?={@vat?} document="quotation" />
          </div>
        </div>
      </div>

      <.document_panel_footer
        form="quotation-form"
        done_id="quotation-form-done"
        save_id="save-quotation"
        error?={@status == :error}
        save_label={if @quotation.id, do: "Save & open", else: "Save & preview"}
      />

      <script :type={Phoenix.LiveView.ColocatedHook} name=".SaveOnLeave">
        // Leaving a field saves the quotation. LiveView sends the field's own
        // change first (a debounced input flushes on blur), so the save sees it.
        // The server skips it when nothing changed, or for a Sent quotation.
        // Focus going to one of this form's own submit buttons (the footer's,
        // outside the form) skips it: the submit saves instead.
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

  defp status(:error, _autosaves?), do: {:error, "Please fix the highlighted fields."}
  defp status(:invalid, _autosaves?), do: {:error, "Fix the highlighted fields to save"}
  defp status(:failed, _autosaves?), do: {:error, "Could not save. Try again."}

  defp status(:not_draft, _autosaves?),
    do: {:error, "Not saved — it was sent elsewhere. Save to keep your edits as a new revision."}

  defp status(:saved, false), do: {:muted, "Sent — each save makes a new revision"}
  defp status(:draft, _autosaves?), do: {:muted, "Not saved yet"}
  defp status(:saved, true), do: {:ok, "Saved"}
end
