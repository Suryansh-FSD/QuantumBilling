defmodule QuantumBillingWeb.SharedComponents do
  @moduledoc "UI pieces shared across features: pills, cards, form fields, tables and pagination."
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  import QuantumBillingWeb.CoreComponents, only: [icon: 1, input: 1]

  # Twenty-style sizes: 24px buttons with 4px corners, 13px text, a blue accent.
  @action_button_class "inline-flex h-6 shrink-0 items-center gap-1 rounded-field bg-primary " <>
                         "px-2 text-sm font-medium text-primary-content transition-colors " <>
                         "hover:bg-primary/90"

  @secondary_button_class "inline-flex h-6 shrink-0 items-center gap-1 rounded-field border " <>
                            "border-base-300 bg-base-100 px-2 text-sm text-base-content/70 " <>
                            "transition-colors hover:bg-base-200 hover:text-base-content"

  @filter_input_class "h-7 w-full rounded-field border border-base-300 bg-base-100 pl-7 pr-2 " <>
                        "text-sm placeholder:text-base-content/45 focus:outline-none " <>
                        "focus:border-primary"

  # Borderless, like Twenty's Filter / Sort / Options.
  @filter_button_class "inline-flex h-6 shrink-0 items-center gap-1 rounded-field px-1.5 " <>
                         "text-sm text-base-content/60 transition-colors " <>
                         "hover:bg-base-200 hover:text-base-content"

  @row_action_class "flex size-6 items-center justify-center rounded-field text-base-content/45 " <>
                      "transition-colors hover:bg-base-200 hover:text-base-content"

  @row_delete_class "flex size-6 items-center justify-center rounded-field text-base-content/45 " <>
                      "transition-colors hover:bg-error/10 hover:text-error"

  @form_control_base "w-full rounded-field border border-base-300 bg-base-100 px-2 text-sm " <>
                       "text-base-content placeholder:text-base-content/40 " <>
                       "focus:outline-none focus:border-primary " <>
                       "disabled:bg-base-200 disabled:text-base-content/60"

  @form_input_class "h-8 " <> @form_control_base
  @form_select_class "h-8 appearance-none pr-7 " <> @form_control_base
  @form_textarea_class "min-h-20 py-1.5 leading-relaxed " <> @form_control_base
  @form_error_class "border-error focus:border-error"

  @micro_label_class "text-2xs font-medium uppercase tracking-wider text-base-content/45"

  @avatar_class "flex size-7 items-center justify-center rounded-full text-2xs font-semibold"

  # Twenty's grid: 32px rows, hairlines between every cell, quiet sentence-case
  # headers. The arbitrary variants outrank daisyUI's .table padding. The
  # tables use separate borders, so a `<tr>` border never paints: every line
  # sits on the cells, and daisyUI's last-row exception is overridden.
  @table_head_class "border-b border-base-300 bg-(--qb-head-bg) text-sm font-normal " <>
                      "text-base-content/60 [&>th]:h-8 [&>th]:px-2 [&>th]:py-0 " <>
                      "[&>th]:border-r [&>th]:border-b [&>th]:border-base-300 [&>th:last-child]:border-r-0"

  @table_row_class "border-b border-base-300 text-sm transition-colors " <>
                     "hover:bg-(--qb-row-hover) [&>td]:h-8 [&>td]:px-2 [&>td]:py-0 " <>
                     "[&>td]:border-r [&>td]:border-b [&>td]:border-base-300 [&>td:last-child]:border-r-0"

  @doc "The small blue call-to-action button used in page headers (Twenty's + Create)."
  def action_button_class, do: @action_button_class

  @doc "The outlined companion to `action_button_class/0`, for toolbar controls."
  def secondary_button_class, do: @secondary_button_class

  @doc "The search field used by the list-page toolbars (leaves room for a leading icon)."
  def filter_input_class, do: @filter_input_class

  @doc "The compact button beside `filter_input_class/0`; a size down from `secondary_button_class/0`."
  def filter_button_class, do: @filter_button_class

  @doc "The small, icon-only button used inside table rows."
  def row_action_class, do: @row_action_class

  @doc "The bin button at the end of a table row's actions."
  def row_delete_class, do: @row_delete_class

  @doc "A text/date/number input on an app form: 32px tall."
  def form_input_class, do: @form_input_class

  @doc "A `<select>` on an app form."
  def form_select_class, do: @form_select_class

  @doc "A `<textarea>` on an app form."
  def form_textarea_class, do: @form_textarea_class

  @doc "The invalid state for any of the form controls above."
  def form_error_class, do: @form_error_class

  @doc "The uppercase micro label used for sidebar sections and table headers."
  def micro_label_class, do: @micro_label_class

  @doc "The circular initials chip, shared by the profile menu and the client list."
  def avatar_class, do: @avatar_class

  @doc "The `<tr>` inside `<thead>`; pairs with `table_row_class/0`."
  def table_head_class, do: @table_head_class

  @doc "A body `<tr>`: 32px tall, a hairline around every cell, hover tint."
  def table_row_class, do: @table_row_class

  @doc "The surface every panel sits on: a hairline-bordered white box."
  attr :class, :any, default: nil
  attr :padding, :string, default: "p-3"
  attr :as, :string, default: "div", doc: "the tag to render, e.g. `button` for clickable tiles"
  attr :rest, :global, include: ~w(type)

  slot :inner_block, required: true

  def card(assigns) do
    ~H"""
    <.dynamic_tag
      tag_name={@as}
      class={[
        "rounded-box border border-base-300 bg-base-100",
        @padding,
        @class
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </.dynamic_tag>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :icon, :string, required: true
  attr :open, :boolean, default: true
  attr :class, :any, default: nil, doc: "for the body"
  slot :inner_block, required: true

  @doc """
  A collapsible section of a record panel: a quiet heading row and its
  fields, with a hairline above. Shared by the client, invoice and quotation
  editors.
  """
  # Toggled in the browser: a JS-set attribute survives the re-render each
  # save causes, where a <details> would spring back open. Rendered as "true",
  # the value the toggle flips, so a closed section opens on the first click.
  def panel_section(assigns) do
    ~H"""
    <section
      id={@id}
      data-collapsed={!@open && "true"}
      phx-hook=".RevealInvalid"
      class="group border-t border-base-300 first:border-t-0"
    >
      <button
        type="button"
        id={"#{@id}-toggle"}
        aria-expanded={to_string(@open)}
        aria-controls={"#{@id}-body"}
        phx-click={
          JS.toggle_attribute({"data-collapsed", "true"}, to: "##{@id}")
          |> JS.toggle_attribute({"aria-expanded", "true", "false"})
        }
        class="flex h-9 w-full cursor-pointer items-center gap-1.5 px-2 text-xs font-medium text-base-content/55 transition-colors hover:text-base-content"
      >
        <.icon
          name="hero-chevron-down"
          class="size-3 transition-transform group-data-collapsed:-rotate-90"
        />
        <.icon name={@icon} class="size-3.5" /> {@title}
      </button>
      <div id={"#{@id}-body"} class={["space-y-1 pb-3 group-data-collapsed:hidden", @class]}>
        {render_slot(@inner_block)}
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".RevealInvalid">
        // A submit's native validation can't focus or point at a field in a
        // collapsed (hidden) section, so the panel would seem not to respond.
        // "invalid" fires on each failing field first: this section opens then,
        // through LiveView's JS so a later render keeps it open.
        export default {
          mounted() {
            this.el.addEventListener("invalid", () => {
              if (this.el.hasAttribute("data-collapsed")) {
                this.js().removeAttribute(this.el, "data-collapsed")
                const toggle = this.el.querySelector(`#${this.el.id}-toggle`)
                if (toggle) this.js().setAttribute(toggle, "aria-expanded", "true")
              }
            }, true)
          }
        }
      </script>
    </section>
    """
  end

  @doc "The QuantumBilling mark: icon and wordmark."
  attr :class, :any, default: nil
  attr :icon_class, :any, default: "size-6"
  attr :label_class, :any, default: "text-sm font-semibold tracking-tight"

  def brand_mark(assigns) do
    ~H"""
    <div class={["flex items-center gap-2", @class]}>
      <.icon name="hero-receipt-percent" class={["shrink-0", @icon_class]} />
      <span class={["truncate", @label_class]}>QuantumBilling</span>
    </div>
    """
  end

  @doc """
  A chevron that opens a panel of help text when clicked.

  Uses a hidden checkbox (not focus) so only a click opens it; a hook closes it
  on outside click or Escape. Renders spans so it fits inside an `<h1>`.
  """
  attr :id, :string, required: true

  attr :label, :string,
    default: "More information",
    doc: "the accessible name for the icon-only trigger"

  attr :class, :any, default: nil

  slot :inner_block, required: true

  def help_popover(assigns) do
    ~H"""
    <span class={["group relative inline-flex", @class]}>
      <input type="checkbox" id={@id} class="peer sr-only" phx-hook=".HelpPopover" />
      <label
        for={@id}
        aria-label={@label}
        class={[
          "flex size-6 cursor-pointer items-center justify-center rounded-field",
          "text-base-content/45 transition-colors hover:bg-base-200 hover:text-base-content"
        ]}
      >
        <.icon
          name="hero-chevron-down"
          class="size-4 transition-transform duration-200 group-has-[:checked]:rotate-180"
        />
      </label>
      <%!-- Stops the <h1> text style cascading in. --%>
      <span class={[
        "invisible absolute left-0 top-full z-20 mt-1 block w-80 space-y-4 opacity-0",
        "rounded-box border border-base-300 bg-base-100 p-4 shadow-lg",
        "text-left text-sm font-normal tracking-normal",
        "transition-opacity duration-150 peer-checked:visible peer-checked:opacity-100"
      ]}>
        {render_slot(@inner_block)}
      </span>
    </span>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".HelpPopover">
      // The chevron opens it; this is only about closing. Without it the panel
      // would sit over the form until you found the chevron again.
      export default {
        mounted() {
          this.onClick = (e) => {
            if (!this.el.parentElement.contains(e.target)) this.el.checked = false
          }
          this.onKey = (e) => {
            if (e.key === "Escape") this.el.checked = false
          }
          document.addEventListener("click", this.onClick)
          document.addEventListener("keydown", this.onKey)
        },

        destroyed() {
          document.removeEventListener("click", this.onClick)
          document.removeEventListener("keydown", this.onKey)
        }
      }
    </script>
    """
  end

  @doc "A status pill for invoice, quotation and client statuses; unknown ones are neutral."
  attr :status, :string, required: true

  def status_badge(assigns) do
    ~H"""
    <span class={[
      "inline-block max-w-full truncate rounded-full border px-2 py-0.5 align-middle text-xs font-medium whitespace-nowrap",
      status_badge_class(@status)
    ]}>{@status}</span>
    """
  end

  @positive "border-emerald-200 bg-emerald-50 text-emerald-700 dark:border-emerald-900 dark:bg-emerald-950 dark:text-emerald-300"
  @pending "border-amber-200 bg-amber-50 text-amber-700 dark:border-amber-900 dark:bg-amber-950 dark:text-amber-300"
  @negative "border-rose-200 bg-rose-50 text-rose-700 dark:border-rose-900 dark:bg-rose-950 dark:text-rose-300"
  @neutral "border-base-300 bg-base-200 text-base-content/60"
  @informative "border-sky-200 bg-sky-50 text-sky-700 dark:border-sky-900 dark:bg-sky-950 dark:text-sky-300"

  defp status_badge_class("E-Invoice Generated"), do: @positive
  defp status_badge_class("Pending E-Invoice"), do: @pending
  defp status_badge_class("Draft"), do: @neutral
  defp status_badge_class("E-Invoice Failed"), do: @negative
  defp status_badge_class("Cancelled"), do: @neutral
  defp status_badge_class("Credited"), do: @informative
  defp status_badge_class("Active"), do: @positive
  defp status_badge_class("Inactive"), do: @pending
  defp status_badge_class("Blocked"), do: @negative
  defp status_badge_class("Expired"), do: @pending
  defp status_badge_class("Filed"), do: @positive
  defp status_badge_class("Done"), do: @positive
  defp status_badge_class("Pending"), do: @pending
  defp status_badge_class("Overdue"), do: @negative
  # Quotations.
  defp status_badge_class("Sent"), do: @informative
  defp status_badge_class("Accepted"), do: @positive
  defp status_badge_class("Declined"), do: @negative
  defp status_badge_class(_other), do: @neutral

  @doc "Says whether a portal result was filed for real or only simulated."
  attr :mode, :string, required: true, doc: ~s("demo" or "live")
  attr :id, :string, default: nil
  attr :compact, :boolean, default: false

  def portal_mode_badge(assigns) do
    ~H"""
    <span
      id={@id}
      data-mode={@mode}
      title={
        if(@mode == "live",
          do: "Accepted by the government portal",
          else: "Generated locally in demo mode; not filed with the government"
        )
      }
      class={[
        "inline-flex items-center gap-1 rounded-full border px-2 py-0.5 align-middle text-xs font-medium whitespace-nowrap",
        portal_mode_class(@mode)
      ]}
    >
      <.icon
        name={if(@mode == "live", do: "hero-check-badge", else: "hero-beaker")}
        class="size-3.5"
      />
      {portal_mode_label(@mode, @compact)}
    </span>
    """
  end

  defp portal_mode_class("live"), do: @positive
  defp portal_mode_class(_demo), do: @pending

  defp portal_mode_label("live", true), do: "Filed"
  defp portal_mode_label("live", false), do: "Filed on portal"
  defp portal_mode_label(_demo, true), do: "Demo"
  defp portal_mode_label(_demo, false), do: "Demo – not filed with the government"

  @doc """
  A labelled form control. Extra attrs go to `CoreComponents.input/1`,
  which also draws the errors.

  `type="money"` takes and shows minor units in `currency` (INR unless given),
  with the currency's decimal places.
  """
  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :type, :string, default: "text"
  attr :currency, :string, default: "INR", doc: "for `type=\"money\"`"
  attr :required, :boolean, default: false
  attr :hint, :string, default: nil
  attr :class, :any, default: nil

  attr :layout, :string,
    default: "stacked",
    values: ~w(stacked row),
    doc: "`row` puts the label on the left and draws the control as plain text until hovered"

  # Lets password managers fill auth forms.
  attr :rest, :global,
    include: ~w(options prompt placeholder readonly disabled min max step rows maxlength
                autocomplete spellcheck)

  def field(%{type: "money"} = assigns) do
    rest =
      %{min: "0", step: QuantumBilling.Currency.step(assigns.currency)}
      |> Map.merge(assigns.rest)
      |> Map.put(
        :value,
        QuantumBillingWeb.Format.money_input(assigns.field.value, assigns.currency)
      )

    assigns
    |> assign(type: "number", rest: rest)
    |> field()
  end

  def field(%{layout: "row"} = assigns) do
    assigns = assign(assigns, :errors, field_errors(assigns.field))

    ~H"""
    <div class="grid grid-cols-[8.5rem_minmax(0,1fr)] items-start gap-x-2">
      <label
        for={@field.id}
        class="flex min-h-8 items-center truncate text-sm text-base-content/55"
        title={@label}
      >
        {@label}<span :if={@required} class="ml-0.5 text-error">*</span>
      </label>

      <%!-- The fieldset gap and margin would double the row height. --%>
      <div class="min-w-0 [&_.fieldset]:mb-0 [&_.fieldset]:gap-0.5 [&_.fieldset]:py-0">
        <.input
          field={@field}
          type={@type}
          required={@required}
          class={[cell_control_class(@type), @class, @errors == [] && "border-transparent"]}
          error_class="border-error focus:border-error"
          {@rest}
        />
        <p :if={@hint && @errors == []} class="mt-0.5 px-2 text-2xs text-base-content/45">
          {@hint}
        </p>
      </div>
    </div>
    """
  end

  def field(assigns) do
    assigns = assign(assigns, :errors, field_errors(assigns.field))

    ~H"""
    <div>
      <label for={@field.id} class="mb-1.5 block text-xs font-medium text-base-content/60">
        {@label}<span :if={@required} class="ml-0.5 text-error">*</span>
      </label>

      <.input
        field={@field}
        type={@type}
        required={@required}
        class={[control_class(@type), @class, @errors != [] && form_error_class()]}
        error_class={form_error_class()}
        {@rest}
      />
      <p :if={@hint && @errors == []} class="mt-1 text-2xs text-base-content/45">{@hint}</p>
    </div>
    """
  end

  # The row layout's control: no border colour of its own, so the error
  # border never competes with a transparent one.
  @cell_control_base "w-full rounded-field border bg-transparent px-2 text-sm text-base-content " <>
                       "placeholder:text-base-content/35 transition-colors hover:bg-base-200 " <>
                       "focus:bg-base-100 focus:border-primary focus:outline-none " <>
                       "disabled:text-base-content/45 disabled:hover:bg-transparent"

  defp cell_control_class("select"),
    do: "h-8 cursor-pointer appearance-none pr-7 " <> @cell_control_base

  defp cell_control_class("textarea"),
    do: "min-h-16 py-1.5 leading-relaxed " <> @cell_control_base

  defp cell_control_class(_type), do: "h-8 " <> @cell_control_base

  defp control_class("select"), do: form_select_class()
  defp control_class("textarea"), do: form_textarea_class()
  defp control_class(_type), do: form_input_class()

  # Same rule as input/1: errors only for touched fields.
  defp field_errors(%Phoenix.HTML.FormField{} = field) do
    if Phoenix.Component.used_input?(field) do
      Enum.map(field.errors, &translate_field_error/1)
    else
      []
    end
  end

  defp translate_field_error({msg, opts}) do
    Enum.reduce(opts, msg, fn {key, value}, acc ->
      String.replace(acc, "%{#{key}}", fn _ -> to_string(value) end)
    end)
  end

  @doc "The empty state for a list or panel with no records."
  attr :icon, :string, default: "hero-inbox"
  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :class, :any, default: nil

  slot :action

  def empty_state(assigns) do
    ~H"""
    <div class={["flex flex-col items-center px-6 py-10 text-center", @class]}>
      <span class="relative mb-4 flex size-14 items-center justify-center rounded-box border border-base-300 bg-base-100 text-base-content/35 shadow-sm">
        <span class="absolute -right-1.5 -top-1.5 size-4 rounded-full border border-base-300 bg-base-200" />
        <.icon name={@icon} class="size-6" />
      </span>

      <p class="text-base font-semibold text-base-content">{@title}</p>

      <p :if={@description} class="mt-1 max-w-sm text-sm text-base-content/50">{@description}</p>

      <div :if={@action != []} class="mt-4">{render_slot(@action)}</div>
    </div>
    """
  end

  @doc "The invoice's UPI QR, or the reason there is none."
  attr :invoice, :any, required: true
  attr :size_class, :string, default: "size-48"
  attr :caption, :string, default: nil
  attr :caption_class, :string, default: "mt-2 text-2xs text-base-content/60"

  def upi_qr(assigns) do
    # Read once: this renders per row. The UPI ID is the one the invoice was issued with.
    organization =
      QuantumBilling.Settings.get_organization()
      |> QuantumBilling.Settings.Organization.with_payee(assigns.invoice)

    assigns =
      assigns
      |> assign(
        :svg,
        QuantumBilling.Payments.QRCode.generate_invoice_upi_qr(assigns.invoice,
          organization: organization
        )
      )
      |> assign(:configured?, QuantumBilling.Payments.QRCode.upi_configured?(organization))
      |> assign(:payable?, QuantumBilling.Payments.online_payable?(assigns.invoice))

    ~H"""
    <div class="flex flex-col items-center">
      <div :if={@svg != ""} class={[@size_class, "rounded-xl bg-white p-2"]}>
        {Phoenix.HTML.raw(@svg)}
      </div>

      <div
        :if={@svg == ""}
        class={[
          @size_class,
          "flex flex-col items-center justify-center gap-2 rounded-xl border border-dashed",
          "border-base-300 bg-base-200/40 p-4 text-center"
        ]}
      >
        <.icon name="hero-qr-code" class="size-6 text-base-content/30" />
        <p class="text-2xs leading-snug text-base-content/50">
          <%= cond do %>
            <% not @payable? -> %>
              UPI collects rupees only, so there is no QR for a {@invoice.currency} invoice.
            <% @configured? -> %>
              This invoice has no amount to collect yet.
            <% true -> %>
              Add your UPI ID in Settings › Integrations to show a payment QR here.
          <% end %>
        </p>
      </div>

      <p :if={@caption && @svg != ""} class={@caption_class}>{@caption}</p>
    </div>
    """
  end

  @doc "A `<th>` button that toggles sorting for `field`."
  attr :label, :string, required: true
  attr :field, :atom, required: true

  attr :icon, :string, default: nil, doc: "a hero icon before the label, as Twenty's headers have"

  def sortable_th(assigns) do
    ~H"""
    <button
      type="button"
      class="inline-flex max-w-full items-center gap-1.5 truncate hover:text-base-content"
      phx-click="sort"
      phx-value-field={@field}
    >
      <.icon :if={@icon} name={@icon} class="size-3.5 shrink-0 text-(--qb-faint)" />
      {@label}
    </button>
    """
  end

  @doc "A plain column heading with Twenty's leading icon."
  attr :label, :string, required: true
  attr :icon, :string, default: nil

  def col_head(assigns) do
    ~H"""
    <span class="inline-flex max-w-full items-center gap-1.5 truncate">
      <.icon :if={@icon} name={@icon} class="size-3.5 shrink-0 text-(--qb-faint)" />
      {@label}
    </span>
    """
  end

  @doc """
  Twenty's `+ Add New` row: one full-width cell directly under the last entry.
  The id goes on the link, so tests and keyboard users reach it directly.
  """
  attr :id, :string, required: true
  attr :patch, :string, required: true
  attr :columns, :integer, required: true, doc: "how many columns the table has"
  attr :label, :string, default: "Add New"

  def table_add_row(assigns) do
    ~H"""
    <tr data-extra-row class="text-sm transition-colors hover:bg-(--qb-row-hover)">
      <td colspan={@columns} class="h-8 border-b border-base-300 p-0">
        <.link
          id={@id}
          patch={@patch}
          class="flex h-8 w-full items-center gap-1.5 px-3 text-base-content/50 transition-colors hover:text-base-content"
        >
          <.icon name="hero-plus" class="size-3.5" /> {@label}
        </.link>
      </td>
    </tr>
    """
  end

  @doc """
  The highlighted placeholder row for a record that is being created in the
  side panel. It sits right above `table_add_row/1`, where the click happened.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :columns, :integer, required: true, doc: "how many columns the table has"
  attr :serial, :boolean, default: true, doc: "whether the first column is the S.No"

  def table_draft_row(assigns) do
    assigns = assign(assigns, :rest, assigns.columns - if(assigns.serial, do: 2, else: 1))

    ~H"""
    <tr id={@id} class={[table_row_class(), "bg-primary/5"]}>
      <td :if={@serial} class="text-center text-primary">
        <.icon name="hero-plus" class="size-3.5" />
      </td>
      <td class="outline-1 -outline-offset-1 outline-primary/50">
        <span class="block truncate font-medium text-base-content/40">{@label}</span>
      </td>
      <td :for={_ <- 1..@rest//1}></td>
    </tr>
    """
  end

  @doc """
  A row's "more actions" menu (the ⋮ button). The menu is placed against the
  window rather than the row, so the table's scroll box and the card's rounded
  corners can't cut it off. It opens below the button, or above it when there
  isn't room below, and closes when the page scrolls.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true, doc: "the button's accessible name"
  attr :class, :any, default: "w-52", doc: "for the menu, usually its width"
  slot :inner_block, required: true, doc: "the `<li>` items"

  def row_menu(assigns) do
    ~H"""
    <div id={@id} class="dropdown dropdown-end" phx-hook=".FloatingMenu">
      <div tabindex="0" role="button" class={row_action_class()} aria-label={@label}>
        <.icon name="hero-ellipsis-vertical" class="size-4" />
      </div>

      <ul
        tabindex="0"
        class={[
          "dropdown-content menu z-50 rounded-box border border-base-300 bg-base-100 p-1.5 text-sm shadow-lg",
          @class
        ]}
      >
        {render_slot(@inner_block)}
      </ul>
    </div>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".FloatingMenu">
      // daisyUI opens the menu on focus; this only decides where it goes.
      export default {
        mounted() {
          this.trigger = this.el.querySelector("[role=button]")
          this.menu = this.el.querySelector(".dropdown-content")
          this.onFocus = () => this.place()
          this.onAway = () => {
            if (this.el.contains(document.activeElement)) document.activeElement.blur()
          }
          this.el.addEventListener("focusin", this.onFocus)
          // Capture, so scrolling the table's own box closes it too.
          window.addEventListener("scroll", this.onAway, true)
          window.addEventListener("resize", this.onAway)
        },
        updated() {
          if (this.el.contains(document.activeElement)) this.place()
        },
        destroyed() {
          window.removeEventListener("scroll", this.onAway, true)
          window.removeEventListener("resize", this.onAway)
        },
        place() {
          const gap = 4, edge = 8
          const button = this.trigger.getBoundingClientRect()
          const s = this.menu.style
          s.position = "fixed"
          s.margin = "0"
          s.right = "auto"
          s.bottom = "auto"
          const width = this.menu.offsetWidth, height = this.menu.offsetHeight
          const below = button.bottom + gap
          const above = button.top - gap - height
          const fitsBelow = below + height <= window.innerHeight - edge
          s.top = `${fitsBelow || above < edge ? below : above}px`
          s.left = `${Math.max(edge, Math.min(button.right - width, window.innerWidth - width - edge))}px`
        }
      }
    </script>
    """
  end

  @doc """
  The bar between the page title and a list, as in Twenty: the view's name and
  record count on the left; search, filters and an Options menu on the right.
  """
  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :icon, :string, default: "hero-list-bullet"
  attr :count, :any, default: nil, doc: "shown as `· N` when given"
  slot :inner_block, doc: "the controls on the right"

  def view_bar(assigns) do
    ~H"""
    <div
      id={@id}
      class="mb-2 flex flex-wrap items-center justify-between gap-2 border-b border-base-300 pb-1.5"
    >
      <div class="flex min-w-0 items-center gap-1.5 text-sm">
        <.icon name={@icon} class="size-4 shrink-0 text-base-content/60" />
        <span class="truncate font-medium">{@name}</span>
        <span :if={@count != nil} class="text-base-content/45 tabular-nums">· {@count}</span>
      </div>

      <div class="flex flex-wrap items-center gap-1">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  @doc "A compact search field for a `view_bar`; keeps the caller's form id and event."
  attr :id, :string, required: true
  attr :value, :string, default: ""
  attr :placeholder, :string, default: "Search..."
  attr :event, :string, default: "search"
  attr :name, :string, default: "q"
  attr :class, :any, default: "w-44 sm:w-52"

  def view_search(assigns) do
    assigns = assign(assigns, :filter_input_class, @filter_input_class)

    ~H"""
    <form id={@id} phx-change={@event} phx-submit={@event} class={["relative", @class]}>
      <.icon
        name="hero-magnifying-glass"
        class="pointer-events-none absolute left-2 top-1/2 size-3.5 -translate-y-1/2 text-base-content/45"
      />
      <input
        type="text"
        name={@name}
        value={@value}
        phx-debounce="300"
        placeholder={@placeholder}
        aria-label={@placeholder}
        class={@filter_input_class}
      />
    </form>
    """
  end

  @doc """
  Twenty's Options menu: a borderless button opening a small menu. Each
  `:item` slot is one `<li>`; put a link or button inside it.
  """
  attr :id, :string, required: true
  attr :label, :string, default: "Options"
  attr :icon, :string, default: "hero-adjustments-horizontal"
  slot :item

  def options_menu(assigns) do
    assigns = assign(assigns, :filter_button_class, @filter_button_class)

    ~H"""
    <div id={@id} class="dropdown dropdown-end">
      <div tabindex="0" role="button" class={@filter_button_class}>
        <.icon name={@icon} class="size-3.5" /> {@label}
      </div>
      <ul
        tabindex="0"
        class="dropdown-content menu z-20 mt-1 w-52 rounded-box border border-base-300 bg-base-100 p-1 text-sm shadow-lg"
      >
        <li :for={item <- @item}>{render_slot(item)}</li>
      </ul>
    </div>
    """
  end

  @doc """
  A table cell edited in place, as in Twenty: the value shows as text, and a
  click opens a small form over the cell. Enter or leaving the form saves;
  Escape cancels.

  Clicking sends `"edit_cell"` with `id` and `field`. The open form (`form`
  given) submits `"save_cell"` with `record_id`, `field` and the inputs under
  the form's name (`record_id`, since an input named `id` would shadow the
  form's own), and Escape sends `"cancel_cell"`. The LiveView decides what may
  be edited: it re-reads the record and allowlists the field on every event.

  The `editor` slot gets the form and draws the inputs, several for a
  compound value such as an address. `other_errors` are messages for fields
  the popover does not show.
  """
  attr :id, :string, required: true
  attr :record_id, :any, required: true
  attr :field, :string, required: true
  attr :label, :string, required: true, doc: "for the button, e.g. \"Edit email\""
  attr :editable, :boolean, default: true
  attr :form, :any, default: nil, doc: "the open form, or nil while closed"
  attr :other_errors, :list, default: []
  attr :width, :string, default: "w-72"
  attr :class, :any, default: nil
  slot :inner_block, required: true, doc: "the value as shown"
  slot :editor, doc: "the inputs, given the form"

  def inline_cell(assigns) do
    ~H"""
    <div id={@id} class={["min-w-0", @class]}>
      <button
        :if={@editable}
        type="button"
        id={"#{@id}-open"}
        phx-click="edit_cell"
        phx-value-id={@record_id}
        phx-value-field={@field}
        aria-label={@label}
        aria-expanded={to_string(@form != nil)}
        class={[
          "-mx-1.5 flex h-6 w-[calc(100%+0.75rem)] min-w-0 cursor-text items-center rounded-field",
          "px-1.5 text-left transition-colors hover:bg-base-200",
          @form && "bg-base-200 outline-1 outline-primary/60"
        ]}
      >
        <span class="min-w-0 truncate">{render_slot(@inner_block)}</span>
      </button>
      <span :if={!@editable} class="block min-w-0 truncate">{render_slot(@inner_block)}</span>

      <%!-- Fixed, placed over the cell by the hook: the table's card clips overflow. --%>
      <.form
        :if={@form}
        for={@form}
        id={"#{@id}-form"}
        phx-submit="save_cell"
        phx-hook=".InlineCell"
        novalidate
        class={[
          "fixed z-40 space-y-2 whitespace-normal rounded-box border border-base-300 bg-base-100",
          "p-2 font-normal text-base-content shadow-lg",
          @width
        ]}
      >
        <input type="hidden" name="record_id" value={@record_id} />
        <input type="hidden" name="field" value={@field} />

        {render_slot(@editor, @form)}

        <p :for={message <- @other_errors} class="text-2xs text-error">{message}</p>

        <div class="flex items-center justify-between gap-2 pt-0.5">
          <span class="text-2xs text-base-content/45">Enter to save · Esc to cancel</span>
          <button
            type="submit"
            id={"#{@id}-save"}
            class="inline-flex h-6 items-center rounded-field bg-primary px-2 text-xs font-medium text-primary-content hover:bg-primary/90"
          >
            Save
          </button>
        </div>
      </.form>
    </div>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".InlineCell">
      // Opens focused on the first input. Leaving the form (focus moving
      // outside it) saves, as Enter does; Escape cancels.
      export default {
        mounted() {
          this.place()
          const first = this.el.querySelector("input:not([type=hidden]), select, textarea")
          if (first) {
            first.focus()
            if (first.select) first.select()
          }

          this.el.addEventListener("keydown", e => {
            if (e.key !== "Escape") return
            e.preventDefault()
            e.stopPropagation()
            this.closing = true
            this.pushEvent("cancel_cell", {})
          })

          this.el.addEventListener("focusout", e => {
            if (this.closing || this.el.contains(e.relatedTarget)) return
            this.closing = true
            this.el.requestSubmit()
          })

          this.el.addEventListener("submit", () => { this.closing = true })

          this.onMove = () => this.place()
          window.addEventListener("resize", this.onMove)
          window.addEventListener("scroll", this.onMove, true)
        },

        // Still open after a save: it was refused, so keep editing.
        updated() {
          this.closing = false
          this.place()
        },

        destroyed() {
          window.removeEventListener("resize", this.onMove)
          window.removeEventListener("scroll", this.onMove, true)
        },

        // Over the cell, flipped up near the bottom and kept on screen.
        place() {
          const cell = this.el.parentElement.getBoundingClientRect()
          const height = this.el.offsetHeight
          const width = this.el.offsetWidth
          const top =
            cell.top + height > window.innerHeight - 8
              ? Math.max(8, cell.bottom - height)
              : cell.top
          const left = Math.max(8, Math.min(cell.left - 6, window.innerWidth - width - 8))
          this.el.style.top = `${top}px`
          this.el.style.left = `${left}px`
        }
      }
    </script>
    """
  end

  @doc """
  For an `inline_cell/1` whose save was refused: messages for the errors on
  fields its popover does not show (`fields`, as strings), naming `record`
  ("client") as the place to fix them.
  """
  def other_cell_errors(%Ecto.Changeset{} = changeset, fields, record) do
    others =
      changeset.errors
      |> Enum.reject(fn {key, _error} -> to_string(key) in fields end)
      |> Enum.map(fn {key, error} ->
        "#{Phoenix.Naming.humanize(key)} #{QuantumBillingWeb.CoreComponents.translate_error(error)}."
      end)
      |> Enum.uniq()

    shown? = Enum.any?(changeset.errors, fn {key, _error} -> to_string(key) in fields end)

    cond do
      others != [] -> others ++ ["Open the #{record} to fix this."]
      shown? or changeset.valid? -> []
      true -> ["Something else on this #{record} needs fixing. Open it to see what."]
    end
  end

  @page_button_class "inline-flex size-6 items-center justify-center rounded-field border " <>
                       "border-base-300 bg-base-100 text-sm text-base-content/60 " <>
                       "transition-colors hover:bg-base-200 hover:text-base-content " <>
                       "disabled:opacity-40 disabled:pointer-events-none"

  @doc """
  The pager: previous, current page, next.

  With `fit_rows`, it measures how many rows fit on screen and sends a
  `"fit_rows"` event (see `fit_rows_per_page/1`).
  """
  attr :current_page, :integer, required: true
  attr :has_next, :boolean, required: true

  attr :total_pages, :integer,
    default: nil,
    doc: "only where the list is counted anyway; the label says \"of N\" with it"

  attr :fit_rows, :boolean, default: false
  attr :id, :string, default: "pagination"

  def pagination(assigns) do
    assigns = assign(assigns, :page_button_class, @page_button_class)

    ~H"""
    <div class="flex items-center gap-1.5">
      <%!-- Static so the colocated ".FitRows" name resolves. --%>
      <span :if={@fit_rows} id={@id} phx-hook=".FitRows" hidden></span>
      <button
        type="button"
        aria-label="Previous page"
        class={@page_button_class}
        disabled={@current_page == 1}
        phx-click="paginate"
        phx-value-page={@current_page - 1}
      >
        <.icon name="hero-chevron-left" class="size-4" />
      </button>

      <span
        aria-current="page"
        aria-label={
          if(@total_pages,
            do: "Page #{@current_page} of #{@total_pages}",
            else: "Page #{@current_page}"
          )
        }
        class={[
          "inline-flex h-6 min-w-6 shrink-0 items-center justify-center rounded-field px-1",
          "bg-base-200 text-xs font-medium text-base-content tabular-nums"
        ]}
      >
        {@current_page}
      </span>

      <button
        type="button"
        aria-label="Next page"
        class={@page_button_class}
        disabled={not @has_next}
        phx-click="paginate"
        phx-value-page={@current_page + 1}
      >
        <.icon name="hero-chevron-right" class="size-4" />
      </button>
    </div>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".FitRows">
      // Measured against <main>, not the card: the card grows with its rows, so
      // measuring it would feed each answer back into the next one.
      export default {
        mounted() {
          this.onResize = () => {
            clearTimeout(this.timer)
            this.timer = setTimeout(() => this.fit(), 150)
          }
          window.addEventListener("resize", this.onResize)
          this.fit()
        },

        updated() {
          this.fit()
        },

        destroyed() {
          clearTimeout(this.timer)
          window.removeEventListener("resize", this.onResize)
        },

        fit() {
          // this.el sits in the pager; the pager's parent is the footer row.
          const footer = this.el.parentElement.parentElement
          const main = this.el.closest("main")
          let card = footer
          while (card && !card.querySelector("tbody")) card = card.parentElement
          const tbody = card && card.querySelector("tbody")
          const row = card && card.querySelector("tbody tr")
          if (!main || !row || row.offsetHeight === 0) return
          // Rows that aren't entries, like + Add New, take a row's room too.
          const extra = card.querySelectorAll("tr[data-extra-row]").length

          const px = (el, prop) => parseFloat(getComputedStyle(el)[prop]) || 0
          const top =
            tbody.getBoundingClientRect().top - main.getBoundingClientRect().top + main.scrollTop
          const available =
            main.clientHeight - top -
            px(main, "paddingBottom") -
            footer.offsetHeight -
            px(card, "paddingBottom") -
            px(card, "borderBottomWidth")

          const fit = Math.floor(available / row.offsetHeight) - extra
          const rows = Math.min(Math.max(fit, 5), 100)
          if (rows !== this.sent) {
            this.sent = rows
            this.pushEvent("fit_rows", {rows})
          }
        }
      }
    </script>
    """
  end

  @doc "The row count from a `fit_rows` pager, clamped to 5..100; bad input is refused."
  def fit_rows_per_page(rows) when is_integer(rows), do: {:ok, rows |> max(5) |> min(100)}

  def fit_rows_per_page(rows) when is_binary(rows) do
    case Integer.parse(rows) do
      {rows, ""} -> fit_rows_per_page(rows)
      _not_a_number -> :error
    end
  end

  def fit_rows_per_page(_rows), do: :error
end
