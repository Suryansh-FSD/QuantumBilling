defmodule QuantumBillingWeb.ClientsLive do
  @moduledoc """
  The Clients list: search, status filter, sorting and pagination, all in
  the database via `Clients.page/1`.

  `/clients/new` and `/clients/:id/edit` open `ClientFormComponent` in a side
  panel over the list. A new client shows as an "Untitled" draft row until
  the panel has saved it.

  Every column but Outstanding and Status is also edited in place
  (`inline_cell/1`); the address opens a small form with all its lines.
  """
  use QuantumBillingWeb, :live_view

  import QuantumBillingWeb.ClientsComponents

  import QuantumBillingWeb.CustomFieldComponents,
    only: [custom_cell: 1, custom_filters: 1, list_definitions: 1, put_filter: 4]

  alias QuantumBilling.Clients
  alias QuantumBilling.Clients.Client
  alias QuantumBilling.CustomFields
  alias QuantumBilling.EWayBills.EWayBillForm
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.Organization
  alias QuantumBilling.Tax
  alias QuantumBillingWeb.ClientFormComponent

  @per_page 10

  @status_options ["All Status", "Active", "Inactive", "Blocked"]

  def mount(_params, _session, socket) do
    if connected?(socket), do: Clients.subscribe()

    definitions = CustomFields.active_definitions("client")

    {:ok,
     socket
     |> assign(:column_definitions, list_definitions(definitions))
     |> assign(:filter_definitions, CustomFields.filter_definitions(definitions))
     |> assign(:custom_filter, %{})
     |> assign(:page_title, "Clients")
     |> assign(:currency, QuantumBilling.Settings.currency_code())
     |> assign(:active_nav, :clients)
     |> assign(:search, "")
     |> assign(:status_filter, "All Status")
     |> assign(:sort_field, nil)
     |> assign(:sort_dir, :asc)
     |> assign(:page, 1)
     |> assign(:per_page, @per_page)
     |> assign(:panel_client, nil)
     |> assign(:draft_name, nil)
     |> assign(:vat?, Tax.vat?(Organization.tax_regime(Settings.get_organization())))
     |> close_cell()
     |> load_page()}
  end

  def handle_params(params, _url, socket) do
    {:noreply, apply_action(socket, socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :index, _params) do
    assign(socket, page_title: "Clients", panel_client: nil, draft_name: nil)
  end

  defp apply_action(socket, :new, _params) do
    assign(socket, page_title: "New Client", panel_client: %Client{}, draft_name: nil)
  end

  # Navigate rather than raise on a missing id: the link may be stale.
  defp apply_action(socket, :edit, %{"id" => id}) do
    case Clients.get_client(id) do
      nil ->
        socket
        |> put_flash(:error, "That client no longer exists.")
        |> push_navigate(to: ~p"/clients")

      client ->
        assign(socket, page_title: "Edit #{client.name}", panel_client: client, draft_name: nil)
    end
  end

  def handle_event("search", %{"q" => q}, socket) do
    {:noreply, socket |> assign(:search, q) |> assign(:page, 1) |> load_page()}
  end

  def handle_event("filter_status", %{"status" => status}, socket) do
    {:noreply, socket |> assign(:status_filter, status) |> assign(:page, 1) |> load_page()}
  end

  def handle_event("filter_custom", %{"key" => key} = params, socket) do
    filters =
      put_filter(
        socket.assigns.custom_filter,
        socket.assigns.filter_definitions,
        key,
        params["value"]
      )

    {:noreply, socket |> assign(:custom_filter, filters) |> assign(:page, 1) |> load_page()}
  end

  def handle_event("sort", %{"field" => field_str}, socket) do
    # Allowlisted: the sort field comes from the browser.
    case Enum.find(Clients.sortable_fields(), &(to_string(&1) == field_str)) do
      nil ->
        {:noreply, socket}

      field ->
        {sort_field, sort_dir} =
          if socket.assigns.sort_field == field do
            {field, if(socket.assigns.sort_dir == :asc, do: :desc, else: :asc)}
          else
            {field, :asc}
          end

        {:noreply,
         socket
         |> assign(sort_field: sort_field, sort_dir: sort_dir, page: 1)
         |> load_page()}
    end
  end

  # The pager's measured fit; keeps the row at the top of the current page on screen.
  def handle_event("fit_rows", %{"rows" => rows}, socket) do
    case fit_rows_per_page(rows) do
      {:ok, per_page} when per_page != socket.assigns.per_page ->
        first_row = (socket.assigns.page - 1) * socket.assigns.per_page

        {:noreply,
         socket
         |> assign(per_page: per_page, page: div(first_row, per_page) + 1)
         |> load_page()}

      _unchanged_or_invalid ->
        {:noreply, socket}
    end
  end

  def handle_event("paginate", %{"page" => page_str}, socket) do
    case Integer.parse(page_str) do
      {page, ""} -> {:noreply, socket |> assign(:page, page) |> load_page()}
      _not_a_page -> {:noreply, socket}
    end
  end

  # Allowlisted status, and read fresh by id.
  def handle_event("set_status", %{"id" => id, "status" => status}, socket) do
    with true <- status in Clients.statuses(),
         %{} = client <- Clients.get_client(id),
         {:ok, updated} <- Clients.update_client(client, %{"status" => status}) do
      {:noreply,
       socket
       |> put_flash(:info, "#{updated.name} is now #{String.downcase(status)}.")
       |> load_page()}
    else
      nil ->
        {:noreply, socket |> put_flash(:error, "That client no longer exists.") |> load_page()}

      false ->
        {:noreply, socket}

      {:error, _changeset} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "That client could not be updated. Open it and fix the highlighted fields."
         )}
    end
  end

  # Inline cells. Each event re-reads the client and allowlists the field, so
  # a forged one can change only what the table offers.
  def handle_event("edit_cell", %{"id" => id, "field" => field}, socket) do
    with fields when is_list(fields) <- cell_fields(field, socket.assigns.vat?),
         %Client{} = client <- Clients.get_client(id) do
      {:noreply, open_cell(socket, client, field, Clients.change_client(client), fields)}
    else
      _refused -> {:noreply, close_cell(socket)}
    end
  end

  def handle_event("save_cell", %{"record_id" => id, "field" => field} = params, socket) do
    with fields when is_list(fields) <- cell_fields(field, socket.assigns.vat?),
         %Client{} = client <- Clients.get_client(id) do
      attrs = params |> Map.get("cell", %{}) |> cell_attrs(fields)

      if Clients.change_client(client, attrs).changes == %{} do
        {:noreply, close_cell(socket)}
      else
        case Clients.update_client(client, attrs) do
          {:ok, _client} ->
            {:noreply, socket |> close_cell() |> load_page()}

          {:error, changeset} ->
            {:noreply, open_cell(socket, client, field, changeset, fields)}
        end
      end
    else
      nil ->
        {:noreply,
         socket
         |> put_flash(:error, "That client no longer exists.")
         |> close_cell()
         |> load_page()}

      _refused ->
        {:noreply, close_cell(socket)}
    end
  end

  def handle_event("cancel_cell", _params, socket), do: {:noreply, close_cell(socket)}

  def handle_event("delete", %{"id" => id}, socket) do
    case Clients.get_client(id) do
      nil ->
        {:noreply, socket |> put_flash(:error, "That client no longer exists.") |> load_page()}

      client ->
        case Clients.delete_client(client, user_id: socket.assigns.current_scope.user.id) do
          {:ok, client} ->
            {:noreply,
             socket
             |> put_flash(:info, "#{client.name} moved to the Bin.")
             |> load_page()}

          {:error, _changeset} ->
            {:noreply, put_flash(socket, :error, "That client could not be deleted.")}
        end
    end
  end

  # The draft is now a client: its row replaces the draft row, and the URL
  # follows it so a reload reopens it. A create that lands after the panel
  # closed (its blur raced the close) must not reopen it.
  def handle_info({ClientFormComponent, {:created, client}}, socket) do
    socket = socket |> put_flash(:info, "#{client.name} added.") |> load_page()

    if socket.assigns.live_action == :new do
      {:noreply, push_patch(socket, to: ~p"/clients/#{client.id}/edit")}
    else
      {:noreply, socket}
    end
  end

  def handle_info({ClientFormComponent, {:updated, _client}}, socket) do
    {:noreply, load_page(socket)}
  end

  def handle_info({ClientFormComponent, {:done, client, outcome}}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, "#{client.name} #{if outcome == :created, do: "added", else: "saved"}.")
     |> load_page()
     |> push_patch(to: ~p"/clients")}
  end

  def handle_info({ClientFormComponent, {:draft_name, name}}, socket) do
    {:noreply, assign(socket, :draft_name, name)}
  end

  # Re-read so search, filter and sort still apply.
  def handle_info({event, _client}, socket)
      when event in [
             :client_created,
             :client_updated,
             :client_binned,
             :client_restored,
             :client_purged
           ] do
    {:noreply, load_page(socket)}
  end

  def handle_info({:clients_imported, _count}, socket), do: {:noreply, load_page(socket)}

  # The inputs each cell may change. Anything else is refused.
  defp cell_fields("name", _vat?), do: ~w(name)
  defp cell_fields("tax", false), do: ~w(gstin pan)
  defp cell_fields("tax", true), do: ~w(tax_number)
  defp cell_fields("email", _vat?), do: ~w(email)
  defp cell_fields("phone", _vat?), do: ~w(phone)

  defp cell_fields("address", vat?) do
    ~w(billing_line1 billing_line2 billing_city billing_state billing_pin) ++
      if(vat?, do: ~w(country), else: [])
  end

  defp cell_fields(_field, _vat?), do: nil

  defp cell_attrs(params, fields) when is_map(params), do: Map.take(params, fields)
  defp cell_attrs(_params, _fields), do: %{}

  defp open_cell(socket, client, field, changeset, fields) do
    assign(socket,
      editing_cell: {client.id, field},
      cell_form: to_form(changeset, as: "cell"),
      cell_errors: other_cell_errors(changeset, fields, "client")
    )
  end

  defp close_cell(socket), do: assign(socket, editing_cell: nil, cell_form: nil, cell_errors: [])

  defp load_page(socket) do
    result =
      Clients.page(
        search: socket.assigns.search,
        status: socket.assigns.status_filter,
        custom: socket.assigns.custom_filter,
        sort_field: socket.assigns.sort_field,
        sort_dir: socket.assigns.sort_dir,
        page: socket.assigns.page,
        per_page: socket.assigns.per_page
      )

    socket
    |> assign(:rows, result.rows)
    |> assign(:empty?, result.rows == [])
    |> assign(:has_next, result.has_next?)
    |> assign(:page, result.page)
    |> assign(:row_offset, (result.page - 1) * result.per_page)
  end

  def render(assigns) do
    assigns = assign(assigns, status_options: @status_options)

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active_nav={@active_nav}
      notifications={@notifications}
      unread_count={@unread_count}
    >
      <.header icon="hero-users">
        Clients
        <:subtitle>Manage your clients and their details</:subtitle>

        <:actions>
          <.link id="clients-create" patch={~p"/clients/new"} class={action_button_class()}>
            <.icon name="hero-plus" class="size-3.5" /> Create
          </.link>
        </:actions>
      </.header>

      <.view_bar id="clients-view-bar" name="All Clients">
        <.view_search id="clients-search" value={@search} placeholder="Search clients..." />

        <.custom_filters
          id="client-custom-filters"
          definitions={@filter_definitions}
          filters={@custom_filter}
        />

        <div class="dropdown dropdown-end">
          <div tabindex="0" role="button" class={filter_button_class()}>
            <.icon name="hero-funnel" class="size-3.5" /> {@status_filter}
          </div>

          <ul
            tabindex="0"
            class="dropdown-content menu z-20 mt-1 w-48 rounded-box border border-base-300 bg-base-100 p-1 text-sm shadow-lg"
          >
            <li :for={s <- @status_options}>
              <a phx-click="filter_status" phx-value-status={s}>{s}</a>
            </li>
          </ul>
        </div>

        <.options_menu id="clients-options">
          <:item>
            <.link
              id="clients-import"
              navigate={~p"/clients/import"}
              title="Add many clients from a CSV or Excel file"
            >
              <.icon name="hero-arrow-up-tray" class="size-4" /> Import
            </.link>
          </:item>
          <:item>
            <.link
              id="clients-export"
              href={
                ~p"/clients/export?#{[q: @search, status: @status_filter, custom: @custom_filter]}"
              }
            >
              <.icon name="hero-arrow-down-tray" class="size-4" /> Export
            </.link>
          </:item>
        </.options_menu>
      </.view_bar>

      <.card padding="p-0" class="flex flex-1 flex-col overflow-hidden">
        <.empty_state
          :if={@empty? and @live_action != :new}
          class="flex-1 justify-center"
          icon="hero-users"
          title={
            if @search == "" and @status_filter == "All Status" and @custom_filter == %{},
              do: "Add your first Client",
              else: "No clients match these filters"
          }
          description={
            if @search == "" and @status_filter == "All Status" and @custom_filter == %{},
              do:
                "No clients yet. Add them one by one, or bring them all in from another app's CSV or Excel export.",
              else: "Try a different search term or status."
          }
        >
          <:action :if={@search == "" and @status_filter == "All Status" and @custom_filter == %{}}>
            <div class="flex flex-wrap items-center justify-center gap-2">
              <.link
                id="clients-empty-add"
                patch={~p"/clients/new"}
                class={secondary_button_class()}
              >
                <.icon name="hero-plus" class="size-3.5" /> Add a Client
              </.link>
              <.link
                id="clients-empty-import"
                navigate={~p"/clients/import"}
                class={secondary_button_class()}
              >
                <.icon name="hero-arrow-up-tray" class="size-3.5" /> Import from CSV or Excel
              </.link>
            </div>
          </:action>
        </.empty_state>
        <div :if={not @empty? or @live_action == :new}>
          <div class="overflow-x-auto">
            <table class={[
              "table table-fixed",
              if(@column_definitions != [], do: "min-w-[76rem]", else: "min-w-[64rem]")
            ]}>
              <thead>
                <tr class={table_head_class()}>
                  <th class="w-14 text-center">S.No</th>

                  <th>
                    <.sortable_th label="Client Name" field={:name} icon="hero-building-office" />
                  </th>

                  <th class="w-44"><.col_head label="GSTIN" icon="hero-identification" /></th>

                  <th class="w-56"><.col_head label="Email" icon="hero-envelope" /></th>

                  <th class="w-36"><.col_head label="Phone" icon="hero-phone" /></th>

                  <th class="w-48"><.col_head label="Address" icon="hero-map-pin" /></th>

                  <th class="w-36">
                    <.sortable_th label="Outstanding" field={:outstanding} icon="hero-banknotes" />
                  </th>

                  <th
                    :for={definition <- @column_definitions}
                    id={"client-col-#{definition.key}"}
                    class="w-36 truncate"
                    title={definition.label}
                  >
                    {definition.label}
                  </th>

                  <th class="w-28"><.col_head label="Status" icon="hero-signal" /></th>

                  <th class="w-28">
                    <.col_head label="Actions" icon="hero-cursor-arrow-rays" />
                  </th>
                </tr>
              </thead>

              <tbody>
                <tr
                  :for={{row, index} <- Enum.with_index(@rows)}
                  id={"client-#{row.id}"}
                  class={[table_row_class(), editing?(@panel_client, row) && "bg-primary/5"]}
                >
                  <td class="whitespace-nowrap text-center text-(--qb-faint) tabular-nums">
                    {@row_offset + index + 1}
                  </td>

                  <td>
                    <div class="flex min-w-0 items-center gap-2">
                      <.client_avatar name={row.name} />
                      <.inline_cell
                        id={"client-#{row.id}-cell-name"}
                        class="flex-1"
                        record_id={row.id}
                        field="name"
                        label={"Edit the name of #{row.name}"}
                        form={open_form(@editing_cell, @cell_form, row.id, "name")}
                        other_errors={@cell_errors}
                      >
                        <span class="font-medium" title={row.name}>{row.name}</span>
                        <:editor :let={f}>
                          <.field field={f[:name]} label="Client name" required />
                        </:editor>
                      </.inline_cell>
                    </div>
                  </td>

                  <td class="whitespace-nowrap text-base-content/60 tabular-nums">
                    <.inline_cell
                      id={"client-#{row.id}-cell-tax"}
                      record_id={row.id}
                      field="tax"
                      label={"Edit the #{if @vat?, do: "tax number", else: "GSTIN"} of #{row.name}"}
                      form={open_form(@editing_cell, @cell_form, row.id, "tax")}
                      other_errors={@cell_errors}
                    >
                      {if @vat?, do: row.tax_number, else: row.gstin}
                      <:editor :let={f}>
                        <%= if @vat? do %>
                          <.field field={f[:tax_number]} label="Tax number" />
                        <% else %>
                          <.field field={f[:gstin]} label="GSTIN" />
                          <.field field={f[:pan]} label="PAN" />
                        <% end %>
                      </:editor>
                    </.inline_cell>
                  </td>

                  <td class="whitespace-nowrap text-base-content/60">
                    <.inline_cell
                      id={"client-#{row.id}-cell-email"}
                      record_id={row.id}
                      field="email"
                      label={"Edit the email of #{row.name}"}
                      form={open_form(@editing_cell, @cell_form, row.id, "email")}
                      other_errors={@cell_errors}
                    >
                      <span title={row.email}>{row.email}</span>
                      <:editor :let={f}>
                        <.field field={f[:email]} label="Email" type="email" />
                      </:editor>
                    </.inline_cell>
                  </td>

                  <td class="whitespace-nowrap text-base-content/60 tabular-nums">
                    <.inline_cell
                      id={"client-#{row.id}-cell-phone"}
                      record_id={row.id}
                      field="phone"
                      label={"Edit the phone of #{row.name}"}
                      form={open_form(@editing_cell, @cell_form, row.id, "phone")}
                      other_errors={@cell_errors}
                    >
                      {row.phone}
                      <:editor :let={f}>
                        <.field field={f[:phone]} label="Phone" type="tel" required />
                      </:editor>
                    </.inline_cell>
                  </td>

                  <td class="whitespace-nowrap text-base-content/60">
                    <.inline_cell
                      id={"client-#{row.id}-cell-address"}
                      record_id={row.id}
                      field="address"
                      label={"Edit the address of #{row.name}"}
                      form={open_form(@editing_cell, @cell_form, row.id, "address")}
                      other_errors={@cell_errors}
                      width="w-80"
                    >
                      <span title={address_line(row)}>{address_summary(row)}</span>
                      <:editor :let={f}>
                        <.field field={f[:billing_line1]} label="Address 1" required />
                        <.field field={f[:billing_line2]} label="Address 2" />
                        <div class="grid grid-cols-2 gap-2">
                          <.field field={f[:billing_city]} label="City" required />
                          <.field
                            field={f[:billing_pin]}
                            label={if @vat?, do: "Postal code", else: "PIN code"}
                            required={not @vat?}
                          />
                        </div>
                        <%= if @vat? do %>
                          <div class="grid grid-cols-2 gap-2">
                            <.field field={f[:billing_state]} label="State / region" />
                            <.field
                              field={f[:country]}
                              label="Country"
                              type="select"
                              options={ClientFormComponent.country_options()}
                              required
                            />
                          </div>
                        <% else %>
                          <.field
                            field={f[:billing_state]}
                            label="State"
                            type="select"
                            prompt="Select state"
                            options={EWayBillForm.states()}
                            required
                          />
                        <% end %>
                      </:editor>
                    </.inline_cell>
                  </td>

                  <td class="whitespace-nowrap font-medium tabular-nums">
                    {money(row.outstanding, @currency, decimals: 2, space: true)}
                  </td>

                  <td :for={definition <- @column_definitions} class="min-w-0">
                    <.custom_cell
                      definition={definition}
                      values={row.custom_fields}
                      currency={@currency}
                    />
                  </td>

                  <td class="whitespace-nowrap"><.status_badge status={row.status} /></td>

                  <td>
                    <div class="flex gap-1">
                      <.link
                        id={"view-client-#{row.id}"}
                        navigate={~p"/clients/#{row.id}"}
                        class={row_action_class()}
                        aria-label={"View #{row.name}"}
                      >
                        <.icon name="hero-eye" class="size-4" />
                      </.link>

                      <%!-- Opens upward on the lower rows so the menu stays inside the card. --%>
                      <div class={[
                        "dropdown dropdown-end",
                        index >= div(length(@rows), 2) && "dropdown-top"
                      ]}>
                        <div
                          tabindex="0"
                          role="button"
                          class={row_action_class()}
                          aria-label={"More actions for #{row.name}"}
                        >
                          <.icon name="hero-ellipsis-vertical" class="size-4" />
                        </div>

                        <ul
                          tabindex="0"
                          class="dropdown-content menu z-20 w-52 rounded-box border border-base-300 bg-base-100 p-1.5 shadow-lg"
                        >
                          <li>
                            <.link
                              id={"edit-client-#{row.id}"}
                              patch={~p"/clients/#{row.id}/edit"}
                            >
                              <.icon name="hero-pencil-square" class="size-4" /> Edit client
                            </.link>
                          </li>

                          <li>
                            <.link navigate={~p"/invoices?q=#{row.name}"}>
                              <.icon name="hero-document-text" class="size-4" /> View invoices
                            </.link>
                          </li>

                          <li>
                            <.link navigate={~p"/invoices/new"}>
                              <.icon name="hero-plus" class="size-4" /> New invoice
                            </.link>
                          </li>

                          <li class="menu-title px-3 pt-2 text-xs">Status</li>

                          <li :for={status <- Clients.statuses()}>
                            <button
                              type="button"
                              phx-click="set_status"
                              phx-value-id={row.id}
                              phx-value-status={status}
                              disabled={row.status == status}
                              class={row.status == status && "text-base-content/45"}
                            >
                              <.icon
                                name={
                                  if row.status == status,
                                    do: "hero-check-circle",
                                    else: "hero-arrow-right-circle"
                                }
                                class="size-4"
                              /> {status}
                            </button>
                          </li>
                        </ul>
                      </div>

                      <button
                        type="button"
                        id={"client-delete-#{row.id}"}
                        phx-click="delete"
                        phx-value-id={row.id}
                        data-confirm={"Move #{row.name} to the Bin? Its invoices are kept, and any recurring billing for it stops. It can be restored from the Bin."}
                        class={row_delete_class()}
                        aria-label={"Move #{row.name} to the Bin"}
                        title="Move to Bin"
                      >
                        <.icon name="hero-trash" class="size-4" />
                      </button>
                    </div>
                  </td>
                </tr>

                <tr
                  :if={@live_action == :new}
                  id="clients-draft"
                  class={[table_row_class(), "bg-primary/5"]}
                >
                  <td class="text-center text-primary">
                    <.icon name="hero-plus" class="size-3.5" />
                  </td>
                  <td class="bg-primary/5 outline-1 -outline-offset-1 outline-primary/50">
                    <div class="flex min-w-0 items-center gap-2">
                      <.client_avatar name={blank_to(@draft_name, "Untitled")} />
                      <span class={[
                        "truncate font-medium",
                        blank?(@draft_name) && "text-base-content/40"
                      ]}>
                        {blank_to(@draft_name, "Untitled")}
                      </span>
                    </div>
                  </td>
                  <td></td>
                  <td></td>
                  <td></td>
                  <td></td>
                  <td></td>
                  <td :for={_definition <- @column_definitions}></td>
                  <td></td>
                  <td></td>
                </tr>
                <.table_add_row
                  id="clients-add-new"
                  patch={~p"/clients/new"}
                  columns={9 + length(@column_definitions)}
                />
              </tbody>
            </table>
          </div>
        </div>

        <div
          :if={not @empty?}
          class="mt-auto flex items-center justify-end border-t border-base-300 px-2 py-1.5"
        >
          <.pagination current_page={@page} has_next={@has_next} fit_rows />
        </div>
      </.card>

      <Layouts.side_panel
        :if={@panel_client}
        id="client-panel"
        label={@page_title}
        on_close={JS.patch(~p"/clients")}
      >
        <.live_component
          module={ClientFormComponent}
          id="client-panel-form"
          client={@panel_client}
          current_scope={@current_scope}
        />
      </Layouts.side_panel>
    </Layouts.app>
    """
  end

  defp editing?(%Client{id: id}, %{id: id}) when not is_nil(id), do: true
  defp editing?(_panel_client, _row), do: false

  defp open_form({id, field}, form, id, field), do: form
  defp open_form(_editing, _form, _id, _field), do: nil

  # "Pune, Maharashtra": the state without its GST code.
  defp address_summary(client) do
    state = client.billing_state && String.replace(client.billing_state, ~r/\s*\(\d+\)$/, "")

    [client.billing_city, state]
    |> Enum.reject(&blank?/1)
    |> Enum.join(", ")
  end

  defp address_line(client) do
    [
      client.billing_line1,
      client.billing_line2,
      client.billing_city,
      client.billing_state,
      client.billing_pin
    ]
    |> Enum.reject(&blank?/1)
    |> Enum.join(", ")
  end

  defp blank?(value), do: value in [nil, ""]
  defp blank_to(value, default), do: if(blank?(value), do: default, else: value)
end
