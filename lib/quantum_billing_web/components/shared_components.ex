defmodule QuantumBillingWeb.SharedComponents do
  @moduledoc "UI pieces shared across features: pills, cards, form fields, tables and pagination."
  use Phoenix.Component

  import QuantumBillingWeb.CoreComponents, only: [icon: 1, input: 1]

  @action_button_class "inline-flex h-9 items-center gap-2 rounded-field bg-primary px-3.5 " <>
                         "text-sm font-medium text-primary-content transition-colors " <>
                         "hover:bg-primary/90"

  @secondary_button_class "inline-flex h-9 items-center gap-2 rounded-field border " <>
                            "border-base-300 bg-base-100 px-3 text-sm text-base-content/60 " <>
                            "transition-colors hover:bg-base-200 hover:text-base-content"

  @filter_input_class "h-8 w-full rounded-field border border-base-300 bg-base-100 pl-8 pr-3 " <>
                        "text-xs font-medium placeholder:text-base-content/45 focus:outline-none " <>
                        "focus:border-(--qb-field-focus)"

  @filter_button_class "inline-flex h-8 items-center gap-1.5 rounded-field border " <>
                         "border-base-300 bg-base-100 px-2.5 text-xs text-base-content/60 " <>
                         "transition-colors hover:bg-base-200 hover:text-base-content"

  @row_action_class "flex size-7 items-center justify-center rounded-field text-base-content/45 " <>
                      "transition-colors hover:bg-base-200 hover:text-base-content"

  @row_delete_class "flex size-7 items-center justify-center rounded-field text-base-content/45 " <>
                      "transition-colors hover:bg-error/10 hover:text-error"

  @form_control_base "w-full rounded-field border border-base-300 bg-base-100 px-3 text-sm " <>
                       "font-medium text-base-content placeholder:text-base-content/40 " <>
                       "focus:outline-none focus:border-(--qb-field-focus) " <>
                       "disabled:bg-base-200 disabled:text-base-content/60"

  @form_input_class "h-9 " <> @form_control_base
  @form_select_class "h-9 appearance-none pr-8 " <> @form_control_base
  # Long text reads at 15px with relaxed leading; swapped in so it doesn't fight `text-sm`.
  @form_textarea_class "min-h-24 py-2 " <>
                         String.replace(
                           @form_control_base,
                           " text-sm ",
                           " text-lg leading-relaxed "
                         )
  @form_error_class "border-error focus:border-error"

  @micro_label_class "text-2xs font-medium uppercase tracking-wider text-base-content/45"

  @avatar_class "flex size-7 items-center justify-center rounded-full text-2xs font-semibold"

  # Outranks daisyUI's .table padding.
  @table_head_class "border-b border-base-300 bg-(--qb-head-bg) text-2xs font-semibold " <>
                      "uppercase tracking-wider text-(--qb-faint) [&>th]:py-2.5"

  @table_row_class "border-b border-base-300 text-sm last:border-0 transition-colors " <>
                     "hover:bg-(--qb-row-hover) [&>td]:py-3"

  @doc "The solid, near-black call-to-action button used in page headers."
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

  @doc "A text/date/number input on an app form; same 36px footprint as the toolbar controls."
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

  @doc "A body `<tr>`: hairline separator, body type, hover tint."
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
    <div class={["flex flex-col items-center px-6 py-8 text-center", @class]}>
      <span class="mb-3 flex size-10 items-center justify-center rounded-full bg-base-200 text-base-content/45">
        <.icon name={@icon} class="size-4.5" />
      </span>

      <p class="text-sm font-medium">{@title}</p>

      <p :if={@description} class="mt-1 max-w-sm text-sm text-base-content/60">{@description}</p>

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

  def sortable_th(assigns) do
    ~H"""
    <button
      type="button"
      class="inline-flex items-center uppercase hover:text-base-content"
      phx-click="sort"
      phx-value-field={@field}
    >
      {@label}
    </button>
    """
  end

  @page_button_class "inline-flex size-8 items-center justify-center rounded-full border " <>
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
          "inline-flex size-7 shrink-0 items-center justify-center rounded-full",
          "border border-base-content/70 text-xs font-medium text-base-content"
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
          const row = tbody && tbody.querySelector("tr")
          if (!main || !row || row.offsetHeight === 0) return

          const px = (el, prop) => parseFloat(getComputedStyle(el)[prop]) || 0
          const top =
            tbody.getBoundingClientRect().top - main.getBoundingClientRect().top + main.scrollTop
          const available =
            main.clientHeight - top -
            px(main, "paddingBottom") -
            footer.offsetHeight -
            px(card, "paddingBottom") -
            px(card, "borderBottomWidth")

          const rows = Math.min(Math.max(Math.floor(available / row.offsetHeight), 5), 100)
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
