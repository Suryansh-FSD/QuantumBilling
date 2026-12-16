defmodule QuantumBillingWeb.ClientFormComponent do
  @moduledoc """
  The client editor in the Clients list's side panel, for new and saved
  clients alike.

  A LiveComponent because it keeps its own form state while the list behind
  it reloads, and it saves as it goes:

    * a new client is written only once its changeset is valid, on the first
      field left after that;
    * from then on each field left saves, and a leave that changed nothing
      writes nothing, so no audit entry or webhook is made for it;
    * submitting (Enter or Done) saves and closes.

  The parent hears `{__MODULE__, message}`: `{:created, client}` and
  `{:updated, client}` from autosave, `{:draft_name, name}` while a draft is
  typed, and `{:done, client, :created | :saved}` from a submit that saved.

  The GSTIN required marker follows the client type through
  `Clients.gstin_required?/1`, the same rule the changeset uses. A VAT
  business sees a country, a VAT number and a free-form address instead.
  """
  use QuantumBillingWeb, :live_component

  import QuantumBillingWeb.ClientsComponents, only: [client_avatar: 1]
  import QuantumBillingWeb.CustomFieldComponents, only: [custom_fields_section: 1]

  alias QuantumBilling.Clients
  alias QuantumBilling.Clients.Client
  alias QuantumBilling.CustomFields
  alias QuantumBilling.EWayBills.EWayBillForm
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.Organization
  alias QuantumBilling.Tax

  @impl true
  def update(%{client: client} = assigns, socket) do
    socket =
      socket
      |> assign(Map.delete(assigns, :client))
      |> assign_settings()

    # The same record coming back (the URL patched to it after the create, or
    # the list reloaded) keeps what is being typed.
    if same_record?(socket.assigns[:client], client) do
      {:ok, socket}
    else
      {:ok,
       socket
       |> assign(:client, client)
       |> assign(:status, if(client.id, do: :saved, else: :draft))
       |> assign_form(change(socket, client, %{}))}
    end
  end

  defp same_record?(%Client{id: nil}, %Client{id: nil}), do: true
  defp same_record?(%Client{id: id}, %Client{id: id}), do: true
  defp same_record?(_held, _given), do: false

  defp assign_settings(%{assigns: %{regime: _}} = socket), do: socket

  defp assign_settings(socket) do
    regime = Organization.tax_regime(Settings.get_organization())
    currency = Settings.currency_code()

    assign(socket,
      regime: regime,
      vat?: Tax.vat?(regime),
      country_options: country_options(),
      custom_definitions: CustomFields.active_definitions("client"),
      currency: currency,
      currency_symbol: currency_symbol(currency)
    )
  end

  @impl true
  def handle_event("autosave", %{"client" => params}, socket) do
    socket =
      case save(socket, params) do
        {:ok, event, socket} ->
          notify({event, socket.assigns.client})
          socket

        {:unchanged, socket} ->
          socket

        {:error, socket} ->
          socket
      end

    {:noreply, notify_draft_name(socket)}
  end

  def handle_event("done", %{"client" => params}, socket) do
    case save(socket, params) do
      {:ok, event, socket} ->
        notify({:done, socket.assigns.client, if(event == :created, do: :created, else: :saved)})
        {:noreply, socket}

      {:unchanged, socket} ->
        notify({:done, socket.assigns.client, :saved})
        {:noreply, socket}

      {:error, socket} ->
        {:noreply, socket}
    end
  end

  # Writes only a valid change: the create for a draft, the changed fields
  # for a saved client.
  defp save(socket, params) do
    %{client: client} = socket.assigns
    changeset = socket |> change(client, params) |> Map.put(:action, :validate)

    cond do
      not changeset.valid? ->
        {:error, socket |> assign(:status, :invalid) |> assign_form(changeset)}

      client.id == nil ->
        persist(socket, Clients.create_client(params), :created)

      changeset.changes == %{} ->
        {:unchanged, socket |> assign(:status, :saved) |> assign_form(changeset)}

      true ->
        persist(socket, Clients.update_client(client, params), :updated)
    end
  end

  defp persist(socket, {:ok, client}, event) do
    {:ok, event,
     socket
     |> assign(:client, client)
     |> assign(:status, :saved)
     |> assign_form(change(socket, client, %{}))}
  end

  defp persist(socket, {:error, changeset}, _event) do
    {:error, socket |> assign(:status, :invalid) |> assign_form(changeset)}
  end

  defp notify_draft_name(%{assigns: %{client: %Client{id: nil}, form: form}} = socket) do
    notify({:draft_name, form[:name].value})
    socket
  end

  defp notify_draft_name(socket), do: socket

  defp notify(message), do: send(self(), {__MODULE__, message})

  defp change(socket, client, params) do
    Clients.change_client(client, params, socket.assigns.regime, socket.assigns.currency)
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    client_type = Ecto.Changeset.get_field(changeset, :client_type)

    socket
    |> assign(:form, to_form(changeset, as: "client"))
    |> assign(:name, Ecto.Changeset.get_field(changeset, :name))
    |> assign(:client_type, client_type)
    |> assign(:gstin_required?, Clients.gstin_required?(client_type))
    |> assign(:same_address?, Ecto.Changeset.get_field(changeset, :shipping_same_as_billing))
  end

  @doc "Country choices for a VAT client: the VAT countries first, then the other common ones."
  def country_options do
    vat = Enum.map(Tax.countries(), fn {code, name} -> {name, code} end)
    vat ++ [{"India", "IN"}, {"United States", "US"}, {"Other", "ZZ"}]
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="relative">
      <%!-- Its toggle is a checkbox: outside the form, so opening the tips doesn't autosave. --%>
      <div class="absolute top-4 right-4 z-10">
        <.help_popover id="client-help" label="Tips for adding a client">
          <ul class="space-y-2.5">
            <li :for={tip <- tips()} class="flex gap-2 text-base-content/60">
              <.icon name="hero-check-circle" class="mt-0.5 size-4 shrink-0 text-base-content/45" />
              {tip}
            </li>
          </ul>
        </.help_popover>
      </div>

      <.form
        :let={f}
        for={@form}
        id="client-form"
        phx-change="autosave"
        phx-submit="done"
        phx-target={@myself}
      >
        <div class="flex items-start gap-2.5 px-4 pt-4 pr-12 pb-3">
          <.client_avatar name={blank_to(@name, "Untitled")} size="lg" />
          <div class="min-w-0 flex-1">
            <%!-- The name is typed in the heading itself, as in a record page. --%>
            <div class="-ml-1.5 [&_.fieldset]:mb-0 [&_.fieldset]:gap-0.5 [&_.fieldset]:py-0">
              <.input
                field={f[:name]}
                id="client-panel-name"
                placeholder="Untitled"
                aria-label="Client name"
                autocomplete="off"
                required
                phx-debounce="blur"
                phx-mounted={is_nil(@client.id) && JS.focus()}
                class="h-7 w-full truncate rounded-field border border-transparent bg-transparent px-1.5 text-base font-semibold leading-7 text-base-content transition-colors placeholder:text-base-content/40 hover:bg-base-200 focus:border-primary focus:bg-base-100 focus:outline-none"
                error_class="border-error focus:border-error"
              />
            </div>
            <p class="flex items-center gap-1.5 text-xs text-base-content/50">
              <span>{@client_type || "Client"}</span>
              <span aria-hidden="true">·</span>
              <span id="client-save-status" data-status={@status} class={status_class(@status)}>
                {status_text(@status)}
              </span>
            </p>
          </div>
        </div>

        <div class="flex h-9 items-end gap-4 border-b border-base-300 px-4 text-sm">
          <span class="flex h-full items-center gap-1.5 border-b-2 border-base-content font-medium">
            <.icon name="hero-home" class="size-3.5" /> Home
          </span>
          <.link
            :if={@client.id}
            id="client-panel-open"
            navigate={~p"/clients/#{@client.id}"}
            class="flex h-full items-center gap-1.5 border-b-2 border-transparent text-base-content/55 transition-colors hover:text-base-content"
          >
            <.icon name="hero-document-text" class="size-3.5" /> Invoices & details
          </.link>
        </div>

        <div class="px-2 pb-24">
          <.panel_section id="client-section-general" title="General" icon="hero-building-office">
            <.field
              field={f[:client_type]}
              label="Client type"
              type="select"
              layout="row"
              required
              options={Clients.client_types()}
            />
            <.field
              field={f[:display_name]}
              label="Display name"
              layout="row"
              placeholder="Optional"
              phx-debounce="blur"
            />
            <.field
              field={f[:legal_name]}
              label="Legal name"
              layout="row"
              placeholder="If different"
              phx-debounce="blur"
            />
            <.field
              field={f[:business_type]}
              label="Business type"
              type="select"
              layout="row"
              prompt="Empty"
              options={Clients.business_types()}
            />
            <.field
              field={f[:category]}
              label="Category"
              type="select"
              layout="row"
              prompt="Empty"
              options={Clients.categories()}
            />
          </.panel_section>

          <.panel_section id="client-section-tax" title="Tax" icon="hero-identification">
            <%= if @vat? do %>
              <.field
                field={f[:country]}
                label="Country"
                type="select"
                layout="row"
                required
                options={@country_options}
              />
              <.field
                field={f[:tax_number]}
                label="VAT No. / TRN"
                layout="row"
                placeholder="Optional"
                hint="Checked against the country's format."
                phx-debounce="blur"
              />
            <% else %>
              <.field
                field={f[:gstin]}
                label="GSTIN"
                layout="row"
                required={@gstin_required?}
                placeholder={if @gstin_required?, do: "15 characters", else: "Not applicable"}
                hint={if @gstin_required?, do: "The PAN is embedded in it."}
                disabled={not @gstin_required?}
                phx-debounce="blur"
              />
              <.field
                field={f[:pan]}
                label="PAN"
                layout="row"
                placeholder="Empty"
                phx-debounce="blur"
              />
            <% end %>
          </.panel_section>

          <.panel_section id="client-section-contact" title="Contact" icon="hero-phone">
            <div class="grid grid-cols-[8.5rem_minmax(0,1fr)] items-start gap-x-2">
              <label for={f[:phone].id} class="flex min-h-8 items-center text-sm text-base-content/55">
                Phone<span class="ml-0.5 text-error">*</span>
              </label>
              <div class="flex min-w-0 gap-1 [&_.fieldset]:mb-0 [&_.fieldset]:gap-0.5 [&_.fieldset]:py-0">
                <div class="w-24 shrink-0">
                  <.input
                    field={f[:phone_country_code]}
                    type="select"
                    options={Clients.country_codes()}
                    aria-label="Country code"
                    class="h-8 w-full cursor-pointer appearance-none rounded-field border border-transparent bg-transparent px-2 pr-6 text-sm transition-colors hover:bg-base-200 focus:border-primary focus:bg-base-100 focus:outline-none"
                  />
                </div>
                <div class="min-w-0 flex-1">
                  <.input
                    field={f[:phone]}
                    placeholder="Phone number"
                    phx-debounce="blur"
                    class={[
                      "h-8 w-full rounded-field border bg-transparent px-2 text-sm transition-colors placeholder:text-base-content/35 hover:bg-base-200 focus:border-primary focus:bg-base-100 focus:outline-none",
                      f[:phone].errors == [] && "border-transparent"
                    ]}
                    error_class="border-error focus:border-error"
                  />
                </div>
              </div>
            </div>
            <.field
              field={f[:email]}
              label="Email"
              type="email"
              layout="row"
              placeholder="Empty"
              phx-debounce="blur"
            />
          </.panel_section>

          <.panel_section id="client-section-address" title="Billing address" icon="hero-map-pin">
            <.field
              field={f[:billing_line1]}
              label="Address 1"
              layout="row"
              required
              placeholder="Street, building"
              phx-debounce="blur"
            />
            <.field
              field={f[:billing_line2]}
              label="Address 2"
              layout="row"
              placeholder="Optional"
              phx-debounce="blur"
            />
            <.field
              field={f[:billing_city]}
              label="City"
              layout="row"
              required
              placeholder="Empty"
              phx-debounce="blur"
            />
            <%= if @vat? do %>
              <.field
                field={f[:billing_state]}
                label="State / Region"
                layout="row"
                placeholder="Optional"
                phx-debounce="blur"
              />
              <.field
                field={f[:billing_pin]}
                label="Postal code"
                layout="row"
                placeholder="Optional"
                phx-debounce="blur"
              />
            <% else %>
              <.field
                field={f[:billing_state]}
                label="State"
                type="select"
                layout="row"
                required
                prompt="Select state"
                options={EWayBillForm.states()}
              />
              <.field
                field={f[:billing_pin]}
                label="PIN code"
                layout="row"
                required
                placeholder="Empty"
                phx-debounce="blur"
              />
            <% end %>

            <label class="ml-[8.5rem] flex min-h-8 w-fit cursor-pointer items-center gap-2 pl-4 text-sm text-base-content/70">
              <input type="hidden" name="client[shipping_same_as_billing]" value="false" />
              <input
                type="checkbox"
                id="client-same-address"
                name="client[shipping_same_as_billing]"
                value="true"
                checked={@same_address?}
                class="size-3.5 accent-primary"
              /> Ship to the billing address
            </label>
          </.panel_section>

          <.panel_section
            :if={not @same_address?}
            id="client-section-shipping"
            title="Shipping address"
            icon="hero-truck"
          >
            <.field
              field={f[:shipping_line1]}
              label="Address 1"
              layout="row"
              placeholder="Street, building"
              phx-debounce="blur"
            />
            <.field
              field={f[:shipping_line2]}
              label="Address 2"
              layout="row"
              placeholder="Optional"
              phx-debounce="blur"
            />
            <.field
              field={f[:shipping_city]}
              label="City"
              layout="row"
              placeholder="Empty"
              phx-debounce="blur"
            />
            <.field
              :if={@vat?}
              field={f[:shipping_state]}
              label="State / Region"
              layout="row"
              placeholder="Empty"
              phx-debounce="blur"
            />
            <.field
              :if={not @vat?}
              field={f[:shipping_state]}
              label="State"
              type="select"
              layout="row"
              prompt="Select state"
              options={EWayBillForm.states()}
            />
            <.field
              field={f[:shipping_pin]}
              label={if @vat?, do: "Postal code", else: "PIN code"}
              layout="row"
              placeholder="Empty"
              phx-debounce="blur"
            />
          </.panel_section>

          <.custom_fields_section
            id="client-custom-fields"
            form={f}
            definitions={@custom_definitions}
            object="client"
            current_scope={@current_scope}
            grid_class="grid grid-cols-1 gap-3 sm:grid-cols-2"
            debounce="blur"
            class="border-t border-base-300 px-2 py-3"
          />

          <.panel_section
            id="client-section-terms"
            title="Trade terms"
            icon="hero-banknotes"
            open={false}
          >
            <.field
              field={f[:credit_limit]}
              label={"Credit limit (#{@currency_symbol})"}
              type="money"
              currency={@currency}
              layout="row"
              phx-debounce="blur"
            />
            <.field
              field={f[:payment_terms_days]}
              label="Payment terms"
              type="number"
              min="0"
              layout="row"
              placeholder="Days"
              phx-debounce="blur"
            />
            <.field
              field={f[:opening_balance]}
              label={"Opening balance (#{@currency_symbol})"}
              type="money"
              currency={@currency}
              layout="row"
              phx-debounce="blur"
            />
            <.field
              field={f[:notes]}
              label="Notes"
              type="textarea"
              rows="3"
              layout="row"
              placeholder="Anything worth remembering about this client"
              phx-debounce="blur"
            />
          </.panel_section>

          <div class="sticky bottom-0 flex items-center justify-end gap-1.5 border-t border-base-300 bg-base-100 px-2 py-2">
            <button
              type="submit"
              id="client-form-done"
              phx-disable-with="Saving…"
              class={action_button_class()}
            >
              <.icon name="hero-check" class="size-3.5" /> Done
            </button>
          </div>
        </div>
      </.form>
    </div>
    """
  end

  # Whitespace alone is blank too: a name of spaces shows as "Untitled".
  defp blank?(value), do: value == nil or String.trim(to_string(value)) == ""
  defp blank_to(value, default), do: if(blank?(value), do: default, else: value)

  defp status_text(:draft), do: "Not saved yet"
  defp status_text(:invalid), do: "Fix the highlighted fields to save"
  defp status_text(:saved), do: "Saved"

  defp status_class(:invalid), do: "text-error"
  defp status_class(:saved), do: "text-success"
  defp status_class(:draft), do: nil

  defp tips do
    [
      "Nothing is saved until the required fields are filled. After that, each field saves when you leave it.",
      "A GSTIN's first two digits are the state code, and must match the billing state.",
      "Unregistered clients and consumers have no GSTIN — leave it blank.",
      "The client email is used for sharing invoices."
    ]
  end
end
