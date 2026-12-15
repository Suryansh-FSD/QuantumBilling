defmodule QuantumBillingWeb.InvoicesLive do
  @moduledoc """
  The Invoices list: search, status filter, sorting and pagination, all done
  in the database by `Invoices.page/1`. Only the visible rows are held.
  """
  use QuantumBillingWeb, :live_view

  import QuantumBillingWeb.CustomFieldComponents,
    only: [custom_cell: 1, custom_filters: 1, list_definitions: 1, put_filter: 4]

  alias QuantumBilling.CustomFields
  alias QuantumBilling.Invoices
  alias QuantumBillingWeb.LiveRefresh

  @per_page 10

  @status_options [
    "All Status",
    "E-Invoice Generated",
    "Pending E-Invoice",
    "Draft",
    "E-Invoice Failed",
    "Credited",
    "Cancelled"
  ]

  def mount(_params, _session, socket) do
    if connected?(socket), do: Invoices.subscribe()

    definitions = CustomFields.active_definitions("invoice")

    {:ok,
     socket
     |> assign(:column_definitions, list_definitions(definitions))
     |> assign(:filter_definitions, CustomFields.filter_definitions(definitions))
     |> assign(:custom_filter, %{})
     |> assign(:page_title, "Invoices")
     |> assign(:active_nav, :invoices)
     |> assign(:search, "")
     |> assign(:status_filter, "All Status")
     |> assign(:sort_field, :invoice_date)
     |> assign(:sort_dir, :desc)
     |> assign(:page, 1)
     |> assign(:per_page, @per_page)}
  end

  # Applies a search or status from the URL before the first render.
  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(:search, param(params, "q", socket.assigns.search))
     |> assign(:status_filter, status_param(params, socket.assigns.status_filter))
     |> assign(:page, 1)
     |> load_page()}
  end

  defp param(params, key, fallback) do
    case Map.get(params, key) do
      value when is_binary(value) -> value
      _missing -> fallback
    end
  end

  # Allowlisted status.
  defp status_param(params, fallback) do
    case Map.get(params, "status") do
      status when status in @status_options -> status
      _unknown -> fallback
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
    case Enum.find(Invoices.sortable_fields(), &(to_string(&1) == field_str)) do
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

  def handle_event("delete", %{"id" => id}, socket) do
    case Invoices.get_invoice(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "That invoice no longer exists.")}

      invoice ->
        case Invoices.delete_invoice(invoice, user_id: socket.assigns.current_scope.user.id) do
          {:ok, invoice} ->
            {:noreply,
             socket
             |> put_flash(:info, "Invoice #{invoice.invoice_number} moved to the Bin.")
             |> load_page()}

          {:error, _changeset} ->
            {:noreply, put_flash(socket, :error, "That invoice could not be deleted.")}
        end
    end
  end

  # Throttled: a burst of writes, like the nightly recurring sweep, reloads once per window.
  def handle_info({:invoice_changed, _invoice}, socket) do
    {:noreply, LiveRefresh.changed(socket, &load_page/1)}
  end

  def handle_info(:live_refresh_window_closed, socket) do
    {:noreply, LiveRefresh.window_closed(socket, &load_page/1)}
  end

  # The context clamps the page number, so deleting the last row stays on a real page.
  defp load_page(socket) do
    result =
      Invoices.page(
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
      <.header icon="hero-document-text">
        Invoices
        <:subtitle>Manage and track all your GST invoices</:subtitle>

        <:actions>
          <.link
            id="invoices-create"
            navigate={~p"/invoices/new"}
            class={action_button_class()}
            title="Create New GST Invoice"
          >
            <.icon name="hero-plus" class="size-3.5" /> Create
          </.link>
        </:actions>
      </.header>

      <.view_bar id="invoices-view-bar" name="All Invoices">
        <.view_search id="invoice-search" value={@search} placeholder="Search invoices..." />

        <.custom_filters
          id="invoice-custom-filters"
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

        <.options_menu id="invoices-options">
          <:item>
            <.link id="invoices-export" href={~p"/reports/export"}>
              <.icon name="hero-arrow-down-tray" class="size-4" /> Export
            </.link>
          </:item>
        </.options_menu>
      </.view_bar>

      <.card padding="p-0" class="flex flex-1 flex-col overflow-hidden">
        <.empty_state
          :if={@empty?}
          class="flex-1 justify-center"
          icon="hero-document-text"
          title={
            if @search == "" and @status_filter == "All Status" and @custom_filter == %{},
              do: "No invoices yet",
              else: "No invoices match these filters"
          }
          description={
            if @search == "" and @status_filter == "All Status" and @custom_filter == %{},
              do: "GST invoices you create will appear here.",
              else: "Try a different search term or status."
          }
        />
        <div :if={not @empty?}>
          <div class={@column_definitions != [] && "overflow-x-auto"}>
            <table class={["table table-fixed", @column_definitions != [] && "min-w-[64rem]"]}>
              <thead>
                <tr class={table_head_class()}>
                  <th class="w-12 text-center">#</th>

                  <th class="w-32">
                    <.sortable_th label="Invoice" field={:seq} icon="hero-hashtag" />
                  </th>

                  <th><.col_head label="Client" icon="hero-building-office" /></th>

                  <th class="w-32">
                    <.sortable_th label="Invoice Date" field={:invoice_date} icon="hero-calendar" />
                  </th>

                  <th class="w-32">
                    <.sortable_th label="Due Date" field={:due_date} icon="hero-calendar-days" />
                  </th>

                  <th class="w-36"><.col_head label="Total Amount" icon="hero-banknotes" /></th>

                  <th
                    :for={definition <- @column_definitions}
                    id={"invoice-col-#{definition.key}"}
                    class="w-36 truncate"
                    title={definition.label}
                  >
                    {definition.label}
                  </th>

                  <th class="w-44"><.col_head label="Status" icon="hero-signal" /></th>

                  <th class="w-28"><span class="sr-only">Actions</span></th>
                </tr>
              </thead>

              <tbody>
                <%!-- The serial continues across pages. --%>
                <tr
                  :for={{row, index} <- Enum.with_index(@rows)}
                  id={"invoice-#{row.id}"}
                  class={table_row_class()}
                >
                  <td class="whitespace-nowrap text-center text-(--qb-faint) tabular-nums">
                    {@row_offset + index + 1}
                  </td>

                  <td class="truncate whitespace-nowrap font-medium">{row.number}</td>

                  <td class="truncate whitespace-nowrap" title={row.client}>{row.client}</td>

                  <td class="whitespace-nowrap text-base-content/60">
                    {format_date(row.invoice_date)}
                  </td>

                  <td class="whitespace-nowrap text-base-content/60">{format_date(row.due_date)}</td>

                  <td class="whitespace-nowrap font-medium tabular-nums">
                    {money(row.amount, row.currency)}
                  </td>

                  <td :for={definition <- @column_definitions} class="min-w-0">
                    <.custom_cell
                      definition={definition}
                      values={row.custom_fields}
                      currency={row.currency}
                    />
                  </td>

                  <td class="whitespace-nowrap"><.status_badge status={row.status} /></td>

                  <td>
                    <div class="flex gap-1">
                      <.link
                        navigate={~p"/invoices/#{row.id}"}
                        class={row_action_class()}
                        aria-label="View invoice"
                      >
                        <.icon name="hero-eye" class="size-4" />
                      </.link>

                      <div class="dropdown dropdown-end">
                        <div
                          tabindex="0"
                          role="button"
                          class={row_action_class()}
                          aria-label="More actions"
                        >
                          <.icon name="hero-ellipsis-vertical" class="size-4" />
                        </div>

                        <ul
                          tabindex="0"
                          class="dropdown-content menu z-10 mt-1 w-48 rounded-box border border-base-300 bg-base-100 p-1.5 text-sm shadow-lg"
                        >
                          <li>
                            <.link navigate={~p"/invoices/#{row.id}/edit"}>
                              <.icon name="hero-pencil-square" class="size-4" /> Edit
                            </.link>
                          </li>

                          <li>
                            <%!-- Real navigation: the print view is a plain page. --%>
                            <.link href={~p"/invoices/#{row.id}/pdf/download"}>
                              <.icon name="hero-arrow-down-tray" class="size-4" /> Download as PDF
                            </.link>
                          </li>
                        </ul>
                      </div>

                      <button
                        type="button"
                        id={"invoice-delete-#{row.id}"}
                        phx-click="delete"
                        phx-value-id={row.id}
                        data-confirm={"Move #{row.number} to the Bin? It can be restored from there."}
                        class={row_delete_class()}
                        aria-label="Move invoice to the Bin"
                        title="Move to Bin"
                      >
                        <.icon name="hero-trash" class="size-4" />
                      </button>
                    </div>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>

        <div
          :if={not @empty?}
          class="mt-auto flex items-center justify-between border-t border-base-300 px-2 py-1.5"
        >
          <.link
            id="invoices-add-new"
            navigate={~p"/invoices/new"}
            class="inline-flex items-center gap-1 text-sm text-base-content/50 hover:text-base-content"
          >
            <.icon name="hero-plus" class="size-3.5" /> Add New
          </.link>
          <.pagination current_page={@page} has_next={@has_next} fit_rows />
        </div>
      </.card>
    </Layouts.app>
    """
  end
end
