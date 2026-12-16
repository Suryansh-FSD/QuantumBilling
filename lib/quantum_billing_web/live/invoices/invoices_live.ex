defmodule QuantumBillingWeb.InvoicesLive do
  @moduledoc """
  The Invoices list: search, status filter, sorting and pagination, all done
  in the database by `Invoices.page/1`. Only the visible rows are held.

  `/invoices/new` (`?quotation=ID` converts an accepted quotation) and
  `/invoices/:id/edit` open the editor, `InvoiceFormComponent`, in a side
  panel over the list. It starts at full width, for the lines.

  A draft's due date and payment terms are also edited in place
  (`inline_cell/1`). Totals, client and tax are edited only in the panel, and
  an issued invoice's cells are read-only.
  """
  use QuantumBillingWeb, :live_view

  import QuantumBillingWeb.CustomFieldComponents,
    only: [custom_cell: 1, custom_filters: 1, list_definitions: 1, put_filter: 4]

  alias QuantumBilling.CustomFields
  alias QuantumBilling.Invoices
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Quotations
  alias QuantumBilling.Quotations.Quotation
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.Organization
  alias QuantumBillingWeb.InvoiceFormComponent
  alias QuantumBillingWeb.LiveRefresh

  @per_page 10

  @status_options [
    "All Status",
    "E-Invoice Generated",
    "Pending E-Invoice",
    "Draft",
    "E-Invoice Failed",
    "Paid",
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
     |> assign(:per_page, @per_page)
     |> assign(:loaded?, false)
     |> assign(:panel_invoice, nil)
     |> assign(:from_quotation, nil)
     |> close_cell()}
  end

  # Applies a search or status from the URL before the first render. Opening
  # or closing the panel keeps the page the list is on.
  def handle_params(params, _uri, socket) do
    search = param(params, "q", socket.assigns.search)
    status = status_param(params, socket.assigns.status_filter)

    socket =
      if socket.assigns.loaded? and search == socket.assigns.search and
           status == socket.assigns.status_filter do
        socket
      else
        socket
        |> assign(search: search, status_filter: status, page: 1, loaded?: true)
        |> load_page()
      end

    {:noreply, apply_action(socket, socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :index, _params) do
    socket
    |> assign(:page_title, "Invoices")
    |> assign(panel_invoice: nil, from_quotation: nil)
  end

  defp apply_action(socket, :new, %{"quotation" => id}) do
    case Quotations.get_quotation(id) do
      nil ->
        socket
        |> put_flash(:error, "That quotation does not exist.")
        |> push_navigate(to: ~p"/quotations")

      %Quotation{} = quotation ->
        # Only an Accepted quotation with no invoice yet opens the form; the
        # save checks again under a lock.
        if Quotations.convertible?(quotation) do
          socket
          |> assign(:page_title, new_title())
          |> assign(panel_invoice: %Invoice{}, from_quotation: quotation)
        else
          socket
          |> put_flash(:error, not_convertible_message(quotation))
          |> push_navigate(to: ~p"/quotations/#{quotation.id}")
        end
    end
  end

  defp apply_action(socket, :new, _params) do
    socket
    |> assign(:page_title, new_title())
    |> assign(panel_invoice: %Invoice{}, from_quotation: nil)
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    case Invoices.get_invoice(id) do
      nil ->
        socket
        |> put_flash(:error, "That invoice does not exist.")
        |> push_navigate(to: ~p"/invoices")

      invoice ->
        socket
        |> assign(:page_title, "Edit #{invoice.invoice_number}")
        |> assign(panel_invoice: invoice, from_quotation: nil)
    end
  end

  defp new_title do
    if Organization.vat?(Settings.get_organization()),
      do: "Create New Invoice",
      else: "Create New GST Invoice"
  end

  defp not_convertible_message(%Quotation{invoice: %Invoice{invoice_number: number}}),
    do: "This quotation was already converted to #{number}."

  defp not_convertible_message(_quotation),
    do: "Only an accepted quotation can be converted. Accept it first."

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

  # Inline cells, drafts only. Each event re-reads the invoice and allowlists
  # the field, so a forged one can't touch an issued invoice or another field.
  def handle_event("edit_cell", %{"id" => id, "field" => field}, socket) do
    with fields when is_list(fields) <- cell_fields(field),
         %Invoice{status: "Draft"} = invoice <- Invoices.get_invoice(id) do
      {:noreply,
       socket
       |> open_cell(invoice, field, Invoices.change_invoice(invoice), fields)
       |> assign(:cell_base, cell_values(invoice, fields))}
    else
      _refused -> {:noreply, close_cell(socket)}
    end
  end

  def handle_event("save_cell", %{"record_id" => id, "field" => field} = params, socket) do
    with fields when is_list(fields) <- cell_fields(field),
         %Invoice{status: "Draft"} = invoice <- Invoices.get_invoice(id) do
      # Compared with what the editor opened with, not with what is stored now.
      base = cell_base(socket, invoice, field, fields)
      attrs = params |> Map.get("cell", %{}) |> cell_attrs(fields) |> follow_terms(base, invoice)

      cond do
        unchanged?(base, attrs) ->
          {:noreply, close_cell(socket)}

        # Another session changed the cell since it opened: writing now would
        # put back the value this editor started from.
        base != cell_values(invoice, fields) ->
          {:noreply, cell_not_saved(socket, "This invoice changed while you were editing it.")}

        true ->
          save_cell(socket, invoice, field, fields, attrs)
      end
    else
      _refused -> {:noreply, cell_not_saved(socket, "This invoice is no longer a draft.")}
    end
  end

  def handle_event("cancel_cell", _params, socket), do: {:noreply, close_cell(socket)}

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

  # The draft is now an invoice with a number: the URL follows it so a reload
  # reopens it. A create that lands after the panel closed (its blur raced the
  # close) must not reopen it.
  def handle_info({InvoiceFormComponent, {:created, invoice}}, socket) do
    socket =
      socket
      |> put_flash(:info, InvoiceFormComponent.saved_message(:created, invoice))
      |> load_page()

    if socket.assigns.live_action == :new do
      {:noreply, push_patch(socket, to: ~p"/invoices/#{invoice.id}/edit")}
    else
      {:noreply, socket}
    end
  end

  def handle_info({InvoiceFormComponent, {:updated, _invoice}}, socket) do
    {:noreply, load_page(socket)}
  end

  def handle_info({InvoiceFormComponent, {:done, invoice, outcome}}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, InvoiceFormComponent.saved_message(outcome, invoice))
     |> load_page()
     |> push_patch(to: ~p"/invoices")}
  end

  # The HSN "please verify" note times out in the LiveView process; the form
  # that shows it is the panel's component.
  def handle_info({:clear_hsn_notice, note}, socket) do
    send_update(InvoiceFormComponent, id: "invoice-panel-form", clear_hsn_notice: note)
    {:noreply, socket}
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
            patch={~p"/invoices/new"}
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
          :if={@empty? and @live_action != :new}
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
        <div :if={not @empty? or @live_action == :new}>
          <%!-- Wider than a phone: it scrolls sideways inside the card, the pages below stay put. --%>
          <div class="overflow-x-auto">
            <table
              class="table table-fixed"
              style={"min-width: #{table_min_width(@column_definitions)}rem"}
            >
              <thead>
                <tr class={table_head_class()}>
                  <th class="w-14 text-center">S.No</th>

                  <th class="w-32">
                    <.sortable_th label="Invoice" field={:seq} />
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

                  <th class="w-28">
                    <.col_head label="Actions" icon="hero-cursor-arrow-rays" />
                  </th>
                </tr>
              </thead>

              <tbody>
                <%!-- The serial continues across pages. --%>
                <tr
                  :for={{row, index} <- Enum.with_index(@rows)}
                  id={"invoice-#{row.id}"}
                  class={[table_row_class(), editing?(@panel_invoice, row) && "bg-primary/5"]}
                >
                  <td class="whitespace-nowrap text-center text-(--qb-faint) tabular-nums">
                    {@row_offset + index + 1}
                  </td>

                  <td class="truncate whitespace-nowrap font-medium">{row.number}</td>

                  <td class="truncate whitespace-nowrap" title={row.client}>{row.client}</td>

                  <td class="whitespace-nowrap text-base-content/60">
                    {format_date(row.invoice_date)}
                  </td>

                  <td class="whitespace-nowrap text-base-content/60">
                    <.inline_cell
                      id={"invoice-#{row.id}-cell-due"}
                      record_id={row.id}
                      field="due"
                      editable={row.status == "Draft"}
                      label={"Edit the due date of #{row.number}"}
                      form={open_form(@editing_cell, @cell_form, row.id, "due")}
                      other_errors={@cell_errors}
                      width="w-64"
                    >
                      {format_date(row.due_date)}
                      <:editor :let={f}>
                        <.field
                          field={f[:payment_terms]}
                          label="Payment terms"
                          type="select"
                          options={Invoice.payment_terms()}
                          prompt="Choose terms"
                        />
                        <.field field={f[:due_date]} label="Due date" type="date" required />
                      </:editor>
                    </.inline_cell>
                  </td>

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

                      <.row_menu id={"invoice-menu-#{row.id}"} label="More actions" class="w-48">
                        <li>
                          <.link id={"edit-invoice-#{row.id}"} patch={~p"/invoices/#{row.id}/edit"}>
                            <.icon name="hero-pencil-square" class="size-4" /> Edit
                          </.link>
                        </li>

                        <li>
                          <%!-- Real navigation: the print view is a plain page. --%>
                          <.link href={~p"/invoices/#{row.id}/pdf/download"}>
                            <.icon name="hero-arrow-down-tray" class="size-4" /> Download as PDF
                          </.link>
                        </li>
                      </.row_menu>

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

                <.table_draft_row
                  :if={@live_action == :new}
                  id="invoices-draft"
                  label="Untitled invoice"
                  columns={8 + length(@column_definitions)}
                />
                <.table_add_row
                  id="invoices-add-new"
                  patch={~p"/invoices/new"}
                  columns={8 + length(@column_definitions)}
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

      <%!-- Closing saves a draft's last change first, even one made without
           leaving a field (adding a line), then goes back to the list. --%>
      <Layouts.side_panel
        :if={@panel_invoice}
        id="invoice-panel"
        label={@page_title}
        expandable
        on_close={JS.push("autosave", target: "#invoice-form") |> JS.patch(~p"/invoices")}
      >
        <.live_component
          module={InvoiceFormComponent}
          id="invoice-panel-form"
          invoice={@panel_invoice}
          from_quotation={@from_quotation}
          current_scope={@current_scope}
        />
      </Layouts.side_panel>
    </Layouts.app>
    """
  end

  # Draft-only under the row lock: issued or binned since the re-read is refused.
  defp save_cell(socket, invoice, field, fields, attrs) do
    # The design goes along, or the save would switch it to the default.
    attrs = Map.put(attrs, "template_id", invoice.template_id)

    case Invoices.update_invoice(invoice, attrs, draft_only: true) do
      {:ok, _invoice} ->
        {:noreply, socket |> close_cell() |> load_page()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, open_cell(socket, invoice, field, changeset, fields)}

      {:error, _not_draft_or_binned} ->
        {:noreply, cell_not_saved(socket, "This invoice is no longer a draft.")}
    end
  end

  # The row reloads, so it no longer offers an edit that can't be made.
  defp cell_not_saved(socket, reason) do
    socket
    |> put_flash(:error, "Not saved. " <> reason <> " Review it and try again.")
    |> close_cell()
    |> load_page()
  end

  # The inputs each cell may change. Anything else is refused.
  defp cell_fields("due"), do: ~w(due_date payment_terms)
  defp cell_fields(_field), do: nil

  defp cell_attrs(params, fields) when is_map(params), do: Map.take(params, fields)
  defp cell_attrs(_params, _fields), do: %{}

  # Picking new terms moves the due date with them, unless it was changed too.
  defp follow_terms(%{"payment_terms" => term, "due_date" => due} = attrs, base, invoice)
       when is_binary(term) do
    due_date =
      (term != base["payment_terms"] and due == base["due_date"]) &&
        Invoice.due_date_for(invoice.invoice_date, term)

    if due_date, do: Map.put(attrs, "due_date", Date.to_iso8601(due_date)), else: attrs
  end

  defp follow_terms(attrs, _base, _invoice), do: attrs

  defp unchanged?(base, attrs) do
    Enum.all?(attrs, fn {key, value} -> Map.get(base, key) == to_string(value) end)
  end

  defp cell_values(invoice, fields) do
    Map.new(fields, fn key -> {key, to_string(Map.get(invoice, String.to_existing_atom(key)))} end)
  end

  # The values this cell's editor opened with; a save with no editor open (a
  # forged event) starts from what is stored.
  defp cell_base(%{assigns: %{editing_cell: {id, field}, cell_base: base}}, %{id: id}, field, _f)
       when is_map(base),
       do: base

  defp cell_base(_socket, invoice, _field, fields), do: cell_values(invoice, fields)

  defp open_cell(socket, invoice, field, changeset, fields) do
    assign(socket,
      editing_cell: {invoice.id, field},
      cell_form: to_form(changeset, as: "cell"),
      cell_errors: other_cell_errors(changeset, fields, "invoice")
    )
  end

  defp close_cell(socket),
    do: assign(socket, editing_cell: nil, cell_form: nil, cell_errors: [], cell_base: nil)

  defp open_form({id, field}, form, id, field), do: form
  defp open_form(_editing, _form, _id, _field), do: nil

  defp editing?(%Invoice{id: id}, %{id: id}) when not is_nil(id), do: true
  defp editing?(_panel, _row), do: false

  # The fixed columns come to 54.5rem; the Client column takes what's left, so
  # the table keeps 12rem for it, and 9rem for each custom column.
  defp table_min_width(column_definitions), do: 54.5 + 12 + 9 * length(column_definitions)
end
