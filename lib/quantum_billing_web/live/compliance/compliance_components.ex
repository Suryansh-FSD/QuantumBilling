defmodule QuantumBillingWeb.ComplianceComponents do
  @moduledoc """
  Compliance page parts: category tabs, month calendar and upcoming-dates rail.
  Colour is used only for status.
  """
  use Phoenix.Component

  import QuantumBillingWeb.CoreComponents, only: [icon: 1, input: 1]
  import QuantumBillingWeb.DashboardComponents, only: [compliance_date_badge: 1]

  import QuantumBillingWeb.SharedComponents,
    only: [action_button_class: 0, secondary_button_class: 0]

  alias Phoenix.LiveView.JS
  alias QuantumBilling.Compliance
  alias QuantumBillingWeb.Format

  @doc """
  Renders the All / Returns / Payments / Other Compliances tab row, followed by
  a tab for each custom category in use.
  """
  attr :categories, :list, required: true
  attr :active, :any, required: true, doc: "a category key: an atom, or {:custom, label}"

  def tabs(assigns) do
    ~H"""
    <div
      id="compliance-tabs"
      class="-mb-px flex items-center gap-4 overflow-x-auto border-b border-base-300 [scrollbar-width:none]"
    >
      <button
        :for={{key, label} <- @categories}
        type="button"
        phx-click="filter_category"
        phx-value-category={Compliance.category_param(key)}
        class={[
          "shrink-0 whitespace-nowrap border-b-2 pb-2.5 text-sm transition-colors",
          if(@active == key,
            do: "border-base-content font-medium text-base-content",
            else: "border-transparent text-base-content/60 hover:text-base-content"
          )
        ]}
      >
        {label}
      </button>
    </div>
    """
  end

  @doc "One entry of the upcoming rail. `days_until` is negative once the date has passed."
  attr :obligation, :map, required: true

  def due_date_row(assigns) do
    ~H"""
    <li class="flex items-center gap-3">
      <.compliance_date_badge
        month={Calendar.strftime(@obligation.due_date, "%b")}
        day={Calendar.strftime(@obligation.due_date, "%d")}
        tone={badge_tone(@obligation.days_until)}
      />
      <div class="min-w-0 flex-1">
        <p class="truncate text-sm font-medium">
          {@obligation.type}<span :if={!@obligation[:task]}> - {@obligation.period_label}</span>
        </p>

        <p class={["text-xs", countdown_class(@obligation.days_until)]}>
          {countdown(@obligation.days_until)}
        </p>
      </div>

      <span class={[
        "inline-flex shrink-0 items-center rounded-full border px-2 py-0.5 text-xs font-medium",
        status_tone(@obligation.status)
      ]}>
        {@obligation.status}
      </span>
    </li>
    """
  end

  @doc """
  Formats a signed day count the way the rail reads it.
  """
  def countdown(0), do: "Due today"
  def countdown(1), do: "Due tomorrow"
  def countdown(-1), do: "Overdue by 1 day"
  def countdown(days) when days > 1, do: "Due in #{days} days"
  def countdown(days), do: "Overdue by #{abs(days)} days"

  defp countdown_class(days) when days < 0, do: "text-error"
  defp countdown_class(days) when days <= 7, do: "text-warning"
  defp countdown_class(_days), do: "text-base-content/45"

  defp badge_tone(days) when days < 0, do: :overdue
  defp badge_tone(days) when days <= 7, do: :due_soon
  defp badge_tone(_days), do: :neutral

  # Literal class strings so Tailwind emits them.
  defp status_tone(status) when status in ["Filed", "Done"],
    do:
      "border-emerald-200 bg-emerald-50 text-emerald-700 " <>
        "dark:border-emerald-900 dark:bg-emerald-950 dark:text-emerald-300"

  defp status_tone("Pending"),
    do:
      "border-amber-200 bg-amber-50 text-amber-700 " <>
        "dark:border-amber-900 dark:bg-amber-950 dark:text-amber-300"

  defp status_tone("Overdue"),
    do:
      "border-rose-200 bg-rose-50 text-rose-700 " <>
        "dark:border-rose-900 dark:bg-rose-950 dark:text-rose-300"

  defp status_tone(_other), do: "border-base-300 bg-base-200 text-base-content/60"

  defp dot_tone(status) when status in ["Filed", "Done"], do: "bg-emerald-500"
  defp dot_tone("Pending"), do: "bg-amber-500"
  defp dot_tone("Overdue"), do: "bg-rose-500"
  defp dot_tone(_other), do: "bg-base-content/30"

  @doc """
  A month grid marking days with an obligation. `weeks` comes from `Compliance.calendar_weeks/3`.
  """
  attr :weeks, :list, required: true
  attr :year, :integer, required: true
  attr :month, :integer, required: true
  attr :today, Date, required: true
  attr :selected, Date, default: nil, doc: "the day the task list is narrowed to"
  attr :class, :any, default: nil

  def month_calendar(assigns) do
    ~H"""
    <div class={["flex flex-col", @class]}>
      <div class="mb-3 flex items-center justify-between">
        <button
          type="button"
          phx-click="prev_month"
          class="flex size-7 items-center justify-center rounded-field text-base-content/45 transition-colors hover:bg-base-200 hover:text-base-content"
          aria-label="Previous month"
        >
          <.icon name="hero-chevron-left" class="size-4" />
        </button>

        <p class="text-sm font-medium">
          {Calendar.strftime(Date.new!(@year, @month, 1), "%B %Y")}
        </p>

        <button
          type="button"
          phx-click="next_month"
          class="flex size-7 items-center justify-center rounded-field text-base-content/45 transition-colors hover:bg-base-200 hover:text-base-content"
          aria-label="Next month"
        >
          <.icon name="hero-chevron-right" class="size-4" />
        </button>
      </div>

      <%!-- Given spare height, the week rows (1fr) share it and the weekday row stays auto. --%>
      <div class="grid flex-1 grid-cols-7 grid-rows-[auto] auto-rows-fr gap-y-1 text-center">
        <span :for={day <- ~w(Sun Mon Tue Wed Thu Fri Sat)} class="pb-1 text-2xs text-base-content/45">
          {day}
        </span>

        <button
          :for={cell <- List.flatten(@weeks)}
          type="button"
          phx-click="select_day"
          phx-value-date={cell.date}
          disabled={cell.obligations == [] and cell.date != @selected}
          class={[
            "flex flex-col items-center justify-center gap-0.5 rounded-field py-0.5 transition-colors",
            "disabled:cursor-default enabled:cursor-pointer enabled:hover:bg-base-200/70"
          ]}
          aria-pressed={to_string(cell.date == @selected)}
          aria-label={day_label(cell)}
        >
          <span class={[
            "flex size-7 items-center justify-center rounded-full text-xs",
            cell.date == @selected && "ring-2 ring-base-content ring-offset-1 ring-offset-base-100",
            cond do
              cell.date == @today -> "bg-base-content font-semibold text-base-100"
              not cell.in_month? -> "text-base-content/25"
              cell.obligations != [] -> "bg-base-200 font-medium"
              true -> "text-base-content/60"
            end
          ]}>
            {cell.date.day}
          </span>

          <span class="flex h-1.5 items-center gap-0.5">
            <span
              :for={obligation <- Enum.take(cell.obligations, 3)}
              class={["size-1.5 rounded-full", dot_tone(obligation.status)]}
            />
          </span>
        </button>
      </div>

      <div class="mt-3 flex items-center justify-center gap-3 border-t border-base-300 pt-3">
        <span
          :for={
            {label, status} <- [
              {"Filed or done", "Filed"},
              {"Pending", "Pending"},
              {"Overdue", "Overdue"}
            ]
          }
          class="flex items-center gap-1.5 text-xs text-base-content/60"
        >
          <span class={["size-2 rounded-full", dot_tone(status)]} />{label}
        </span>
      </div>
    </div>
    """
  end

  @doc """
  The detail panel for a row: what the obligation is, its period and due date,
  and marking it filed (or undoing that). `filing_form` is set while the
  mark-as-filed form is open.
  """
  attr :obligation, :map, required: true
  attr :filing_form, Phoenix.HTML.Form, default: nil
  attr :today, Date, required: true

  def obligation_detail(assigns) do
    assigns = assign(assigns, :filing, assigns.obligation[:filing])

    ~H"""
    <div id="obligation-detail" class="rounded-box border border-base-300 bg-base-200/60 p-4">
      <div class="flex items-start justify-between gap-3">
        <div>
          <p class="text-sm font-semibold tracking-tight">
            {@obligation.type} &mdash; {@obligation.period_label}
          </p>

          <p class="mt-0.5 text-xs text-base-content/60">{@obligation.subtitle}</p>
        </div>

        <button
          type="button"
          phx-click="close_detail"
          class="flex size-7 items-center justify-center rounded-field text-base-content/45 transition-colors hover:bg-base-200 hover:text-base-content"
          aria-label="Close details"
        >
          <.icon name="hero-x-mark" class="size-4" />
        </button>
      </div>

      <dl class="mt-3 grid grid-cols-2 gap-3 sm:grid-cols-4">
        <div>
          <dt class="text-2xs uppercase tracking-wider text-base-content/45">Due date</dt>

          <dd class="mt-0.5 text-sm">{Format.format_date(@obligation.due_date)}</dd>
        </div>

        <div>
          <dt class="text-2xs uppercase tracking-wider text-base-content/45">Status</dt>

          <dd id="obligation-detail-status" class="mt-0.5 text-sm">{@obligation.status}</dd>
        </div>

        <div>
          <dt class="text-2xs uppercase tracking-wider text-base-content/45">Filed on</dt>

          <dd class="mt-0.5 text-sm">{Format.format_date(@obligation.filed_on)}</dd>
        </div>

        <div>
          <dt class="text-2xs uppercase tracking-wider text-base-content/45">Statutory rule</dt>

          <dd class="mt-0.5 text-sm">{rule(@obligation.type)}</dd>
        </div>

        <div :if={@filing && @filing.arn}>
          <dt class="text-2xs uppercase tracking-wider text-base-content/45">ARN</dt>

          <dd id="obligation-detail-arn" class="mt-0.5 font-mono text-sm">{@filing.arn}</dd>
        </div>
      </dl>

      <p
        :if={@filing && @filing.note}
        id="obligation-detail-note"
        class="mt-3 whitespace-pre-line text-sm text-base-content/70"
      >
        {@filing.note}
      </p>

      <div
        :if={@filing}
        class="mt-4 flex flex-wrap items-center justify-between gap-2 border-t border-base-300 pt-3"
      >
        <p class="flex items-center gap-1.5 text-xs text-base-content/60">
          <.icon name="hero-check-badge" class="size-4 text-emerald-500" />
          Marked as filed. Reminders and calendar events for it have stopped.
        </p>

        <button
          id="undo-filed-button"
          type="button"
          phx-click="undo_filing"
          data-confirm={"Mark #{@obligation.type} for #{@obligation.period_label} as not filed? Its reminders start again."}
          class={secondary_button_class()}
        >
          <.icon name="hero-arrow-uturn-left" class="size-4" /> Undo
        </button>
      </div>

      <div
        :if={is_nil(@filing) and is_nil(@filing_form)}
        class="mt-4 flex justify-end border-t border-base-300 pt-3"
      >
        <button
          id="mark-filed-button"
          type="button"
          phx-click="open_filing"
          class={action_button_class()}
        >
          <.icon name="hero-check" class="size-4" /> Mark as filed
        </button>
      </div>

      <.form
        :if={is_nil(@filing) and @filing_form}
        for={@filing_form}
        id="filing-form"
        phx-change="validate_filing"
        phx-submit="save_filing"
        class="mt-4 border-t border-base-300 pt-3 motion-safe:animate-[qb-rise_180ms_ease-out]"
      >
        <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
          <.input
            field={@filing_form[:filed_on]}
            type="date"
            label="Filed on"
            max={Date.to_iso8601(@today)}
            required
          />
          <.input
            field={@filing_form[:arn]}
            type="text"
            label="ARN (optional)"
            placeholder="AA0705241234567"
            maxlength="20"
            autocomplete="off"
            phx-debounce="300"
            phx-mounted={JS.focus()}
          />
        </div>

        <.input
          field={@filing_form[:note]}
          type="textarea"
          label="Note (optional)"
          maxlength="500"
          phx-debounce="300"
        />

        <div class="mt-3 flex justify-end gap-2">
          <button
            id="filing-cancel"
            type="button"
            phx-click="cancel_filing"
            class={secondary_button_class()}
          >
            Cancel
          </button>
          <button
            id="filing-save"
            type="submit"
            phx-disable-with="Saving…"
            class={action_button_class()}
          >
            Save
          </button>
        </div>
      </.form>
    </div>
    """
  end

  @doc """
  The dialog that adds or edits a task or reminder.
  """
  attr :form, Phoenix.HTML.Form, required: true
  attr :kind, :string, required: true
  attr :editing?, :boolean, required: true

  attr :author?, :boolean,
    default: true,
    doc: "whether the viewer wrote it; only the author picks Only me and the email"

  def task_dialog(assigns) do
    assigns =
      assign(assigns,
        custom?: to_string(assigns.form[:category].value) == "custom",
        repeat: to_string(assigns.form[:repeat].value || "none")
      )

    ~H"""
    <div
      id="task-dialog"
      role="dialog"
      aria-modal="true"
      aria-labelledby="task-dialog-title"
      class="fixed inset-0 z-50 flex items-center justify-center overflow-y-auto p-4"
      phx-window-keydown="cancel_task"
      phx-key="escape"
    >
      <div class="fixed inset-0 bg-base-content/30 backdrop-blur-sm" phx-click="cancel_task" />

      <div class="relative max-h-[calc(100dvh-2rem)] w-full max-w-md overflow-y-auto rounded-box border border-base-300 bg-base-100 p-5 shadow-xl">
        <div class="mb-4 flex items-start justify-between gap-3">
          <div>
            <h2 id="task-dialog-title" class="text-sm font-semibold tracking-tight">
              {if @editing?, do: "Edit", else: "Add"} {@kind}
            </h2>

            <p class="mt-0.5 text-xs text-base-content/60">
              It appears with your filing deadlines, in the bell and, unless it is
              yours only, in any connected calendar.
            </p>
          </div>

          <button
            type="button"
            phx-click="cancel_task"
            class="flex size-7 items-center justify-center rounded-field text-base-content/45 transition-colors hover:bg-base-200 hover:text-base-content"
            aria-label="Close"
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>

        <.form for={@form} id="task-form" phx-change="validate_task" phx-submit="save_task">
          <div class="space-y-3">
            <.input
              field={@form[:title]}
              type="text"
              label="Title"
              maxlength="200"
              phx-debounce="300"
              phx-mounted={JS.focus()}
              required
            />
            <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
              <.input field={@form[:due_date]} type="date" label="Due date" required />
              <.input
                field={@form[:category]}
                type="select"
                label="Category"
                options={Compliance.task_categories()}
              />
            </div>
            <div
              :if={@custom?}
              id="task-custom-category"
              class="motion-safe:animate-[qb-rise_180ms_ease-out]"
            >
              <.input
                field={@form[:custom_category]}
                type="text"
                label="Category name"
                placeholder="Rent, Insurance, Trade licence…"
                maxlength="40"
                phx-debounce="300"
                phx-mounted={JS.focus()}
              />
            </div>

            <.input
              field={@form[:repeat]}
              type="select"
              label="Repeat"
              options={Compliance.repeat_options()}
            />
            <p
              :if={@repeat != "none"}
              id="task-repeat-hint"
              class="-mt-1 text-xs text-base-content/50"
            >
              Marking it done adds the next one automatically.
            </p>

            <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
              <.input
                field={@form[:remind_days_before]}
                type="number"
                label="Remind me, days before"
                min="0"
                max="365"
              />
              <.input
                field={@form[:remind_at]}
                type="time"
                label="At (optional)"
                value={time_value(@form[:remind_at].value)}
              />
            </div>

            <div
              :if={@author?}
              id="task-delivery-options"
              class="space-y-2 rounded-field border border-base-300 bg-base-200/40 px-3 py-2.5"
            >
              <.input
                field={@form[:private]}
                type="checkbox"
                label="Only me — hide it and its reminder from the rest of the team"
              />
              <.input
                field={@form[:email_reminder]}
                type="checkbox"
                label="Also email me the reminder"
              />
            </div>
            <.input
              field={@form[:notes]}
              type="textarea"
              label="Notes"
              maxlength="2000"
              phx-debounce="300"
            />
          </div>

          <div class="mt-4 flex justify-end gap-2">
            <button
              id="task-cancel"
              type="button"
              phx-click="cancel_task"
              class={secondary_button_class()}
            >
              Cancel
            </button>
            <button
              id="task-save"
              type="submit"
              phx-disable-with="Saving..."
              class={action_button_class()}
            >
              {if @editing?, do: "Save changes", else: "Add #{@kind}"}
            </button>
          </div>
        </.form>
      </div>
    </div>
    """
  end

  # A time input wants "HH:MM"; the form holds a Time, or the raw text typed.
  defp time_value(%Time{} = time), do: Calendar.strftime(time, "%H:%M")
  defp time_value(value) when is_binary(value), do: value
  defp time_value(_none), do: nil

  # Screen-reader label for a cell.
  defp day_label(%{obligations: []} = cell), do: Format.format_date(cell.date)

  defp day_label(cell) do
    due = Enum.map_join(cell.obligations, ", ", & &1.type)
    "#{Format.format_date(cell.date)} — #{due} due"
  end

  defp rule("GSTR-1"), do: "11th of the following month"
  defp rule("GSTR-3B"), do: "20th of the following month"
  defp rule("CMP-08"), do: "18th after quarter end"
  defp rule("GSTR-9"), do: "31 December after year end"
  defp rule("GSTR-9C"), do: "31 December after year end"
  defp rule(_type), do: "—"
end
