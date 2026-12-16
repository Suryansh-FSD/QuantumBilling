defmodule QuantumBillingWeb.QuotationsLive do
  @moduledoc """
  The Quotations list: search, status tabs with counts (Expired included),
  sorting and pagination, all done in the database by `Quotations.page/1`.

  `/quotations/new` and `/quotations/:id/edit` open the editor,
  `QuotationFormComponent`, in a side panel over the list. It starts at full
  width, for the lines.

  A draft's valid-until date is also edited in place (`inline_cell/1`). The
  rows are a stream, so opening or closing a cell re-streams the page.
  """
  use QuantumBillingWeb, :live_view

  alias QuantumBilling.Quotations
  alias QuantumBilling.Quotations.Quotation
  alias QuantumBillingWeb.QuotationFormComponent

  @per_page 10

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Quotations")
     |> assign(:active_nav, :quotations)
     |> assign(:search, "")
     |> assign(:status_filter, "All")
     |> assign(:sort_field, :quotation_date)
     |> assign(:sort_dir, :desc)
     |> assign(:page, 1)
     |> assign(:per_page, @per_page)
     |> assign(:row_offset, 0)
     |> assign(:loaded?, false)
     |> assign(:panel_quotation, nil)
     |> close_cell()
     |> stream_configure(:quotations, dom_id: &"quotation-#{&1.id}")
     |> stream(:quotations, [])}
  end

  # Applies a search or status from the URL before the first render. Opening
  # or closing the panel keeps the page the list is on.
  def handle_params(params, _uri, socket) do
    status =
      case params["status"] do
        status when is_binary(status) -> if status in Quotation.filters(), do: status, else: "All"
        _missing -> socket.assigns.status_filter
      end

    search = if is_binary(params["q"]), do: params["q"], else: socket.assigns.search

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
    assign(socket, page_title: "Quotations", panel_quotation: nil)
  end

  defp apply_action(socket, :new, _params) do
    assign(socket, page_title: "New Quotation", panel_quotation: %Quotation{})
  end

  # Only a Draft or Sent quotation can be edited; any other goes back to its page.
  defp apply_action(socket, :edit, %{"id" => id}) do
    case Quotations.get_quotation(id) do
      nil ->
        socket
        |> put_flash(:error, "That quotation does not exist.")
        |> push_navigate(to: ~p"/quotations")

      %Quotation{} = quotation ->
        if Quotation.editable?(quotation) do
          assign(socket, page_title: "Edit #{quotation.number}", panel_quotation: quotation)
        else
          socket
          |> put_flash(
            :error,
            "An #{String.downcase(quotation.status)} quotation can't be edited."
          )
          |> push_navigate(to: ~p"/quotations/#{quotation}")
        end
    end
  end

  def handle_event("search", %{"q" => q}, socket) do
    {:noreply, socket |> assign(:search, q) |> assign(:page, 1) |> load_page()}
  end

  def handle_event("filter_status", %{"status" => status}, socket) do
    # Allowlisted: the status comes from the browser.
    status = if status in Quotation.filters(), do: status, else: "All"
    {:noreply, socket |> assign(:status_filter, status) |> assign(:page, 1) |> load_page()}
  end

  def handle_event("sort", %{"field" => field_str}, socket) do
    case Enum.find(Quotations.sortable_fields(), &(to_string(&1) == field_str)) do
      nil ->
        {:noreply, socket}

      field ->
        dir =
          cond do
            socket.assigns.sort_field != field -> :asc
            socket.assigns.sort_dir == :asc -> :desc
            true -> :asc
          end

        {:noreply, socket |> assign(sort_field: field, sort_dir: dir, page: 1) |> load_page()}
    end
  end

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
    with %Quotation{} = quotation <- Quotations.get_quotation(id),
         {:ok, deleted} <- Quotations.delete_quotation(socket.assigns.current_scope, quotation) do
      {:noreply,
       socket
       |> put_flash(:info, "Quotation #{deleted.number} moved to the Bin.")
       |> load_page()}
    else
      nil ->
        {:noreply, put_flash(socket, :error, "That quotation no longer exists.")}

      {:error, :converted} ->
        {:noreply, put_flash(socket, :error, "A converted quotation is kept with its invoice.")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "That quotation could not be deleted.")}
    end
  end

  # Inline cells, drafts only. Each event re-reads the quotation and allowlists
  # the field, so a forged one can't touch a sent quotation or another field.
  def handle_event("edit_cell", %{"id" => id, "field" => field}, socket) do
    with fields when is_list(fields) <- cell_fields(field),
         %Quotation{status: "Draft"} = quotation <- Quotations.get_quotation(id) do
      changeset = Quotations.change_quotation(quotation)
      {:noreply, socket |> open_cell(quotation, field, changeset, fields) |> load_page()}
    else
      _refused -> {:noreply, socket |> close_cell() |> load_page()}
    end
  end

  def handle_event("save_cell", %{"record_id" => id, "field" => field} = params, socket) do
    with fields when is_list(fields) <- cell_fields(field),
         %Quotation{status: "Draft"} = quotation <- Quotations.get_quotation(id) do
      attrs = params |> Map.get("cell", %{}) |> cell_attrs(fields)

      if unchanged?(quotation, attrs) do
        {:noreply, socket |> close_cell() |> load_page()}
      else
        save_cell(socket, quotation, field, attrs, fields)
      end
    else
      _refused -> {:noreply, socket |> close_cell() |> load_page()}
    end
  end

  def handle_event("cancel_cell", _params, socket),
    do: {:noreply, socket |> close_cell() |> load_page()}

  def handle_info({QuotationFormComponent, {:created, quotation}}, socket) do
    socket =
      socket
      |> put_flash(:info, QuotationFormComponent.saved_message(:created, quotation))
      |> load_page()

    if socket.assigns.live_action == :new do
      {:noreply, push_patch(socket, to: ~p"/quotations/#{quotation.id}/edit")}
    else
      {:noreply, socket}
    end
  end

  def handle_info({QuotationFormComponent, {:updated, _quotation}}, socket) do
    {:noreply, load_page(socket)}
  end

  def handle_info({QuotationFormComponent, {:done, quotation, outcome}}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, QuotationFormComponent.saved_message(outcome, quotation))
     |> load_page()
     |> push_patch(to: ~p"/quotations")}
  end

  # The HSN "please verify" note times out in the LiveView process; the form
  # that shows it is the panel's component.
  def handle_info({:clear_hsn_notice, note}, socket) do
    send_update(QuotationFormComponent, id: "quotation-panel-form", clear_hsn_notice: note)
    {:noreply, socket}
  end

  # The design goes along, or the save would switch it to the default. Draft-only
  # under the write lock: one sent since the re-read gets no Sent revision.
  defp save_cell(socket, quotation, field, attrs, fields) do
    attrs = Map.put(attrs, "template_id", quotation.template_id)
    scope = socket.assigns.current_scope

    case Quotations.update_quotation(scope, quotation, attrs, draft_only: true) do
      {:ok, _quotation} ->
        {:noreply, socket |> close_cell() |> load_page()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, socket |> open_cell(quotation, field, changeset, fields) |> load_page()}

      {:error, _reason} ->
        {:noreply,
         socket
         |> put_flash(:error, "That quotation changed or can no longer be edited.")
         |> close_cell()
         |> load_page()}
    end
  end

  # The inputs each cell may change. Anything else is refused.
  defp cell_fields("valid_until"), do: ~w(valid_until)
  defp cell_fields(_field), do: nil

  defp cell_attrs(params, fields) when is_map(params), do: Map.take(params, fields)
  defp cell_attrs(_params, _fields), do: %{}

  defp unchanged?(quotation, attrs) do
    Enum.all?(attrs, fn {key, value} ->
      to_string(Map.get(quotation, String.to_existing_atom(key))) == to_string(value)
    end)
  end

  defp open_cell(socket, quotation, field, changeset, fields) do
    assign(socket,
      editing_cell: {quotation.id, field},
      cell_form: to_form(changeset, as: "cell"),
      cell_errors: other_cell_errors(changeset, fields, "quotation")
    )
  end

  defp close_cell(socket), do: assign(socket, editing_cell: nil, cell_form: nil, cell_errors: [])

  defp open_form({id, field}, form, id, field), do: form
  defp open_form(_editing, _form, _id, _field), do: nil

  defp load_page(socket) do
    today = Quotations.today()

    result =
      Quotations.page(
        search: socket.assigns.search,
        status: socket.assigns.status_filter,
        today: today,
        sort_field: socket.assigns.sort_field,
        sort_dir: socket.assigns.sort_dir,
        page: socket.assigns.page,
        per_page: socket.assigns.per_page
      )

    socket
    |> assign(:today, today)
    |> assign(:counts, Quotations.status_counts(today))
    |> assign(:empty?, result.rows == [])
    |> assign(:has_next, result.has_next?)
    |> assign(:page, result.page)
    |> assign(:row_offset, (result.page - 1) * result.per_page)
    |> stream(:quotations, result.rows, reset: true)
  end

  def render(assigns) do
    assigns =
      assign(assigns,
        tabs: ["All" | Quotation.filters()],
        filtered?: assigns.search != "" or assigns.status_filter != "All"
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active_nav={@active_nav}
      notifications={@notifications}
      unread_count={@unread_count}
    >
      <.header icon="hero-clipboard-document-list">
        Quotations
        <:subtitle>Estimates you send before invoicing. They never count towards GST.</:subtitle>

        <:actions>
          <.link
            id="new-quotation"
            patch={~p"/quotations/new"}
            class={action_button_class()}
            title="New Quotation"
          >
            <.icon name="hero-plus" class="size-3.5" /> Create
          </.link>
        </:actions>
      </.header>

      <.view_bar
        id="quotations-view-bar"
        name="All Quotations"
        count={tab_count(@counts, "All")}
      >
        <.view_search
          id="quotation-search"
          value={@search}
          placeholder="Search number or client..."
        />

        <div id="quotation-status-tabs" role="tablist" class="flex flex-wrap items-center gap-0.5">
          <button
            :for={tab <- @tabs}
            id={"quotation-status-#{String.downcase(tab)}"}
            type="button"
            role="tab"
            aria-selected={to_string(@status_filter == tab)}
            phx-click="filter_status"
            phx-value-status={tab}
            class={[
              "inline-flex h-6 items-center gap-1 rounded-field px-1.5 text-sm transition-colors",
              if(@status_filter == tab,
                do: "bg-base-200 font-medium text-base-content",
                else: "text-base-content/60 hover:bg-base-200 hover:text-base-content"
              )
            ]}
          >
            {tab}
            <span class="text-xs text-base-content/45 tabular-nums">
              {tab_count(@counts, tab)}
            </span>
          </button>
        </div>
      </.view_bar>

      <.card padding="p-0" class="flex flex-1 flex-col overflow-hidden">
        <.empty_state
          :if={@empty? and @live_action != :new}
          class="flex-1 justify-center"
          icon="hero-clipboard-document-list"
          title={if @filtered?, do: "No quotations match", else: "Add your first Quotation"}
          description={
            if @filtered?,
              do: "Try a different search term or status.",
              else:
                "No quotations yet. Quotations you create will appear here, ready to convert into invoices."
          }
        >
          <:action :if={not @filtered?}>
            <.link patch={~p"/quotations/new"} class={secondary_button_class()}>
              <.icon name="hero-plus" class="size-3.5" /> Add a Quotation
            </.link>
          </:action>
        </.empty_state>

        <div :if={not @empty? or @live_action == :new} class="overflow-x-auto">
          <table class="table table-fixed min-w-[55.5rem]">
            <thead>
              <tr class={table_head_class()}>
                <th class="w-14 text-center">S.No</th>
                <th class="w-36">
                  <.sortable_th label="Quotation" field={:number} />
                </th>
                <th>
                  <.sortable_th label="Client" field={:client} icon="hero-building-office" />
                </th>
                <th class="w-32">
                  <.sortable_th label="Date" field={:quotation_date} icon="hero-calendar" />
                </th>
                <th class="w-32">
                  <.sortable_th label="Valid Until" field={:valid_until} icon="hero-calendar-days" />
                </th>
                <th class="w-36">
                  <.sortable_th label="Amount" field={:amount} icon="hero-banknotes" />
                </th>
                <th class="w-36"><.col_head label="Status" icon="hero-signal" /></th>
                <th class="w-28">
                  <.col_head label="Actions" icon="hero-cursor-arrow-rays" />
                </th>
              </tr>
            </thead>

            <%!-- A stream has no index, so a CSS counter numbers the rows. --%>
            <tbody
              id="quotations"
              phx-update="stream"
              style={"counter-reset: qb-serial #{@row_offset}"}
            >
              <tr
                :for={{dom_id, quotation} <- @streams.quotations}
                id={dom_id}
                class={table_row_class()}
              >
                <td class="qb-serial-cell whitespace-nowrap text-center text-(--qb-faint) tabular-nums [counter-increment:qb-serial] before:content-[counter(qb-serial)]">
                </td>
                <td class="truncate whitespace-nowrap font-medium">
                  <.link navigate={~p"/quotations/#{quotation}"} class="hover:underline">
                    {quotation.number}
                  </.link>
                </td>
                <td class="truncate whitespace-nowrap" title={quotation.client_name}>
                  {quotation.client_name}
                </td>
                <td class="whitespace-nowrap text-base-content/60">
                  {format_date(quotation.quotation_date)}
                </td>
                <td class="whitespace-nowrap text-base-content/60">
                  <.inline_cell
                    id={"quotation-#{quotation.id}-cell-valid_until"}
                    record_id={quotation.id}
                    field="valid_until"
                    editable={quotation.status == "Draft"}
                    label={"Edit how long #{quotation.number} is valid"}
                    form={open_form(@editing_cell, @cell_form, quotation.id, "valid_until")}
                    other_errors={@cell_errors}
                    width="w-60"
                  >
                    {format_date(quotation.valid_until)}
                    <:editor :let={f}>
                      <.field field={f[:valid_until]} label="Valid until" type="date" required />
                    </:editor>
                  </.inline_cell>
                </td>
                <td class="whitespace-nowrap font-medium tabular-nums">
                  {money(quotation.grand_total, quotation.currency)}
                </td>
                <td class="whitespace-nowrap">
                  <.status_badge status={Quotation.effective_status(quotation, @today)} />
                  <span
                    :if={Quotation.converted?(quotation)}
                    class="ml-1 inline-flex align-middle text-violet-600 dark:text-violet-400"
                    title={"Converted to #{quotation.invoice.invoice_number}"}
                  >
                    <.icon name="hero-arrow-right-circle" class="size-4" />
                  </span>
                </td>
                <td>
                  <div class="flex gap-1">
                    <.link
                      navigate={~p"/quotations/#{quotation}"}
                      class={row_action_class()}
                      aria-label="View quotation"
                    >
                      <.icon name="hero-eye" class="size-4" />
                    </.link>
                    <.link
                      :if={Quotation.editable?(quotation)}
                      id={"edit-quotation-#{quotation.id}"}
                      patch={~p"/quotations/#{quotation}/edit"}
                      class={row_action_class()}
                      aria-label="Edit quotation"
                      title="Edit"
                    >
                      <.icon name="hero-pencil-square" class="size-4" />
                    </.link>
                    <button
                      :if={not Quotation.converted?(quotation)}
                      type="button"
                      id={"quotation-delete-#{quotation.id}"}
                      phx-click="delete"
                      phx-value-id={quotation.id}
                      data-confirm={"Move #{quotation.number} to the Bin? It can be restored from there."}
                      class={row_delete_class()}
                      aria-label="Delete quotation"
                      title="Delete"
                    >
                      <.icon name="hero-trash" class="size-4" />
                    </button>
                  </div>
                </td>
              </tr>
            </tbody>
            <%!-- Outside the stream, so these stay below the entries. --%>
            <tbody id="quotations-tail">
              <.table_draft_row
                :if={@live_action == :new}
                id="quotations-draft"
                label="Untitled quotation"
                columns={8}
              />
              <.table_add_row id="quotations-add-new" patch={~p"/quotations/new"} columns={8} />
            </tbody>
          </table>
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
        :if={@panel_quotation}
        id="quotation-panel"
        label={@page_title}
        expandable
        on_close={JS.push("autosave", target: "#quotation-form") |> JS.patch(~p"/quotations")}
      >
        <.live_component
          module={QuotationFormComponent}
          id="quotation-panel-form"
          quotation={@panel_quotation}
          current_scope={@current_scope}
        />
      </Layouts.side_panel>
    </Layouts.app>
    """
  end

  defp tab_count(counts, "All"), do: counts |> Map.values() |> Enum.sum()
  defp tab_count(counts, status), do: Map.get(counts, status, 0)
end
