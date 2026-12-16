defmodule QuantumBillingWeb.RecurringLive do
  @moduledoc "Recurring invoice profiles: a database-paged list and a bounded client search."
  use QuantumBillingWeb, :live_view

  import QuantumBillingWeb.CustomFieldComponents, only: [custom_fields_section: 1]

  alias QuantumBilling.Clients
  alias QuantumBilling.Compliance
  alias QuantumBilling.CustomFields
  alias QuantumBilling.Recurring
  alias QuantumBilling.Recurring.RecurringProfile

  @per_page 10

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Recurring Billing")
     |> assign(:active_nav, :recurring)
     |> assign(:client_search, "")
     |> assign(:page, 1)
     |> assign(:per_page, @per_page)
     |> assign_clients()
     |> assign(:form, to_form(Recurring.change_profile()))
     |> assign(:custom_definitions, CustomFields.active_definitions("recurring_profile"))
     |> assign(:show_modal, false)
     |> assign(:editing_profile_id, nil)
     |> load_profiles()}
  end

  defp status_message(profile, %{status: "Active", next_run_date: next}) do
    cond do
      RecurringProfile.auto_paused?(profile) and not Date.after?(next, Compliance.local_date()) ->
        "Profile reactivated. The cycle due on #{Calendar.strftime(next, "%d %b %Y")} " <>
          "was never billed; the next run, or Run Pending Now, bills it."

      profile.next_run_date != next ->
        "Profile reactivated. Billing resumes on #{Calendar.strftime(next, "%d %b %Y")}; " <>
          "the cycles missed while it was paused were skipped."

      true ->
        "Profile status updated to Active."
    end
  end

  defp status_message(_profile, %{status: status}), do: "Profile status updated to #{status}."

  defp load_profiles(socket) do
    %{rows: rows, page: page, has_next?: has_next} =
      Recurring.page(page: socket.assigns.page, per_page: socket.assigns.per_page)

    socket
    |> assign(:profiles, rows)
    |> assign(:empty?, rows == [])
    |> assign(:page, page)
    |> assign(:has_next, has_next)
  end

  defp assign_clients(socket) do
    assign(socket, :clients, Clients.picker_options(socket.assigns.client_search))
  end

  def handle_event("search_clients", %{"value" => search}, socket) do
    {:noreply, socket |> assign(:client_search, search) |> assign_clients()}
  end

  # The pager's measured fit; keeps the row at the top of the current page on screen.
  def handle_event("fit_rows", %{"rows" => rows}, socket) do
    case fit_rows_per_page(rows) do
      {:ok, per_page} when per_page != socket.assigns.per_page ->
        first_row = (socket.assigns.page - 1) * socket.assigns.per_page

        {:noreply,
         socket
         |> assign(per_page: per_page, page: div(first_row, per_page) + 1)
         |> load_profiles()}

      _unchanged_or_invalid ->
        {:noreply, socket}
    end
  end

  def handle_event("paginate", %{"page" => page}, socket) do
    {:noreply, socket |> assign(:page, String.to_integer(page)) |> load_profiles()}
  end

  def handle_event("toggle_modal", _params, socket) do
    if socket.assigns.editing_profile_id do
      {:noreply, close_modal(socket)}
    else
      {:noreply, assign(socket, :show_modal, !socket.assigns.show_modal)}
    end
  end

  def handle_event("save", %{"recurring_profile" => profile_params}, socket) do
    case Recurring.create_profile(profile_params) do
      {:ok, _profile} ->
        {:noreply,
         socket
         |> put_flash(:info, "Recurring billing profile created successfully!")
         |> close_modal()
         |> load_profiles()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("edit_next_run", %{"id" => id}, socket) do
    case Recurring.get_profile(id) do
      nil ->
        {:noreply, missing_profile(socket)}

      profile ->
        {:noreply,
         assign(socket,
           editing_profile_id: profile.id,
           # A billing day of 31 is always the month's last day.
           form:
             to_form(Recurring.change_profile(%{profile | month_end: profile.billing_day == 31})),
           show_modal: true
         )}
    end
  end

  def handle_event(
        "reschedule",
        %{"recurring_profile" => %{"next_run_date" => date} = params},
        %{assigns: %{editing_profile_id: id}} = socket
      )
      when is_integer(id) do
    month_end = params["month_end"] == "true"

    with %{} = profile <- Recurring.get_profile(id),
         {:ok, _profile} <- Recurring.reschedule(profile, date, month_end: month_end) do
      {:noreply,
       socket
       |> put_flash(:info, "Next run date updated.")
       |> close_modal()
       |> load_profiles()}
    else
      nil -> {:noreply, missing_profile(socket)}
      {:error, changeset} -> {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("reschedule", _params, socket), do: {:noreply, socket}

  def handle_event("toggle_status", %{"id" => id}, socket) do
    with %{} = profile <- Recurring.get_profile(id),
         new_status = if(profile.status == "Active", do: "Paused", else: "Active"),
         {:ok, updated} <- Recurring.update_profile(profile, %{status: new_status}) do
      {:noreply,
       socket
       |> put_flash(:info, status_message(profile, updated))
       |> load_profiles()}
    else
      nil ->
        {:noreply,
         socket
         |> put_flash(:error, "That profile no longer exists.")
         |> load_profiles()}

      {:error, reason} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Could not change the profile: #{QuantumBilling.ErrorMessages.text(reason)}"
         )}
    end
  end

  def handle_event("run_now", _params, socket) do
    results = Recurring.process_due_profiles()

    {succeeded, failed, skipped} =
      Enum.reduce(results, {0, 0, 0}, fn
        {:ok, _}, {s, f, sk} -> {s + 1, f, sk}
        {:error, _}, {s, f, sk} -> {s, f + 1, sk}
        {:skip, _}, {s, f, sk} -> {s, f, sk + 1}
      end)

    socket =
      cond do
        results == [] ->
          put_flash(socket, :info, "No recurring profiles were due to run.")

        failed > 0 and succeeded > 0 ->
          put_flash(
            socket,
            :error,
            "Generated #{succeeded} invoice(s), #{failed} profile(s) failed" <>
              if(skipped > 0, do: ", and #{skipped} skipped.", else: ".")
          )

        failed > 0 and succeeded == 0 ->
          put_flash(
            socket,
            :error,
            "Failed to process #{failed} profile(s)." <>
              if(skipped > 0, do: " Skipped #{skipped} profile(s).", else: "")
          )

        succeeded == 0 and skipped > 0 ->
          put_flash(socket, :info, "Skipped #{skipped} due recurring profile(s).")

        true ->
          put_flash(
            socket,
            :info,
            "Processed #{succeeded} due recurring invoice(s)!" <>
              if(skipped > 0, do: " Skipped #{skipped} profile(s).", else: "")
          )
      end

    {:noreply, socket |> load_profiles()}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    case Recurring.get_profile(id) do
      nil ->
        {:noreply,
         socket
         |> put_flash(:error, "That recurring profile no longer exists.")
         |> load_profiles()}

      profile ->
        {:ok, _profile} =
          Recurring.delete_profile(profile, user_id: socket.assigns.current_scope.user.id)

        {:noreply,
         socket
         |> put_flash(:info, "Recurring profile moved to the Bin.")
         |> load_profiles()}
    end
  end

  defp close_modal(socket) do
    assign(socket,
      show_modal: false,
      editing_profile_id: nil,
      form: to_form(Recurring.change_profile())
    )
  end

  defp missing_profile(socket) do
    socket
    |> put_flash(:error, "That profile no longer exists.")
    |> close_modal()
    |> load_profiles()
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
      <.header icon="hero-arrow-path">
        Recurring Billing
        <:subtitle>Automate scheduled GST invoices for retainers and subscriptions</:subtitle>

        <:actions>
          <button type="button" phx-click="run_now" class={secondary_button_class()}>
            <.icon name="hero-play" class="size-3.5" /> Run Pending Now
          </button>

          <button type="button" phx-click="toggle_modal" class={action_button_class()}>
            <.icon name="hero-plus" class="size-3.5" /> New Recurring Profile
          </button>
        </:actions>
      </.header>

      <.card padding="p-0" class="flex flex-1 flex-col overflow-hidden">
        <.empty_state
          :if={@profiles == []}
          class="flex-1 justify-center"
          icon="hero-arrow-path"
          title="No recurring billing profiles yet"
          description="Create recurring profiles to automatically issue and email monthly or subscription GST invoices."
        />

        <div :if={@profiles != []}>
          <%!-- Wider than a phone: it scrolls sideways inside the card, the pages below stay put. --%>
          <div class="overflow-x-auto">
            <table id="recurring-profiles" class="table min-w-[48rem] table-fixed">
              <thead>
                <tr class={table_head_class()}>
                  <th><.col_head label="Profile Title" icon="hero-tag" /></th>
                  <th><.col_head label="Client" icon="hero-building-office" /></th>
                  <th><.col_head label="Frequency" icon="hero-arrow-path" /></th>
                  <th><.col_head label="Next Run Date" icon="hero-calendar" /></th>
                  <th><.col_head label="Auto-Email PDF" icon="hero-envelope" /></th>
                  <th><.col_head label="Status" icon="hero-signal" /></th>
                  <th><.col_head label="Actions" icon="hero-cursor-arrow-rays" /></th>
                </tr>
              </thead>
              <tbody>
                <tr :for={p <- @profiles} id={"profile-#{p.id}"} class={table_row_class()}>
                  <td class="font-medium">{p.title}</td>
                  <td>{if p.client, do: p.client.name, else: "No Client"}</td>
                  <td><span class="badge badge-ghost text-xs">{p.frequency}</span></td>
                  <td>
                    <div class="font-mono text-xs">{p.next_run_date}</div>
                    <button
                      type="button"
                      id={"recurring-reschedule-#{p.id}"}
                      phx-click={JS.push_focus() |> JS.push("edit_next_run")}
                      phx-value-id={p.id}
                      aria-label={"Change date for #{p.title}"}
                      class="mt-0.5 rounded text-xs font-medium text-primary underline-offset-2 transition-colors hover:text-primary/80 hover:underline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                    >
                      Change date
                    </button>
                  </td>
                  <td>
                    <span class={
                      if p.auto_send_email,
                        do: "text-emerald-500 font-semibold",
                        else: "text-base-content/40"
                    }>
                      {if p.auto_send_email, do: "Yes (PDF Attached)", else: "Disabled"}
                    </span>
                  </td>
                  <td>
                    <%= cond do %>
                      <% RecurringProfile.auto_paused?(p) -> %>
                        <div class="flex flex-col gap-0.5">
                          <span
                            id={"recurring-status-#{p.id}"}
                            class="badge badge-error text-xs gap-1 font-semibold"
                            title={"Auto-paused after #{p.consecutive_failures} failures: #{p.last_failure_reason}"}
                          >
                            <.icon name="hero-exclamation-triangle" class="size-3" />
                            Paused (Circuit Breaker)
                          </span>
                          <span
                            :if={p.last_failure_reason}
                            class="text-[10px] text-error/80 truncate max-w-[160px]"
                            title={p.last_failure_reason}
                          >
                            {p.last_failure_reason}
                          </span>
                        </div>
                      <% p.status == "Active" and (p.consecutive_failures || 0) > 0 -> %>
                        <div class="flex flex-col gap-0.5">
                          <span
                            id={"recurring-status-#{p.id}"}
                            class="badge badge-warning text-xs gap-1"
                            title={"Failed #{p.consecutive_failures} time(s): #{p.last_failure_reason}"}
                          >
                            <.icon name="hero-exclamation-circle" class="size-3" />
                            Active ({p.consecutive_failures} fail)
                          </span>
                          <span
                            :if={p.last_failure_reason}
                            class="text-[10px] text-warning/80 truncate max-w-[160px]"
                            title={p.last_failure_reason}
                          >
                            {p.last_failure_reason}
                          </span>
                        </div>
                      <% p.status == "Active" -> %>
                        <span id={"recurring-status-#{p.id}"} class="badge badge-success text-xs">Active</span>
                      <% true -> %>
                        <span id={"recurring-status-#{p.id}"} class="badge badge-ghost text-xs">Paused</span>
                    <% end %>
                  </td>
                  <td>
                    <div class="flex items-center gap-2">
                      <button
                        type="button"
                        phx-click="toggle_status"
                        phx-value-id={p.id}
                        class="btn btn-xs btn-ghost"
                      >
                        {if p.status == "Active", do: "Pause", else: "Activate"}
                      </button>

                      <button
                        type="button"
                        id={"recurring-delete-#{p.id}"}
                        phx-click="delete"
                        phx-value-id={p.id}
                        aria-label="Move recurring profile to the Bin"
                        title="Move to Bin"
                        data-confirm="Move this recurring profile to the Bin? It stops billing, and can be restored from there."
                        class={row_delete_class()}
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

        <div :if={not @empty?} class="mt-auto flex items-center justify-end pt-4">
          <.pagination current_page={@page} has_next={@has_next} fit_rows />
        </div>
      </.card>

      <.focus_wrap
        :if={@show_modal}
        id="recurring-profile-dialog"
        role="dialog"
        aria-modal="true"
        aria-labelledby="recurring-profile-dialog-title"
        phx-window-keydown="toggle_modal"
        phx-key="escape"
        phx-remove={if @editing_profile_id, do: JS.pop_focus()}
        class="fixed inset-0 z-50 flex items-center justify-center bg-black/60 p-4"
      >
        <div class="w-full max-w-lg rounded-2xl border border-base-300 bg-base-100 p-6 shadow-2xl space-y-3">
          <div class="flex items-center justify-between border-b border-base-200 pb-3">
            <h2 id="recurring-profile-dialog-title" class="text-base font-bold">
              {if @editing_profile_id,
                do: "Change next run date",
                else: "New Recurring Billing Profile"}
            </h2>
            <button
              type="button"
              phx-click="toggle_modal"
              aria-label="Close recurring profile form"
              class="text-base-content/50 hover:text-base-content"
            >
              <.icon name="hero-x-mark" class="size-5" />
            </button>
          </div>

          <.form
            :if={@editing_profile_id}
            for={@form}
            id="recurring-schedule-form"
            phx-submit="reschedule"
            phx-mounted={JS.focus(to: "#recurring-schedule-form input[type=date]")}
            class="space-y-3"
          >
            <.input field={@form[:next_run_date]} type="date" label="Next run date" required />
            <.input
              field={@form[:month_end]}
              id="recurring-schedule-month-end"
              type="checkbox"
              label="Bill on the last day of the month"
            />
            <p class="text-xs text-base-content/70">
              Saving sets the billing day for future runs to this date's day, even if the date is unchanged. In shorter months, billing runs on the last day. With the last day selected, billing moves to the end of the chosen month and stays on month-end.
            </p>
            <div class="flex justify-end gap-2 pt-4 border-t border-base-200">
              <button
                type="button"
                id="recurring-schedule-cancel"
                phx-click="toggle_modal"
                class="inline-flex h-8 items-center rounded-lg px-3 text-sm font-medium text-base-content/70 transition-colors hover:bg-base-200 hover:text-base-content focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
              >
                Cancel
              </button>
              <.button
                id="recurring-schedule-save"
                phx-disable-with="Saving…"
                class="inline-flex h-8 items-center rounded-lg bg-primary px-3 text-sm font-semibold text-primary-content shadow-sm transition hover:bg-primary/90 active:scale-[0.98] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary disabled:opacity-60"
              >
                Save date
              </.button>
            </div>
          </.form>

          <.form
            :if={!@editing_profile_id}
            for={@form}
            id="recurring-profile-form"
            phx-submit="save"
            class="space-y-3"
          >
            <div>
              <label class="block text-xs font-semibold mb-1">Profile Title</label>
              <.input
                field={@form[:title]}
                type="text"
                placeholder="e.g. Monthly IT Infrastructure Retainer"
                required
              />
            </div>

            <div>
              <label class="block text-xs font-semibold mb-1">Select Client</label>

              <%!-- phx-keyup with no name, not a nested form, which would end the profile form early. --%>
              <input
                type="text"
                id="recurring-client-search"
                value={@client_search}
                phx-keyup="search_clients"
                phx-debounce="300"
                placeholder="Search clients..."
                class="input input-bordered w-full text-xs mb-1.5"
              />

              <select name={@form[:client_id].name} class="select select-bordered w-full text-xs">
                <option :for={c <- @clients} value={c.id}>{c.name}</option>
              </select>

              <p :if={@clients == []} class="mt-1 text-2xs text-base-content/45">
                No clients match that search.
              </p>
            </div>

            <div class="grid grid-cols-2 gap-3">
              <div>
                <label class="block text-xs font-semibold mb-1">Frequency</label>
                <select name={@form[:frequency].name} class="select select-bordered w-full text-xs">
                  <option value="Monthly">Monthly</option>
                  <option value="Quarterly">Quarterly</option>
                  <option value="Annually">Annually</option>
                </select>
              </div>

              <div>
                <label class="block text-xs font-semibold mb-1">Start / Next Run Date</label>
                <.input
                  field={@form[:next_run_date]}
                  type="date"
                  value={@form[:next_run_date].value || Date.to_iso8601(Compliance.local_date())}
                  required
                />
              </div>
            </div>

            <.input
              field={@form[:month_end]}
              type="checkbox"
              label="Bill on the last day of the month"
            />

            <div class="flex items-center gap-2 pt-2">
              <input
                type="checkbox"
                name={@form[:auto_send_email].name}
                value="true"
                checked
                id="auto_email_cb"
                class="checkbox checkbox-primary checkbox-sm"
              />
              <label for="auto_email_cb" class="text-xs font-medium cursor-pointer">
                Automatically send PDF invoice to client's email address on generation
              </label>
            </div>

            <.custom_fields_section
              id="recurring-custom-fields"
              form={@form}
              definitions={@custom_definitions}
              object="recurring_profile"
              current_scope={@current_scope}
              class="border-t border-base-200 pt-3"
              grid_class="grid grid-cols-1 gap-3 sm:grid-cols-2"
            />

            <div class="flex justify-end gap-2 pt-4 border-t border-base-200">
              <button type="button" phx-click="toggle_modal" class="btn btn-sm btn-ghost">Cancel</button>
              <.button class="btn btn-sm btn-primary">Save Recurring Profile</.button>
            </div>
          </.form>
        </div>
      </.focus_wrap>
    </Layouts.app>
    """
  end
end
