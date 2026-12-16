defmodule QuantumBillingWeb.ComplianceLive do
  @moduledoc """
  The Compliance page: filing status for the year, obligations, what is due
  next and a month calendar.

  The schedule comes from `Compliance` rules for this registration. A return
  marked filed from its detail panel is Filed; otherwise its status comes from
  the due date. Hand-added tasks join the same rows (with `:task`). `render/1`
  derives rows from the filter state each pass.
  """
  use QuantumBillingWeb, :live_view

  import QuantumBillingWeb.ComplianceComponents
  import QuantumBillingWeb.DashboardComponents, only: [stat_card: 1]

  alias QuantumBilling.Accounts.Scope
  alias QuantumBilling.Compliance
  alias QuantumBilling.Compliance.Task
  alias QuantumBilling.Settings

  def mount(_params, _session, socket) do
    today = Compliance.local_date()

    {:ok,
     socket
     |> assign(:page_title, "Compliance")
     |> assign(:active_nav, :compliance)
     |> assign(:today, today)
     |> load_rows()
     |> close_task_form()
     |> assign(:category, :all)
     |> assign(:status_filter, "All Status")
     |> assign(:calendar_year, today.year)
     |> assign(:calendar_month, today.month)
     |> assign(:selected_date, nil)
     |> assign(:selected, nil)
     |> assign(:filing_form, nil)}
  end

  def handle_event("filter_category", %{"category" => category}, socket) do
    {:noreply, assign(socket, :category, Compliance.category_key(category))}
  end

  def handle_event("filter_status", %{"status" => status}, socket) do
    status = if status in Compliance.statuses(), do: status, else: "All Status"

    {:noreply, assign(socket, :status_filter, status)}
  end

  def handle_event("new_task", %{"kind" => kind}, socket) when kind in ["task", "reminder"] do
    {:noreply, open_task_form(socket, %Task{kind: kind}, kind)}
  end

  def handle_event("new_task", _params, socket), do: {:noreply, socket}

  def handle_event("edit_task", %{"id" => id}, socket) do
    case Compliance.get_task(socket.assigns.current_scope, id) do
      nil -> {:noreply, task_gone(socket)}
      task -> {:noreply, open_task_form(socket, task, task.kind)}
    end
  end

  def handle_event("cancel_task", _params, socket) do
    {:noreply, close_task_form(socket)}
  end

  def handle_event("validate_task", %{"task" => params}, socket) do
    form =
      socket.assigns.editing_task
      |> Compliance.change_task(params)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, :task_form, form)}
  end

  def handle_event("save_task", %{"task" => params}, socket) do
    case save_task(socket, params) do
      {:ok, _task} ->
        {:noreply,
         socket
         |> put_flash(:info, "Saved.")
         |> close_task_form()
         |> load_rows()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :task_form, to_form(changeset))}

      {:error, :not_open} ->
        {:noreply, socket}
    end
  end

  def handle_event("complete_task", %{"id" => id}, socket) do
    change_task(socket, id, &Compliance.complete_task/2)
  end

  def handle_event("reopen_task", %{"id" => id}, socket) do
    change_task(socket, id, &Compliance.reopen_task/2)
  end

  def handle_event("delete_task", %{"id" => id}, socket) do
    change_task(socket, id, &Compliance.delete_task/2)
  end

  def handle_event("prev_month", _params, socket) do
    {:noreply, shift_calendar(socket, -1)}
  end

  def handle_event("next_month", _params, socket) do
    {:noreply, shift_calendar(socket, 1)}
  end

  def handle_event("show_detail", %{"due" => due, "type" => type}, socket) do
    selected =
      case Date.from_iso8601(due) do
        {:ok, due} ->
          Enum.find(
            socket.assigns.obligations,
            &(&1.due_date == due and &1.type == type and is_nil(&1[:task]))
          )

        {:error, _invalid} ->
          nil
      end

    {:noreply, socket |> assign(:selected, selected) |> assign(:filing_form, nil)}
  end

  def handle_event("close_detail", _params, socket) do
    {:noreply, socket |> assign(:selected, nil) |> assign(:filing_form, nil)}
  end

  # The return being marked is always the open detail panel's, never a param.
  def handle_event("open_filing", _params, socket) do
    form =
      %{"filed_on" => Date.to_iso8601(socket.assigns.today)}
      |> Compliance.change_filing()
      |> to_form()

    {:noreply, assign(socket, :filing_form, form)}
  end

  def handle_event("cancel_filing", _params, socket) do
    {:noreply, assign(socket, :filing_form, nil)}
  end

  def handle_event("validate_filing", %{"filing" => params}, socket) do
    form =
      params
      |> Compliance.change_filing()
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, :filing_form, form)}
  end

  def handle_event("save_filing", %{"filing" => params}, %{assigns: %{selected: %{}}} = socket) do
    %{type: type, period_key: period_key, period_label: label} = socket.assigns.selected

    case Compliance.mark_filed(socket.assigns.current_scope, type, period_key, params) do
      {:ok, _filing} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{type} for #{label} marked as filed.")
         |> refresh_selected()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :filing_form, to_form(changeset))}

      {:error, :unknown_obligation} ->
        {:noreply, filing_gone(socket)}
    end
  end

  def handle_event("undo_filing", _params, %{assigns: %{selected: %{}}} = socket) do
    %{type: type, period_key: period_key, period_label: label} = socket.assigns.selected

    case Compliance.undo_filed(socket.assigns.current_scope, type, period_key) do
      {:ok, _filing} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{type} for #{label} is no longer marked as filed.")
         |> refresh_selected()}

      {:error, _not_found} ->
        {:noreply, filing_gone(socket)}
    end
  end

  def handle_event(event, _params, socket) when event in ["save_filing", "undo_filing"] do
    {:noreply, socket}
  end

  # Clicking the selected day or an empty one clears the filter.
  def handle_event("select_day", %{"date" => date}, socket) do
    selected =
      with {:ok, date} <- Date.from_iso8601(date),
           false <- socket.assigns.selected_date == date,
           [_ | _] <- Compliance.on_date(socket.assigns.obligations, date) do
        date
      else
        _nothing_to_filter_by -> nil
      end

    {:noreply,
     socket
     |> assign(:selected_date, selected)
     |> assign(:selected, nil)
     |> assign(:filing_form, nil)}
  end

  def handle_event("clear_day", _params, socket) do
    {:noreply, assign(socket, :selected_date, nil)}
  end

  def handle_event("show_all", _params, socket) do
    {:noreply,
     socket
     |> assign(:category, :all)
     |> assign(:status_filter, "All Status")
     |> assign(:selected_date, nil)}
  end

  # Which returns are owed depends on the registration type.
  defp load_rows(socket) do
    today = socket.assigns.today
    scope = socket.assigns.current_scope

    obligations = Compliance.tracked_obligations(today, Settings.get_organization())
    tasks = scope |> Compliance.list_tasks() |> Enum.map(&Compliance.task_row(&1, today))

    assign(socket, :obligations, Enum.sort_by(obligations ++ tasks, & &1.due_date, Date))
  end

  defp open_task_form(socket, task, kind) do
    socket
    |> assign(:editing_task, task)
    |> assign(:task_kind, kind)
    |> assign(:task_form, to_form(Compliance.change_task(task)))
  end

  defp close_task_form(socket) do
    socket
    |> assign(:editing_task, nil)
    |> assign(:task_kind, nil)
    |> assign(:task_form, nil)
  end

  defp save_task(%{assigns: %{editing_task: nil}}, _params), do: {:error, :not_open}

  defp save_task(%{assigns: %{editing_task: %Task{id: nil} = task}} = socket, params) do
    Compliance.create_task(socket.assigns.current_scope, task.kind, params)
  end

  defp save_task(%{assigns: %{editing_task: task}} = socket, params) do
    Compliance.update_task(socket.assigns.current_scope, task, params)
  end

  defp change_task(socket, id, action) do
    scope = socket.assigns.current_scope

    with %Task{} = task <- Compliance.get_task(scope, id),
         {:ok, _task} <- action.(scope, task) do
      {:noreply, socket |> assign(:selected, nil) |> load_rows()}
    else
      missing when missing in [nil, {:error, :not_found}] ->
        {:noreply, task_gone(socket)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not update the task. Please try again.")}
    end
  end

  # Reloads the rows and the open panel, so both show the new status.
  defp refresh_selected(socket) do
    %{type: type, due_date: due_date} = socket.assigns.selected
    socket = socket |> assign(:filing_form, nil) |> load_rows()

    selected =
      Enum.find(
        socket.assigns.obligations,
        &(&1.type == type and &1.due_date == due_date and is_nil(&1[:task]))
      )

    assign(socket, :selected, selected)
  end

  defp filing_gone(socket) do
    socket
    |> put_flash(:error, "That return has changed. The page has been refreshed.")
    |> refresh_selected()
  end

  defp task_gone(socket) do
    socket
    |> put_flash(:error, "That item no longer exists.")
    |> load_rows()
  end

  @chip_tones %{
    "blue" =>
      "bg-blue-50 text-blue-700 ring-blue-600/15 dark:bg-blue-400/10 dark:text-blue-300 dark:ring-blue-400/25",
    "amber" =>
      "bg-amber-50 text-amber-800 ring-amber-600/20 dark:bg-amber-400/10 dark:text-amber-300 dark:ring-amber-400/25",
    "violet" =>
      "bg-violet-50 text-violet-700 ring-violet-600/15 dark:bg-violet-400/10 dark:text-violet-300 dark:ring-violet-400/25",
    "fuchsia" =>
      "bg-fuchsia-50 text-fuchsia-700 ring-fuchsia-600/15 dark:bg-fuchsia-400/10 dark:text-fuchsia-300 dark:ring-fuchsia-400/25",
    "emerald" =>
      "bg-emerald-50 text-emerald-700 ring-emerald-600/20 dark:bg-emerald-400/10 dark:text-emerald-300 dark:ring-emerald-400/25",
    "sky" =>
      "bg-sky-50 text-sky-700 ring-sky-600/20 dark:bg-sky-400/10 dark:text-sky-300 dark:ring-sky-400/25",
    "indigo" =>
      "bg-indigo-50 text-indigo-700 ring-indigo-600/15 dark:bg-indigo-400/10 dark:text-indigo-300 dark:ring-indigo-400/25"
  }

  # A task's fact as a small, equal-height chip; the tone tells the kinds apart.
  attr :id, :string, default: nil
  attr :tone, :string, required: true
  attr :icon, :string, required: true
  attr :title, :string, default: nil
  slot :inner_block, required: true

  defp task_chip(assigns) do
    assigns = assign(assigns, :tone_class, Map.fetch!(@chip_tones, assigns.tone))

    ~H"""
    <span
      id={@id}
      title={@title}
      class={[
        "inline-flex h-5 shrink-0 items-center gap-1 rounded-sm px-1.5 text-2xs font-medium",
        "whitespace-nowrap ring-1 ring-inset",
        @tone_class
      ]}
    >
      <.icon name={@icon} class="size-3 shrink-0" />
      {render_slot(@inner_block)}
    </span>
    """
  end

  defp repeat_label("weekly"), do: "Weekly"
  defp repeat_label("monthly"), do: "Monthly"
  defp repeat_label("quarterly"), do: "Quarterly"
  defp repeat_label("yearly"), do: "Yearly"
  defp repeat_label(_none), do: nil

  defp row_id(%{task: %Task{id: id}}), do: "task-#{id}"
  defp row_id(row), do: "obligation-#{row.type}-#{row.due_date}"

  defp shift_calendar(socket, months) do
    shifted =
      Date.new!(socket.assigns.calendar_year, socket.assigns.calendar_month, 1)
      |> Compliance.shift_months(months)

    socket
    |> assign(:calendar_year, shifted.year)
    |> assign(:calendar_month, shifted.month)
  end

  def render(assigns) do
    filtered =
      assigns.obligations
      |> Compliance.filter(%{category: assigns.category, status: assigns.status_filter})
      |> then(fn rows ->
        if assigns.selected_date, do: Compliance.on_date(rows, assigns.selected_date), else: rows
      end)

    assigns =
      assign(assigns,
        rows: filtered,
        summary: Compliance.summary(assigns.obligations),
        upcoming: Compliance.upcoming(assigns.obligations, assigns.today),
        weeks:
          Compliance.calendar_weeks(
            assigns.calendar_year,
            assigns.calendar_month,
            assigns.obligations
          ),
        fy_label: Compliance.financial_year_label(assigns.today)
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active_nav={@active_nav}
      notifications={@notifications}
      unread_count={@unread_count}
    >
      <.header>
        Compliance
        <:subtitle>
          {if Scope.vat?(@current_scope),
            do: "Your compliance tasks and reminders",
            else: "Track your GST compliance and filing status"}
        </:subtitle>

        <:actions>
          <div class="flex flex-wrap items-center gap-2">
            <a href="#filing-calendar" phx-click="show_all" class={secondary_button_class()}>
              <.icon name="hero-calendar-days" class="size-4" /> View Filing Calendar
            </a>
            <button
              id="add-reminder"
              type="button"
              phx-click="new_task"
              phx-value-kind="reminder"
              class={secondary_button_class()}
            >
              <.icon name="hero-bell" class="size-4" /> Add reminder
            </button>
            <button
              id="add-task"
              type="button"
              phx-click="new_task"
              phx-value-kind="task"
              class={action_button_class()}
            >
              <.icon name="hero-plus" class="size-4" /> Add task
            </button>
          </div>
        </:actions>
      </.header>

      <.task_dialog
        :if={@task_form}
        form={@task_form}
        kind={@task_kind}
        editing?={@editing_task.id != nil}
        author?={@editing_task.id == nil or @editing_task.created_by_id == @current_scope.user.id}
      />

      <div class="grid grid-cols-1 gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <.stat_card
          label="Total Tracked"
          value={Integer.to_string(@summary.total)}
          icon="hero-document-text"
          tone={:info}
          delta_text={@fy_label}
          delta_class="text-base-content/45"
        />
        <.stat_card
          label="Completed"
          value={Integer.to_string(@summary.filed)}
          icon="hero-check-circle"
          tone={:success}
          delta_text={"#{@summary.filed_pct}%"}
          delta_class="text-success"
        />
        <.stat_card
          label="Pending"
          value={Integer.to_string(@summary.pending)}
          icon="hero-clock"
          tone={:warning}
          delta_text={"#{@summary.pending_pct}%"}
          delta_class="text-warning"
        />
        <.stat_card
          label="Overdue"
          value={Integer.to_string(@summary.overdue)}
          icon="hero-exclamation-circle"
          tone={:danger}
          delta_text={"#{@summary.overdue_pct}%"}
          delta_class="text-error"
        />
      </div>

      <%!-- On large screens the grid takes the rest of the page and both columns
           stretch to its bottom; the task list scrolls inside its card. --%>
      <div id="compliance-panels" class="mt-3 grid grid-cols-1 gap-3 lg:flex-1 lg:grid-cols-3">
        <.card id="compliance-tasks" class="flex flex-col lg:col-span-2">
          <div class="mb-4 flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
            <h2 class="text-sm font-semibold tracking-tight">Compliance Tasks</h2>

            <div class="dropdown dropdown-end">
              <div tabindex="0" role="button" class={secondary_button_class()}>
                <.icon name="hero-funnel" class="size-4" /> {@status_filter}
                <.icon name="hero-chevron-down" class="size-4" />
              </div>

              <ul
                tabindex="0"
                class="dropdown-content menu z-30 mt-2 w-56 rounded-box border border-base-300 bg-base-100 p-1.5 shadow-lg"
              >
                <li :for={status <- Compliance.statuses()}>
                  <a phx-click="filter_status" phx-value-status={status}>{status}</a>
                </li>
              </ul>
            </div>
          </div>
          <.tabs categories={Compliance.category_tabs(@obligations)} active={@category} />

          <%!-- Shows the calendar's day filter and a way to clear it. --%>
          <div :if={@selected_date} class="mt-4 flex items-center gap-2">
            <span class="inline-flex items-center gap-2 rounded-full border border-base-300 bg-base-200 px-3 py-1 text-xs font-medium">
              <.icon name="hero-calendar-days" class="size-3.5 text-base-content/60" />
              Due {format_date(@selected_date)}
              <button
                type="button"
                phx-click="clear_day"
                class="text-base-content/45 transition-colors hover:text-base-content"
                aria-label="Clear the date filter"
              >
                <.icon name="hero-x-mark" class="size-3.5" />
              </button>
            </span>
          </div>

          <div :if={@selected} class="mt-4">
            <.obligation_detail obligation={@selected} filing_form={@filing_form} today={@today} />
          </div>

          <%!-- Separate empty states: no data at all vs. a filter that excluded everything. --%>
          <%!-- my-auto centres an empty state in the card's spare height. --%>
          <div
            :if={@obligations == [] and Scope.vat?(@current_scope)}
            id="vat-compliance-empty"
            class="lg:my-auto"
          >
            <.empty_state
              icon="hero-shield-check"
              title="No tasks yet"
              description="VAT returns are not tracked automatically. Add your own tasks and reminders for your filing dates."
            />
          </div>
          <.empty_state
            :if={@obligations == [] and not Scope.vat?(@current_scope)}
            class="lg:my-auto"
            icon="hero-shield-check"
            title="No GST registration on file"
            description="Add your GSTIN under Settings › Organization and the filing calendar for your registration will be tracked here. You can add your own tasks and reminders at any time."
          />
          <.empty_state
            :if={@obligations != [] and @rows == []}
            class="lg:my-auto"
            icon="hero-shield-check"
            title="Nothing matches these filters"
            description={
              if @selected_date,
                do: "Nothing is due on that date under the current category and status.",
                else: "Try another category or status."
            }
          />
          <%!-- Up to 32rem, then scrolls. On large screens it takes the card's spare
               height instead; basis-0 keeps a long list from making the page taller.
               `relative` keeps the rows' absolutely positioned sr-only labels inside this
               scroll box; without it they sit at their place in the hidden rows and
               stretch the page with blank space below the layout. --%>
          <div
            :if={@rows != []}
            id="compliance-tasks-table"
            class="relative mt-4 max-h-128 overflow-y-auto overflow-x-auto lg:max-h-none lg:min-h-64 lg:grow lg:basis-0"
          >
            <table class="w-full">
              <thead class="sticky top-0 z-10 bg-base-100">
                <tr class={[
                  table_head_class(),
                  "[&>th]:sticky [&>th]:top-0 [&>th]:bg-base-100",
                  "[&>th]:border-b [&>th]:border-base-300"
                ]}>
                  <th class="w-2/5 min-w-[14rem] pr-4 text-left">Compliance Type</th>

                  <th class="w-[8rem] whitespace-nowrap pr-4 text-left">Period</th>

                  <th class="w-[8rem] whitespace-nowrap pr-4 text-left">Due Date</th>

                  <th class="w-[7rem] pr-4 text-left">Status</th>

                  <th class="w-[8rem] whitespace-nowrap pr-4 text-left">Filed / Done</th>

                  <th class="w-[7rem] text-right">Actions</th>
                </tr>
              </thead>

              <tbody>
                <tr
                  :for={row <- @rows}
                  id={row_id(row)}
                  class={table_row_class()}
                >
                  <td class="py-2.5 pr-4">
                    <p class="truncate font-medium" title={row.type}>{row.type}</p>

                    <p :if={!row[:task]} class="mt-0.5 text-xs text-base-content/60">
                      {row.subtitle}
                    </p>

                    <%!-- One chip per fact, each kind in its own colour. --%>
                    <div :if={row[:task]} class="mt-1 flex flex-wrap items-center gap-1">
                      <.task_chip tone="blue" icon="hero-hand-raised" title="Added manually">
                        Manual
                      </.task_chip>
                      <.task_chip
                        :if={row.task.private}
                        id={"task-private-#{row.task.id}"}
                        tone="amber"
                        icon="hero-lock-closed"
                        title="Only you can see this"
                      >
                        Private
                      </.task_chip>
                      <.task_chip
                        tone="violet"
                        icon={
                          if(row.task.kind == "reminder", do: "hero-bell", else: "hero-check-circle")
                        }
                      >
                        {row.subtitle}
                      </.task_chip>
                      <.task_chip
                        :if={match?({:custom, _label}, row.category)}
                        id={"task-category-#{row.task.id}"}
                        tone="fuchsia"
                        icon="hero-tag"
                        title="Category"
                      >
                        {Compliance.category_label(row.category)}
                      </.task_chip>
                      <.task_chip
                        :if={row.task.repeat != "none"}
                        id={"task-repeat-#{row.task.id}"}
                        tone="emerald"
                        icon="hero-arrow-path"
                        title={"Repeats #{row.task.repeat}"}
                      >
                        {repeat_label(row.task.repeat)}
                      </.task_chip>
                      <.task_chip
                        :if={row.task.remind_at}
                        tone="sky"
                        icon="hero-clock"
                        title="Reminder time"
                      >
                        {Calendar.strftime(row.task.remind_at, "%I:%M %p")}
                      </.task_chip>
                      <.task_chip
                        :if={row.task.email_reminder}
                        tone="indigo"
                        icon="hero-envelope"
                        title="Also by email"
                      >
                        Email
                      </.task_chip>
                    </div>

                    <p
                      :if={row[:task] && row.task.notes}
                      class="mt-0.5 line-clamp-2 max-w-xs text-xs text-base-content/45"
                    >
                      {row.task.notes}
                    </p>
                  </td>

                  <td class="py-2.5 pr-4 text-base-content/60">{row.period_label}</td>

                  <td class="py-2.5 pr-4 text-base-content/60">{format_date(row.due_date)}</td>

                  <td class="py-2.5 pr-4"><.status_badge status={row.status} /></td>

                  <td class="py-2.5 pr-4 text-base-content/60">{format_date(row.filed_on)}</td>

                  <td class="py-2.5 text-right">
                    <div :if={row[:task]} class="flex justify-end gap-1">
                      <button
                        :if={row.status != "Done"}
                        id={"task-complete-#{row.task.id}"}
                        type="button"
                        phx-click="complete_task"
                        phx-value-id={row.task.id}
                        class={row_action_class()}
                        title={"Mark #{row.type} done"}
                        aria-label={"Mark #{row.type} done"}
                      >
                        <.icon name="hero-check" class="size-4" />
                      </button>
                      <button
                        :if={row.status == "Done"}
                        id={"task-reopen-#{row.task.id}"}
                        type="button"
                        phx-click="reopen_task"
                        phx-value-id={row.task.id}
                        class={row_action_class()}
                        title={"Reopen #{row.type}"}
                        aria-label={"Reopen #{row.type}"}
                      >
                        <.icon name="hero-arrow-uturn-left" class="size-4" />
                      </button>
                      <button
                        id={"task-edit-#{row.task.id}"}
                        type="button"
                        phx-click="edit_task"
                        phx-value-id={row.task.id}
                        class={row_action_class()}
                        title={"Edit #{row.type}"}
                        aria-label={"Edit #{row.type}"}
                      >
                        <.icon name="hero-pencil-square" class="size-4" />
                      </button>
                      <button
                        id={"task-delete-#{row.task.id}"}
                        type="button"
                        phx-click="delete_task"
                        phx-value-id={row.task.id}
                        data-confirm={"Delete #{row.type}?"}
                        class={row_action_class()}
                        title={"Delete #{row.type}"}
                        aria-label={"Delete #{row.type}"}
                      >
                        <.icon name="hero-trash" class="size-4" />
                      </button>
                    </div>

                    <div :if={!row[:task]} class="flex justify-end gap-1">
                      <button
                        id={"view-#{row_id(row)}"}
                        type="button"
                        phx-click="show_detail"
                        phx-value-due={row.due_date}
                        phx-value-type={row.type}
                        class={row_action_class()}
                        title={"View #{row.type} details"}
                        aria-label={"View #{row.type} details"}
                      >
                        <.icon name="hero-eye" class="size-4" />
                      </button>

                      <%!-- GSTR-1 only: the other returns are summaries derived from it. --%>
                      <.link
                        :if={row.type == "GSTR-1"}
                        href={~p"/reports/gstr1/export?#{[period: row.period_key]}"}
                        class={row_action_class()}
                        title={"Download #{row.type} JSON for #{row.period_label}"}
                        aria-label={"Download #{row.type} JSON for #{row.period_label}"}
                      >
                        <.icon name="hero-arrow-down-tray" class="size-4" />
                      </.link>
                    </div>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>

          <p :if={@rows != []} class="mt-4 text-sm text-base-content/60">
            Showing 1 to {length(@rows)} of {length(@rows)} entries
          </p>
        </.card>

        <div class="flex flex-col gap-3">
          <.card>
            <div class="mb-3 flex items-center justify-between">
              <h2 class="text-sm font-semibold tracking-tight">Upcoming Due Dates</h2>

              <button
                type="button"
                phx-click="show_all"
                class="text-xs font-medium text-base-content/60 hover:text-base-content"
              >
                View All
              </button>
            </div>

            <ul :if={@upcoming != []} class="space-y-3">
              <.due_date_row :for={obligation <- @upcoming} obligation={obligation} />
            </ul>

            <.empty_state
              :if={@upcoming == []}
              icon="hero-check-circle"
              title="Nothing due"
              description={
                cond do
                  @obligations != [] -> "Every obligation for this year is filed."
                  Scope.vat?(@current_scope) -> "Your tasks and reminders appear here."
                  true -> "Filing deadlines appear here once a GSTIN is saved in Settings."
                end
              }
            />
          </.card>

          <.card id="filing-calendar" class="flex flex-1 flex-col">
            <h2 class="mb-2.5 text-sm font-semibold tracking-tight">Compliance Calendar</h2>

            <.month_calendar
              class="flex-1"
              weeks={@weeks}
              year={@calendar_year}
              month={@calendar_month}
              today={@today}
              selected={@selected_date}
            />
          </.card>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
