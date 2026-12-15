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
  def update(%{clear_hsn_notice: index}, socket),
    do: {:ok, HsnSuggestions.clear_notice(socket, index)}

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

    case write(socket, params) do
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

  defp write(socket, params) do
    scope = socket.assigns.current_scope

    case socket.assigns.quotation do
      %Quotation{id: nil} -> Quotations.create_quotation(scope, params)
      quotation -> Quotations.update_quotation(scope, quotation, params)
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

        case write(socket, form.params) do
          {:ok, saved} ->
            written(socket, saved, event)

          {:error, %Ecto.Changeset{} = cs} ->
            socket |> assign(:status, :invalid) |> assign_form(cs)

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
  defp preview(socket, params) do
    %{quotation: quotation, organization: organization} = socket.assigns

    changeset =
      quotation
      |> Quotations.change_quotation(params, Quotations.preview_trusted(organization, quotation))
      |> Map.put(:action, :validate)

    assign_form(socket, changeset)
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
        title={@quotation.number}
        placeholder="Untitled quotation"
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

        <div class="grid grid-cols-1 gap-3 @4xl:grid-cols-3">
          <.form
            :let={f}
            for={@form}
            id="quotation-form"
            phx-change="validate"
            phx-submit="save"
            phx-target={@myself}
            phx-hook=".SaveOnLeave"
            class="space-y-3 @4xl:col-span-2"
          >
            <.card padding="p-4">
              <.step_heading step={1} title="Quotation Details" />

              <div class="grid grid-cols-1 gap-3 @md:grid-cols-2 @2xl:grid-cols-3">
                <div>
                  <span class="mb-1.5 block text-xs font-medium text-base-content/60">
                    Quotation No.<span class="ml-0.5 text-error">*</span>
                  </span>

                  <div
                    id="quotation-number"
                    class="flex h-8 items-center rounded-field border border-base-300 bg-base-200 px-2.5 text-sm font-medium"
                  >
                    {@quotation.number ||
                      Settings.next_quotation_number(@organization, f[:quotation_date].value)}
                  </div>

                  <p class="mt-1 text-2xs text-base-content/45">
                    {if @quotation.id,
                      do: "Fixed once saved.",
                      else: "Assigned on save. Change the series in Settings."}
                  </p>
                </div>
                <.field field={f[:quotation_date]} label="Quotation Date" type="date" required />
                <.field
                  field={f[:valid_until]}
                  label="Valid Until"
                  type="date"
                  required
                  hint="After this date it shows as Expired until you extend it."
                />
                <.field
                  :if={!@vat?}
                  field={f[:place_of_supply]}
                  label="Place of Supply"
                  type="select"
                  required
                  prompt="Select state"
                  options={EWayBillForm.states()}
                />
                <.field
                  :if={@template_options != []}
                  field={f[:template_id]}
                  label="Design"
                  type="select"
                  options={@template_options}
                />
              </div>

              <div id="quotation-reverse-charge" class="mt-3">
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
                class="mt-4 border-t border-base-300 pt-4"
              />
            </.card>

            <.client_section
              form={f}
              vat?={@vat?}
              clients={@clients}
              client_search={@client_search}
              truncated?={@client_options_truncated?}
              gstin_hint={@gstin_hint}
              target={@myself}
            />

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

            <.card padding="p-4">
              <.step_heading step={4} title="Additional Information" />

              <div class="grid grid-cols-1 gap-3 @2xl:grid-cols-2">
                <.field
                  field={f[:remarks]}
                  label="Remarks"
                  type="textarea"
                  rows="4"
                  placeholder="Scope, delivery time, anything the client should know"
                />
                <.field
                  field={f[:terms]}
                  label="Terms & Conditions"
                  type="textarea"
                  rows="4"
                  placeholder="Enter terms and conditions (if any)"
                />
              </div>
            </.card>
          </.form>

          <div class="space-y-3 @4xl:sticky @4xl:top-3 @4xl:self-start">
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
        export default {
          mounted() {
            this.el.addEventListener("focusout", () => this.pushEventTo(this.el, "autosave", {}))
          }
        }
      </script>
    </div>
    """
  end

  defp status(:error, _autosaves?), do: {:error, "Please fix the highlighted fields."}
  defp status(:invalid, _autosaves?), do: {:error, "Fix the highlighted fields to save"}
  defp status(:failed, _autosaves?), do: {:error, "Could not save. Try again."}
  defp status(:saved, false), do: {:muted, "Sent — each save makes a new revision"}
  defp status(:draft, _autosaves?), do: {:muted, "Not saved yet"}
  defp status(:saved, true), do: {:ok, "Saved"}
end
