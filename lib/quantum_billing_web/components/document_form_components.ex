defmodule QuantumBillingWeb.DocumentFormComponents do
  @moduledoc """
  The form sections an invoice and a quotation share: client, lines, the live
  summary and the issuing company.

  `name` is the form's param name (`"invoice"` or `"quotation"`) and prefixes
  every DOM id, so the invoice form keeps its ids (`invoice-items`,
  `invoice-item-0`, `invoice-summary-grand-total`, ...).

  The summary is the changeset applied (`Invoice.recalculate/1` has run), so
  it shows exactly what will be stored.
  """
  use Phoenix.Component
  use QuantumBillingWeb, :verified_routes

  import QuantumBillingWeb.CoreComponents
  import QuantumBillingWeb.SharedComponents
  import QuantumBillingWeb.Format
  import QuantumBillingWeb.CustomFieldComponents, only: [custom_inputs: 1]

  alias QuantumBilling.Clients
  alias QuantumBilling.EWayBills.EWayBillForm
  alias QuantumBilling.Invoices.InvoiceItem
  alias QuantumBilling.Money
  alias QuantumBilling.Settings.Organization
  alias QuantumBilling.Tax
  alias QuantumBilling.TaxRates.TaxRate
  alias QuantumBillingWeb.HsnSuggestions

  attr :id, :string,
    required: true,
    doc: "prefixes the ids: `invoice` gives `invoice-panel-name`"

  attr :icon, :string, required: true
  attr :number, :string, default: nil, doc: "the document number, once it has one"
  attr :name_field, Phoenix.HTML.FormField, required: true, doc: "the client name field"
  attr :form, :string, required: true, doc: "the DOM id of the form the name belongs to"
  attr :new?, :boolean, default: false, doc: "focuses the name, for a document not saved yet"
  attr :kind, :string, required: true
  attr :state, :atom, required: true, doc: "the save state, as `data-status` for tests"
  attr :status, :any, required: true, doc: "`{tone, text}`, tone `:ok`, `:muted` or `:error`"
  attr :open_path, :string, default: nil
  attr :open_label, :string, required: true

  @doc """
  The top of a document's side panel: the client's name, typed in the heading
  as in the client panel, then the kind, number and save state, then the tabs.

  The heading is outside the form, so its input joins the form through the
  `form` attribute; the form's `.SaveOnLeave` hook saves when it loses focus.
  """
  def document_panel_header(assigns) do
    ~H"""
    <div class="flex items-start gap-2.5 px-4 pt-4 pb-3">
      <span class="flex size-7 shrink-0 items-center justify-center rounded-field bg-primary/10 text-primary">
        <.icon name={@icon} class="size-4" />
      </span>
      <div class="min-w-0 flex-1">
        <div class="-ml-1.5 [&_.fieldset]:mb-0 [&_.fieldset]:gap-0.5 [&_.fieldset]:py-0">
          <.input
            field={@name_field}
            id={"#{@id}-panel-name"}
            form={@form}
            placeholder="Client name"
            aria-label="Client name"
            autocomplete="off"
            required
            phx-mounted={@new? && Phoenix.LiveView.JS.focus()}
            class="h-7 w-full truncate rounded-field border border-transparent bg-transparent px-1.5 text-base font-semibold leading-7 text-base-content transition-colors placeholder:text-base-content/40 hover:bg-base-200 focus:border-primary focus:bg-base-100 focus:outline-none"
            error_class="border-error focus:border-error"
          />
        </div>
        <p class="flex items-center gap-1.5 text-xs text-base-content/50">
          <span>{@kind}</span>
          <span :if={@number} aria-hidden="true">·</span>
          <span :if={@number} id={"#{@id}-panel-number"}>{@number}</span>
          <span aria-hidden="true">·</span>
          <span
            id={"#{@id}-save-status"}
            data-status={@state}
            aria-live="polite"
            class={[
              elem(@status, 0) == :ok && "text-success",
              elem(@status, 0) == :error && "text-error"
            ]}
          >
            {elem(@status, 1)}
          </span>
        </p>
      </div>
    </div>

    <div class="flex h-9 items-end gap-4 border-b border-base-300 px-4 text-sm">
      <span class="flex h-full items-center gap-1.5 border-b-2 border-base-content font-medium">
        <.icon name="hero-home" class="size-3.5" /> Home
      </span>
      <.link
        :if={@open_path}
        id={"#{@id}-panel-open"}
        navigate={@open_path}
        class="flex h-full items-center gap-1.5 border-b-2 border-transparent text-base-content/55 transition-colors hover:text-base-content"
      >
        <.icon name="hero-arrow-top-right-on-square" class="size-3.5" /> {@open_label}
      </.link>
    </div>
    """
  end

  attr :form, :string, required: true, doc: "the form's DOM id"
  attr :done_id, :string, required: true
  attr :save_id, :string, required: true
  attr :save_label, :string, required: true
  attr :error?, :boolean, default: false

  @doc """
  The sticky bar at the foot of a document's side panel. Done saves and
  closes (`after=close`); the main button saves and opens the document.
  """
  def document_panel_footer(assigns) do
    ~H"""
    <div class="sticky bottom-0 z-10 flex items-center justify-end gap-1.5 border-t border-base-300 bg-base-100 px-3 py-2">
      <p :if={@error?} class="mr-auto flex items-center gap-1 text-xs text-error" role="alert">
        <.icon name="hero-exclamation-circle" class="size-3.5" /> Please fix the highlighted fields.
      </p>
      <button
        type="submit"
        id={@done_id}
        form={@form}
        name="after"
        value="close"
        phx-disable-with="Saving…"
        class={secondary_button_class()}
      >
        <.icon name="hero-check" class="size-3.5" /> Done
      </button>
      <button
        type="submit"
        id={@save_id}
        form={@form}
        phx-disable-with="Saving…"
        class={action_button_class()}
      >
        <.icon name="hero-eye" class="size-3.5" /> {@save_label}
      </button>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :hint, :string, default: nil

  @doc "A read-only row in the panel's label / value layout: the document number."
  def number_row(assigns) do
    ~H"""
    <div class="grid grid-cols-[8.5rem_minmax(0,1fr)] items-start gap-x-2">
      <span class="flex min-h-8 items-center truncate text-sm text-base-content/55">
        {@label}<span class="ml-0.5 text-error">*</span>
      </span>
      <div class="min-w-0">
        <p id={@id} class="flex h-8 items-center px-2 text-sm font-medium">{@value}</p>
        <p :if={@hint} class="px-2 text-2xs text-base-content/45">{@hint}</p>
      </div>
    </div>
    """
  end

  attr :form, Phoenix.HTML.Form, required: true
  attr :vat?, :boolean, required: true
  attr :clients, :list, required: true
  attr :client_search, :string, required: true
  attr :truncated?, :boolean, required: true
  attr :gstin_hint, :string, default: nil
  attr :target, :any, default: nil, doc: "the `phx-target` for its events, inside a LiveComponent"

  @doc "The client picker and the client details the document records, as label / value rows."
  def client_section(assigns) do
    ~H"""
    <div class="grid grid-cols-[8.5rem_minmax(0,1fr)] items-start gap-x-2">
      <label
        for={@form[:client_id].id}
        class="flex min-h-8 items-center truncate text-sm text-base-content/55"
      >
        Client<span class="ml-0.5 text-error">*</span>
      </label>

      <div class="min-w-0 space-y-1">
        <div class="flex gap-1">
          <div class="relative min-w-0 flex-1">
            <.icon
              name="hero-magnifying-glass"
              class="pointer-events-none absolute left-2.5 top-1/2 size-3.5 -translate-y-1/2 text-base-content/45"
            />
            <%!-- phx-keyup with no name, not a nested form: a nested form would end the document form early. --%>
            <input
              type="text"
              id="client-picker-search"
              value={@client_search}
              phx-keyup="search_clients"
              phx-target={@target}
              phx-debounce="300"
              placeholder="Search by name, GSTIN or email..."
              aria-label="Search clients"
              class={filter_input_class()}
            />
          </div>

          <.link
            navigate={~p"/clients/new"}
            class={[secondary_button_class(), "shrink-0"]}
            title="Add a new client"
            aria-label="Add a new client"
          >
            <.icon name="hero-plus" class="size-4" />
          </.link>
        </div>

        <select id={@form[:client_id].id} name={@form[:client_id].name} class={form_select_class()}>
          <option value="">Select a client</option>

          <option
            :for={client <- @clients}
            value={client.id}
            selected={to_string(@form[:client_id].value) == to_string(client.id)}
          >
            {client.name}
          </option>
        </select>

        <p :if={@clients == [] and @client_search == ""} class="text-2xs text-base-content/45">
          No clients yet — add one first, or type the name at the top and the details below.
        </p>

        <p :if={@clients == [] and @client_search != ""} class="text-2xs text-base-content/45">
          No clients match &ldquo;{@client_search}&rdquo;.
        </p>

        <p :if={@truncated?} class="text-2xs text-base-content/45">
          Showing the first {Clients.picker_limit()} — search to narrow them down.
        </p>
      </div>
    </div>

    <%!-- The client's name is typed in the panel heading (document_panel_header/1). --%>
    <.field
      :if={!@vat?}
      field={@form[:client_gstin]}
      label="GSTIN"
      layout="row"
      placeholder="27AABCA1234A1Z5"
      hint={
        cond do
          @form[:client_gstin].value not in [nil, ""] -> nil
          @form[:reverse_charge].value in [true, "true"] -> "Required for reverse charge."
          true -> @gstin_hint
        end
      }
    />
    <.field
      :if={@vat?}
      field={@form[:client_tax_number]}
      label="VAT No. / TRN"
      layout="row"
      maxlength="30"
      hint={
        if @form[:reverse_charge].value in [true, "true"],
          do: "Needed on a reverse-charge #{@form.name}."
      }
    />
    <.field
      :if={!@vat?}
      field={@form[:client_state]}
      label="State"
      layout="row"
      type="select"
      prompt="Select state"
      options={EWayBillForm.states()}
    />
    <.field
      :if={@vat?}
      field={@form[:client_state]}
      label="Region / Emirate"
      layout="row"
      maxlength="80"
    />
    <.field
      field={@form[:client_billing_address]}
      label="Billing Address"
      layout="row"
      type="textarea"
      rows="3"
    />
    <.field
      :if={!@vat?}
      field={@form[:client_pan]}
      label="PAN"
      layout="row"
      placeholder="AABCA1234A"
    />
    <.field field={@form[:client_email]} label="Email" layout="row" type="email" />
    """
  end

  attr :form, Phoenix.HTML.Form, required: true
  attr :vat?, :boolean, required: true
  attr :tax_rates, :list, required: true
  attr :currency, :string, required: true
  attr :summary, :map, required: true, doc: "the applied changeset, for line figures"
  attr :item_definitions, :list, default: []

  attr :hsn, :map,
    default: nil,
    doc: "HSN/SAC suggestion state (`QuantumBillingWeb.HsnSuggestions`); nil turns them off"

  attr :target, :any, default: nil, doc: "the `phx-target` for its events, inside a LiveComponent"

  @doc """
  The lines, with add, remove and a live amount per line. One set of inputs,
  laid out by the section's own width: a card per line in the narrow panel,
  table columns once there is room (the expanded panel).
  """
  def items_section(assigns) do
    ~H"""
    <div class="@container px-2">
      <div
        aria-hidden="true"
        class={[
          item_grid_class(@vat?),
          "hidden h-8 items-center border-b border-base-300 text-xs text-base-content/55 @3xl:grid"
        ]}
      >
        <span>S.No</span>
        <span>Item / Description<span class="ml-0.5 text-error">*</span></span>
        <span>{if @vat?, do: "Item Code", else: "HSN / SAC"}</span>
        <span>Qty</span>
        <span>Unit</span>
        <span>Rate ({currency_symbol(@currency)})</span>
        <span>{if @vat?, do: "VAT", else: "Tax (%)"}</span>
        <span class="text-right">Amount ({currency_symbol(@currency)})</span>
        <span></span>
      </div>

      <%!-- inputs_for keeps stored row ids (no duplicate rows on edit).
           phx-hook must be a plain string: LiveView only expands ".HsnSuggest" to the
           full hook name then. The hook does nothing while no HSN/SAC panel is open
           (always, on a VAT form). --%>
      <div id={"#{@form.name}-items"} phx-hook=".HsnSuggest" class="space-y-2 @3xl:space-y-0">
        <.inputs_for :let={item_f} field={@form[:items]} skip_hidden>
          <div
            id={"#{@form.name}-item-#{item_f.index}"}
            data-item-row
            class={[
              item_grid_class(@vat?),
              "rounded-box border border-base-300 bg-base-100 p-2.5",
              "@3xl:rounded-none @3xl:border-0 @3xl:border-b @3xl:bg-transparent @3xl:px-0 @3xl:py-2"
            ]}
          >
            <span class="hidden h-8 items-center text-sm text-base-content/45 @3xl:col-start-1 @3xl:row-start-1 @3xl:flex">
              {item_f.index + 1}
            </span>

            <div class="col-span-5 min-w-0 @3xl:col-span-1 @3xl:col-start-2 @3xl:row-start-1">
              <input
                :for={{name, value} <- item_f.hidden}
                type="hidden"
                name={"#{item_f.name}[#{name}]"}
                value={value}
              />
              <input type="hidden" name={"#{@form.name}[items_sort][]"} value={item_f.index} />
              <input type="hidden" name={item_f[:position].name} value={item_f.index} />
              <label for={item_f[:description].id} class={item_label_class()}>
                Item {item_f.index + 1}<span class="ml-0.5 text-error">*</span>
              </label>
              <input
                type="text"
                id={item_f[:description].id}
                name={item_f[:description].name}
                value={item_f[:description].value}
                placeholder="Item or service"
                required
                phx-debounce={@hsn && "300"}
                autocomplete={@hsn && "off"}
                data-hsn-input={@hsn != nil}
                class={form_input_class()}
              />
            </div>

            <%!-- First line, right, on a card; the last column in the table. --%>
            <div class="col-start-6 row-start-1 flex items-end justify-end @3xl:col-start-9 @3xl:h-8 @3xl:items-center">
              <label
                id={"#{@form.name}-item-remove-#{item_f.index}"}
                class={[row_action_class(), "cursor-pointer"]}
                title="Remove item"
              >
                <span class="sr-only">Remove item {item_f.index + 1}</span>
                <input
                  type="checkbox"
                  name={"#{@form.name}[items_drop][]"}
                  value={item_f.index}
                  class="hidden"
                /> <.icon name="hero-trash" class="size-4" />
              </label>
            </div>

            <div class="col-span-2 min-w-0 @3xl:col-span-1 @3xl:col-start-3 @3xl:row-start-1">
              <label for={item_f[:hsn_sac].id} class={item_label_class()}>
                {if @vat?, do: "Item Code", else: "HSN / SAC"}
              </label>
              <input
                type="text"
                id={item_f[:hsn_sac].id}
                name={item_f[:hsn_sac].name}
                value={item_f[:hsn_sac].value}
                placeholder={if @vat?, do: nil, else: "e.g. 9401"}
                phx-debounce={@hsn && "300"}
                autocomplete={@hsn && "off"}
                aria-describedby={@hsn && "#{@form.name}-hsn-note-#{item_f.index}"}
                data-hsn-input={@hsn != nil}
                class={form_input_class()}
              />
              <.hsn_assist :if={@hsn} hsn={@hsn} form={@form} index={to_string(item_f.index)} />
            </div>

            <div class="col-span-2 min-w-0 @3xl:col-span-1 @3xl:col-start-4 @3xl:row-start-1">
              <label for={item_f[:quantity].id} class={item_label_class()}>Qty</label>
              <input
                type="number"
                min="0.001"
                step="0.001"
                id={item_f[:quantity].id}
                name={item_f[:quantity].name}
                value={quantity(item_f[:quantity].value)}
                class={form_input_class()}
              />
            </div>

            <div class="col-span-2 min-w-0 @3xl:col-span-1 @3xl:col-start-5 @3xl:row-start-1">
              <label for={item_f[:unit].id} class={item_label_class()}>Unit</label>
              <select id={item_f[:unit].id} name={item_f[:unit].name} class={form_select_class()}>
                <option
                  :for={unit <- InvoiceItem.units()}
                  value={unit}
                  selected={item_f[:unit].value == unit}
                >
                  {unit}
                </option>
              </select>
            </div>

            <%!-- A bare input like its neighbours: no wrapper margin, no typing delay. --%>
            <div class="col-span-2 min-w-0 @3xl:col-span-1 @3xl:col-start-6 @3xl:row-start-1">
              <label for={item_f[:rate].id} class={item_label_class()}>
                Rate ({currency_symbol(@currency)})
              </label>
              <input
                type="number"
                min="0"
                step={QuantumBilling.Currency.step(@currency)}
                id={item_f[:rate].id}
                name={item_f[:rate].name}
                value={money_input(item_f[:rate].value, @currency)}
                aria-label="Unit rate"
                aria-invalid={rate_errors(item_f) != [] && "true"}
                class={[form_input_class(), rate_errors(item_f) != [] && form_error_class()]}
              />
              <p
                :for={msg <- rate_errors(item_f)}
                class="qb-field-error mt-1 flex items-center gap-1 text-2xs text-error"
              >
                <.icon name="hero-exclamation-circle" class="size-3.5 shrink-0" /> {msg}
              </p>
            </div>

            <div
              :if={@vat?}
              class="col-span-2 min-w-0 @3xl:col-span-1 @3xl:col-start-7 @3xl:row-start-1"
            >
              <label for={item_f[:tax_rate_id].id} class={item_label_class()}>VAT</label>
              <select
                id={item_f[:tax_rate_id].id}
                name={item_f[:tax_rate_id].name}
                class={[
                  form_select_class(),
                  item_f[:tax_rate_id].errors != [] && form_error_class()
                ]}
              >
                <option :if={@tax_rates == []} value="">Add a rate in Settings</option>
                <option
                  :for={rate <- @tax_rates}
                  :if={is_nil(rate.archived_at) or selected_rate?(item_f, rate)}
                  value={rate.id}
                  selected={selected_rate?(item_f, rate)}
                >
                  {TaxRate.label(rate)}{if rate.archived_at, do: " (archived)"}
                </option>
              </select>
              <p :for={{msg, _opts} <- item_f[:tax_rate_id].errors} class="mt-1 text-2xs text-error">
                {msg}
              </p>
            </div>

            <div
              :if={!@vat?}
              class="col-span-2 min-w-0 @3xl:col-span-1 @3xl:col-start-7 @3xl:row-start-1"
            >
              <label for={item_f[:tax_rate].id} class={item_label_class()}>Tax (%)</label>
              <select
                id={item_f[:tax_rate].id}
                name={item_f[:tax_rate].name}
                class={form_select_class()}
              >
                <option
                  :for={rate <- Organization.gst_rates()}
                  value={rate}
                  selected={to_string(item_f[:tax_rate].value) == to_string(rate)}
                >
                  {rate}%
                </option>
              </select>
            </div>

            <div class="col-span-2 min-w-0 text-right @3xl:col-span-1 @3xl:col-start-8 @3xl:row-start-1 @3xl:pt-1">
              <span class={item_label_class()}>Amount</span>
              <.line_amount
                prefix={@form.name}
                item={item_f.source}
                summary={@summary}
                index={item_f.index}
                currency={@currency}
              />
            </div>

            <%!-- Full width under the line, so the list is never squeezed into the HSN cell. --%>
            <div
              :if={@hsn && hsn_row?(@hsn, to_string(item_f.index))}
              id={"#{@form.name}-hsn-row-#{item_f.index}"}
              class="col-span-full"
            >
              <p
                :if={notice_for(@hsn.notice, to_string(item_f.index))}
                aria-hidden="true"
                class="rounded-field bg-warning/10 px-2 py-1 text-xs text-base-content/70 @3xl:ml-9"
              >
                <.icon name="hero-light-bulb" class="mr-1 size-3.5 align-text-bottom" />{notice_for(
                  @hsn.notice,
                  to_string(item_f.index)
                )}
              </p>
              <.hsn_panel
                :if={hsn_panel_open?(@hsn, to_string(item_f.index))}
                hsn={@hsn}
                form={@form}
                index={to_string(item_f.index)}
                code={item_f[:hsn_sac].value}
                rate={item_f[:tax_rate].value}
                target={@target}
              />
            </div>

            <div
              :if={@item_definitions != []}
              id={"#{@form.name}-item-fields-#{item_f.index}"}
              class="col-span-full @3xl:pl-9"
            >
              <.custom_inputs
                form={item_f}
                definitions={@item_definitions}
                class="grid grid-cols-2 gap-2 rounded-field bg-base-200/50 p-2.5 @xl:grid-cols-4"
              />
            </div>
          </div>
        </.inputs_for>
      </div>

      <%!-- The <tbody> hook above. Extracted at compile time; renders nothing. --%>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".HsnSuggest">
        // Keyboard for a row's HSN/SAC suggestions, while they are open:
        //   * ArrowDown / ArrowUp, from the row's description or HSN/SAC box,
        //     the "Find HSN/SAC" search or a suggestion, move through the
        //     suggestions. Other fields (quantity, the GST rate) keep their keys.
        //   * Enter picks the focused suggestion (they are buttons). In the
        //     search box it moves to the first result and never submits, so
        //     it cannot save the document.
        //   * Escape closes the suggestions, and only them: it stops there, so
        //     the side panel's own Escape doesn't close the document as well.
        export default {
          mounted() {
            this.el.addEventListener("keydown", (event) => {
              if (event.isComposing || !this.el.querySelector("[data-hsn-panel]")) return

              if (event.key === "Escape") {
                event.preventDefault()
                event.stopPropagation()
                // To whatever owns the rows: the LiveView, or the form's LiveComponent.
                this.pushEventTo(this.el, "close_hsn", {})
                return
              }

              const options = [...this.el.querySelectorAll("[data-hsn-option]")]

              if (event.key === "Enter" && event.target.matches("[data-hsn-lookup]")) {
                event.preventDefault()
                if (options.length > 0) options[0].focus()
                return
              }

              if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return
              if (!event.target.matches("[data-hsn-input], [data-hsn-lookup], [data-hsn-option]")) return
              if (options.length === 0) return

              event.preventDefault()
              const at = options.indexOf(document.activeElement)
              const next =
                event.key === "ArrowDown"
                  ? (at + 1) % options.length
                  : (at - 1 + options.length) % options.length

              options[next].focus()
            })
          }
        }
      </script>

      <p :for={msg <- item_errors(@form)} class="mt-2 flex items-center gap-1 text-2xs text-error">
        <.icon name="hero-exclamation-circle" class="size-3.5 shrink-0" />{msg}
      </p>

      <label
        id={"#{@form.name}-item-add"}
        class="mt-2 flex h-8 cursor-pointer items-center gap-1.5 rounded-field px-2 text-sm text-base-content/50 transition-colors hover:bg-base-200 hover:text-base-content"
      >
        <input type="checkbox" name={"#{@form.name}[items_sort][]"} value="new" class="hidden" />
        <.icon name="hero-plus" class="size-4" /> Add New Item
      </label>
    </div>
    """
  end

  # Literal strings, so Tailwind sees them. Six columns make a line's card;
  # at @3xl the cells line up as table columns.
  defp item_grid_class(true = _vat?),
    do:
      "grid grid-cols-6 gap-x-2 gap-y-1.5 " <>
        "@3xl:grid-cols-[1.75rem_minmax(0,1fr)_6.5rem_4.5rem_5.5rem_6.5rem_8rem_7rem_1.75rem] @3xl:gap-y-0"

  defp item_grid_class(false),
    do:
      "grid grid-cols-6 gap-x-2 gap-y-1.5 " <>
        "@3xl:grid-cols-[1.75rem_minmax(0,1fr)_6.5rem_4.5rem_5.5rem_6.5rem_5.5rem_7rem_1.75rem] @3xl:gap-y-0"

  # A cell's label on a card; read out only, once the header row shows.
  defp item_label_class, do: "mb-0.5 block text-2xs text-base-content/50 @3xl:sr-only"

  attr :prefix, :string, required: true
  attr :title, :string, required: true
  attr :summary, :map, required: true
  attr :currency, :string, required: true
  attr :vat?, :boolean, required: true
  attr :intra_state?, :boolean, required: true

  @doc "Card: the document's totals as they will be stored."
  def summary_card(assigns) do
    ~H"""
    <.card>
      <h2 class="mb-2.5 text-sm font-semibold tracking-tight">{@title}</h2>

      <div class="space-y-2.5">
        <.summary_line label="Total Items" value={@summary.total_items} />
        <.summary_line label="Total Quantity" value={@summary.total_quantity} />
        <.summary_line
          label="Total Taxable Value"
          value={money(@summary.taxable_value, @currency, decimals: 2, space: true)}
        />
      </div>
      <hr class="my-4 border-base-300" />
      <div :if={@vat?} id={"#{@prefix}-summary-vat"} class="space-y-2.5">
        <.summary_line
          :for={{row, index} <- Enum.with_index(@summary.tax_breakdown || [])}
          id={"#{@prefix}-summary-vat-#{index}"}
          label={Tax.breakdown_label(row)}
          value={money(row["tax"], @currency, decimals: 2, space: true)}
        />
        <.summary_line
          id={"#{@prefix}-summary-vat-total"}
          label="Total VAT"
          value={money(@summary.vat_amount, @currency, decimals: 2, space: true)}
        />
      </div>
      <div :if={!@vat?} class="space-y-2.5">
        <.summary_line
          label="CGST"
          value={money(@summary.cgst_amount, @currency, decimals: 2, space: true)}
        />
        <.summary_line
          label="SGST"
          value={money(@summary.sgst_amount, @currency, decimals: 2, space: true)}
        />
        <.summary_line
          label="IGST"
          value={money(@summary.igst_amount, @currency, decimals: 2, space: true)}
        />
        <.summary_line
          label="CESS"
          value={money(@summary.cess_amount, @currency, decimals: 2, space: true)}
        />
      </div>
      <hr :if={!@vat? or @summary.round_to_whole_units} class="my-4 border-base-300" />
      <.summary_line
        :if={!@vat? or @summary.round_to_whole_units}
        id={"#{@prefix}-summary-round-off"}
        label="Round Off"
        value={money(@summary.round_off, @currency, decimals: 2, space: true)}
      />
      <div class="mt-4 flex items-start justify-between gap-3 rounded-field bg-base-200 px-3 py-2.5">
        <span class="text-sm font-semibold">Grand Total</span>
        <span
          id={"#{@prefix}-summary-grand-total"}
          class="text-sm font-semibold tracking-tight tabular-nums"
        >
          {money(@summary.grand_total, @currency, decimals: 2, space: true)}
        </span>
      </div>

      <p class="mt-3 text-2xs uppercase tracking-wider text-base-content/45">
        Amount in Words
      </p>

      <%!-- Two lines reserved, so the card doesn't grow as the total does. --%>
      <p class="mt-1 min-h-[2lh] text-xs text-base-content/60">
        {amount_in_words(@summary.grand_total, @currency)}
      </p>

      <p :if={!@vat?} class="mt-3 text-2xs text-base-content/45">
        {if @intra_state?,
          do: "Same state as your business — CGST and SGST apply.",
          else: "Different state from your business — IGST applies."}
      </p>

      <p
        :if={!@vat? and @summary.reverse_charge}
        id={"#{@prefix}-summary-reverse-charge"}
        class="mt-2 text-2xs text-base-content/60"
      >
        Reverse charge: the buyer pays {money(
          Tax.reverse_charge_tax(@summary),
          @currency,
          decimals: 2,
          space: true
        )} of GST to the government. It is printed on the {@prefix} but not charged.
      </p>

      <p :if={@vat?} id={"#{@prefix}-summary-vat-note"} class="mt-3 text-2xs text-base-content/45">
        {vat_note(@summary)}
      </p>
    </.card>
    """
  end

  attr :organization, :map, required: true
  attr :vat?, :boolean, required: true
  attr :document, :string, default: "invoice"

  @doc "Card: the issuing company, as Settings holds it."
  def company_card(assigns) do
    ~H"""
    <.card>
      <div class="flex items-start justify-between gap-3">
        <h2 class="text-sm font-semibold tracking-tight">From (Your Company)</h2>

        <.link
          navigate={~p"/settings"}
          class="flex items-center gap-1 text-xs text-base-content/60 hover:text-base-content"
        >
          <.icon name="hero-pencil-square" class="size-3.5" /> Edit
        </.link>
      </div>

      <div :if={@organization.company_name} class="mt-3 space-y-1 text-xs">
        <p class="text-sm font-medium">{@organization.company_name}</p>

        <p :if={@organization.address} class="whitespace-pre-line text-base-content/60">
          {@organization.address}
        </p>

        <p :if={!@vat? and @organization.gstin} class="text-base-content/60">
          GSTIN: {@organization.gstin}
        </p>

        <p :if={@vat? and @organization.vat_number} class="text-base-content/60">
          VAT No. / TRN: {@organization.vat_number}
        </p>

        <p :if={@organization.state} class="text-base-content/60">
          State: {@organization.state}
        </p>
      </div>

      <p :if={is_nil(@organization.company_name)} class="mt-3 text-xs text-base-content/60">
        Your company details are not set up yet. Add them in Settings so they appear on
        every {@document}.
      </p>
    </.card>
    """
  end

  attr :id, :string, default: nil
  attr :label, :string, required: true
  attr :value, :any, required: true

  defp summary_line(assigns) do
    ~H"""
    <div class="flex items-start justify-between gap-3">
      <span class="text-xs text-base-content/60">{@label}</span>
      <span id={@id} class="text-right text-xs font-medium tabular-nums">{@value}</span>
    </div>
    """
  end

  attr :hsn, :map, required: true
  attr :form, Phoenix.HTML.Form, required: true
  attr :index, :string, required: true

  # Under the HSN/SAC box: the "Suggested" tag and the "please verify" note
  # for screen readers. The suggestions and the search are in the row below
  # (`hsn_panel/1`); their keyboard hook is in `items_section/1`.
  defp hsn_assist(assigns) do
    assigns =
      assigns
      |> assign(:suggested?, MapSet.member?(assigns.hsn.suggested, assigns.index))
      |> assign(:notice, notice_for(assigns.hsn.notice, assigns.index))

    ~H"""
    <span
      :if={@suggested?}
      id={"#{@form.name}-hsn-suggested-#{@index}"}
      class="mt-1 inline-flex rounded-full border border-warning/50 bg-warning/15 px-1.5 py-0.5 text-2xs font-semibold text-base-content/80"
    >
      Suggested
    </span>

    <%!-- Always present, so screen readers announce the note when it fills.
         It is shown, full width, in the row below (`hsn_panel`). --%>
    <p id={"#{@form.name}-hsn-note-#{@index}"} aria-live="polite" class="sr-only">
      {@notice}
    </p>
    """
  end

  attr :hsn, :map, required: true
  attr :form, Phoenix.HTML.Form, required: true
  attr :index, :string, required: true
  attr :code, :any, default: nil, doc: "the row's HSN/SAC as it is now"
  attr :rate, :any, default: nil, doc: "the row's GST rate as it is now"
  attr :target, :any, default: nil

  # The suggestions for a row, or its "Find HSN/SAC" search.
  defp hsn_panel(assigns) do
    assigns = assign(assigns, :lookup?, assigns.hsn.lookup == assigns.index)

    ~H"""
    <div
      id={"#{@form.name}-hsn-panel-#{@index}"}
      data-hsn-panel
      class="max-w-xl rounded-box border border-base-300 bg-base-100 p-2 shadow-sm @3xl:ml-9"
    >
      <%= if @lookup? do %>
        <label for={"#{@form.name}-hsn-lookup-#{@index}"} class="sr-only">
          Search HSN/SAC by item or code
        </label>
        <input
          type="search"
          id={"#{@form.name}-hsn-lookup-#{@index}"}
          name="hsn_lookup"
          value={@hsn.query}
          placeholder="Search by item or code"
          phx-debounce="300"
          phx-mounted={Phoenix.LiveView.JS.focus()}
          autocomplete="off"
          data-hsn-lookup
          class={form_input_class()}
        />
        <.hsn_options
          options={HsnSuggestions.lookup_results(@hsn)}
          hsn={@hsn}
          form={@form}
          index={@index}
          code={@code}
          rate={@rate}
          target={@target}
        />
        <p
          :if={
            String.trim(@hsn.query) != "" and
              HsnSuggestions.lookup_results(@hsn) == []
          }
          class="px-1 py-2 text-xs text-base-content/60"
        >
          Nothing in the built-in list matches. The list covers common items only.
        </p>
      <% else %>
        <p class="px-1 pb-1 text-2xs font-semibold uppercase tracking-wider text-base-content/45">
          {if @hsn.from == :code, do: "Matching codes", else: "Suggested HSN/SAC"}
        </p>
        <.hsn_options
          options={@hsn.list}
          hsn={@hsn}
          form={@form}
          index={@index}
          code={@code}
          rate={@rate}
          target={@target}
        />
        <p :if={@hsn.list == []} class="px-1 py-2 text-xs text-base-content/60">
          No match. Nothing has been filled in.
        </p>
      <% end %>

      <div class="mt-1 flex items-center justify-between border-t border-base-200 px-1 pt-2 text-xs">
        <button
          :if={!@lookup?}
          type="button"
          id={"#{@form.name}-hsn-find-#{@index}"}
          phx-click="hsn_lookup_open"
          phx-value-index={@index}
          phx-target={@target}
          class="font-semibold text-primary hover:underline"
        >
          Find HSN/SAC
        </button>
        <.link
          :if={@lookup?}
          href={~p"/hsn-finder"}
          target="_blank"
          rel="noopener"
          class="font-semibold text-primary hover:underline"
        >
          Open the HSN finder
        </.link>
        <button
          type="button"
          phx-click="close_hsn"
          phx-target={@target}
          class="text-base-content/60 hover:text-base-content"
        >
          Close <span class="sr-only">suggestions</span>
        </button>
      </div>
    </div>
    """
  end

  defp hsn_panel_open?(hsn, index), do: hsn.open == index or hsn.lookup == index

  defp hsn_row?(hsn, index),
    do: hsn_panel_open?(hsn, index) or notice_for(hsn.notice, index) != nil

  attr :options, :list, required: true
  attr :hsn, :map, required: true
  attr :form, Phoenix.HTML.Form, required: true
  attr :index, :string, required: true
  attr :code, :any, required: true
  attr :rate, :any, required: true
  attr :target, :any, default: nil

  # A pick that would replace a code or rate the user did not get from a
  # suggestion asks first (`HsnSuggestions.confirm_pick?/5`).
  defp hsn_options(assigns) do
    ~H"""
    <ul
      :if={@options != []}
      role="listbox"
      aria-label="HSN/SAC suggestions"
      class="max-h-64 overflow-y-auto"
    >
      <li :for={option <- @options} role="presentation">
        <button
          type="button"
          role="option"
          aria-selected="false"
          data-hsn-option
          phx-click="pick_hsn"
          phx-target={@target}
          phx-value-index={@index}
          phx-value-code={option.code}
          phx-value-rate={option.rate}
          data-confirm={
            HsnSuggestions.confirm_pick?(@hsn, @index, @code, @rate, option) &&
              HsnSuggestions.confirm_message(option)
          }
          class="flex w-full flex-col gap-0.5 rounded-field px-2 py-1.5 text-left hover:bg-base-200 focus:bg-base-200 focus:outline-none"
        >
          <span class="flex items-center gap-2 text-xs">
            <span class="font-semibold tabular-nums">{option.code}</span>
            <span class="rounded bg-base-200 px-1 text-2xs font-semibold">{type_label(option)}</span>
            <span class="tabular-nums">{option.rate}%</span>
            <span class="ml-auto text-2xs text-base-content/45">
              {if option.source == :history, do: "Used before", else: "HSN finder"}
            </span>
          </span>
          <span class="line-clamp-2 text-2xs text-base-content/60">{option.description}</span>
        </button>
      </li>
    </ul>
    """
  end

  defp type_label(%{type: type}), do: type |> to_string() |> String.upcase()

  defp notice_for({index, text}, index), do: text
  defp notice_for(_notice, _index), do: nil

  attr :prefix, :string, required: true
  attr :item, Ecto.Changeset, required: true
  attr :summary, :map, required: true
  attr :index, :integer, required: true
  attr :currency, :string, required: true

  defp line_amount(assigns) do
    assigns = assign(assigns, :figures, line_figures(assigns.item, assigns.summary))

    ~H"""
    <p id={"#{@prefix}-item-amount-#{@index}"} class="text-sm font-medium tabular-nums">
      {money(@figures.total, @currency, decimals: 2)}
    </p>

    <p
      id={"#{@prefix}-item-tax-#{@index}"}
      class="mt-0.5 whitespace-nowrap text-2xs tabular-nums text-base-content/50"
    >
      incl. {money(@figures.tax, @currency, decimals: 2)} tax
    </p>
    """
  end

  # Same functions as the stored totals. Under VAT the summary taxes each rate's
  # total once, so a row can differ from it by a fraction of a unit.
  defp line_figures(%Ecto.Changeset{} = changeset, summary) do
    item = Ecto.Changeset.apply_changes(changeset)
    amount = InvoiceItem.amount(item)

    cond do
      # The buyer pays the GST, so none is added to the line.
      summary.tax_regime != "vat" and summary.reverse_charge ->
        %{tax: 0, total: amount}

      summary.tax_regime != "vat" ->
        {cgst, sgst, igst} =
          QuantumBilling.Tax.GST.line_heads(
            item,
            QuantumBilling.Invoices.Invoice.intra_state?(
              summary.place_of_supply,
              summary.company_state
            )
          )

        tax = cgst + sgst + igst
        %{tax: tax, total: amount + tax}

      summary.reverse_charge or not is_integer(item.tax_rate_bp) ->
        %{tax: 0, total: amount}

      summary.prices_include_tax ->
        %{tax: amount - Money.net_of_tax(amount, Tax.effective_bp(item)), total: amount}

      true ->
        tax = InvoiceItem.tax(item)
        %{tax: tax, total: amount + tax}
    end
  end

  defp selected_rate?(item_f, rate),
    do: to_string(item_f[:tax_rate_id].value) == to_string(rate.id)

  # A line's rate errors, shown once the rate has been touched or the form submitted.
  defp rate_errors(item_f) do
    if Phoenix.Component.used_input?(item_f[:rate]),
      do: Enum.map(item_f[:rate].errors, &translate_error/1),
      else: []
  end

  defp vat_note(%{reverse_charge: true}),
    do: "Reverse charge — the customer accounts for the VAT."

  defp vat_note(%{prices_include_tax: true}), do: "Prices include VAT."
  defp vat_note(_document), do: "VAT is added to the prices."

  # The cast_assoc error has no input of its own, so it shows under the table.
  defp item_errors(form) do
    form.source.errors
    |> Keyword.get_values(:items)
    |> Enum.map(fn {msg, _opts} -> msg end)
  end
end
