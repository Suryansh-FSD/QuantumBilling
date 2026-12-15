defmodule QuantumBillingWeb.InvoiceTemplateComponents do
  @moduledoc """
  The design pad's palette, canvas cards and inspector, and the Settings template list.

  Canvas and list cards wrap `InvoiceDoc.Renderer`, so they show the same markup that prints.
  """
  use Phoenix.Component
  use QuantumBillingWeb, :verified_routes

  import QuantumBillingWeb.CoreComponents, only: [icon: 1]

  import QuantumBillingWeb.SharedComponents,
    only: [card: 1, action_button_class: 0, secondary_button_class: 0, row_action_class: 0]

  alias QuantumBillingWeb.InvoiceDoc.Catalog
  alias QuantumBillingWeb.InvoiceDoc.Renderer
  alias QuantumBillingWeb.InvoiceDoc.Typefaces

  @palette [
    {:logo, "Logo", "hero-photo"},
    {:heading, "Heading", "hero-bookmark"},
    {:company, "Your Details", "hero-building-office"},
    {:client, "Bill To", "hero-user"},
    {:invoice_meta, "Invoice Details", "hero-identification"},
    {:divider, "Divider", "hero-minus"},
    {:items, "Item Table", "hero-table-cells"},
    {:totals, "Totals", "hero-calculator"},
    {:amount_in_words, "Amount in Words", "hero-language"},
    {:remarks, "Remarks", "hero-chat-bubble-left"},
    {:terms, "Terms", "hero-document-text"},
    {:signature, "Signature", "hero-pencil"},
    {:footer, "Footer", "hero-bars-3-bottom-left"},
    {:payment, "Payment Details", "hero-qr-code"},
    {:custom_fields, "Custom Fields", "hero-squares-plus"},
    {:custom_text, "Custom Text", "hero-chat-bubble-bottom-center-text"},
    {:image, "Image or Stamp", "hero-photo"},
    {:spacer, "Spacer", "hero-arrows-up-down"}
  ]

  @doc "The user-facing name of a block type."
  def label_for(type) do
    Enum.find_value(@palette, to_string(type), fn {t, label, _icon} ->
      if t == type, do: label
    end)
  end

  @doc "The icon for a block type."
  def icon_for(type) do
    Enum.find_value(@palette, "hero-square-2-stack", fn {t, _label, icon} ->
      if t == type, do: icon
    end)
  end

  @doc "The blocks that can still be added. Most blocks are singletons, so the palette shrinks."
  attr :doc, :map, required: true

  def block_palette(assigns) do
    assigns = assign(assigns, :available, available(assigns.doc))

    ~H"""
    <div class="space-y-1">
      <p class="px-1 pb-1 text-2xs font-medium uppercase tracking-wider text-base-content/45">
        Add a block
      </p>

      <button
        :for={{type, label, icon} <- @available}
        type="button"
        phx-click="add_block"
        phx-value-type={type}
        class="flex w-full items-center gap-2 rounded-field px-2 py-1.5 text-left text-sm text-base-content/70 transition-colors hover:bg-base-200 hover:text-base-content"
      >
        <.icon name={icon} class="size-4 shrink-0 text-base-content/45" />
        <span class="truncate">{label}</span>
      </button>

      <p :if={@available == []} class="px-1 py-2 text-xs text-base-content/45">
        Every block is already on the page.
      </p>
    </div>
    """
  end

  defp available(doc) do
    Enum.reject(@palette, fn {type, _label, _icon} ->
      Catalog.singleton?(type) and QuantumBillingWeb.InvoiceDoc.Document.has_type?(doc, type)
    end)
  end

  @doc "One block on the canvas in a selectable card. Move buttons work from the keyboard."
  attr :block, :map, required: true
  attr :doc, :map, required: true
  attr :invoice, :map, required: true
  attr :logo, :string, default: nil
  attr :accent, :string, required: true
  attr :extras, :map, default: %{payment: nil, images: %{}}
  attr :selected, :boolean, default: false
  attr :first, :boolean, default: false
  attr :last, :boolean, default: false

  def canvas_block(assigns) do
    ~H"""
    <div
      id={"block-#{@block.id}"}
      data-block-id={@block.id}
      draggable="true"
      phx-click="select_block"
      phx-value-id={@block.id}
      class={[
        "group relative cursor-pointer rounded-field border px-3 py-2 transition-colors",
        @selected && "border-base-content/30 bg-base-200/40 ring-2 ring-base-content/10",
        !@selected && "border-transparent hover:border-base-300 hover:bg-base-200/30"
      ]}
    >
      <div class="pointer-events-none absolute -top-2 left-2 z-10 hidden items-center gap-1 rounded-field border border-base-300 bg-base-100 px-1.5 py-0.5 text-2xs text-base-content/60 shadow-sm group-hover:flex">
        <.icon name={icon_for(@block.type)} class="size-3" /> {label_for(@block.type)}
      </div>

      <div class="absolute -top-2 right-2 z-10 hidden items-center gap-0.5 rounded-field border border-base-300 bg-base-100 px-0.5 py-0.5 shadow-sm group-hover:flex">
        <span
          class="flex size-6 cursor-grab items-center justify-center text-base-content/45"
          title="Drag to reorder"
        >
          <.icon name="hero-bars-2" class="size-3.5" />
        </span>

        <button
          type="button"
          phx-click="move_block"
          phx-value-id={@block.id}
          phx-value-dir="up"
          disabled={@first}
          class={[row_action_class(), "disabled:opacity-30"]}
          title="Move up"
        >
          <.icon name="hero-arrow-up" class="size-3.5" />
        </button>

        <button
          type="button"
          phx-click="move_block"
          phx-value-id={@block.id}
          phx-value-dir="down"
          disabled={@last}
          class={[row_action_class(), "disabled:opacity-30"]}
          title="Move down"
        >
          <.icon name="hero-arrow-down" class="size-3.5" />
        </button>

        <button
          type="button"
          phx-click="remove_block"
          phx-value-id={@block.id}
          class={[row_action_class(), "hover:text-red-600 dark:hover:text-red-400"]}
          title="Remove"
        >
          <.icon name="hero-x-mark" class="size-3.5" />
        </button>
      </div>

      <div class="pointer-events-none">
        <Renderer.document
          doc={@doc}
          invoice={@invoice}
          accent={@accent}
          logo={@logo}
          extras={@extras}
          only={@block.id}
        />
      </div>
    </div>
    """
  end

  @doc "The options panel for whichever block is selected."
  attr :block, :map, default: nil
  attr :page, :map, required: true
  attr :uploads, :map, default: nil
  attr :extras, :map, default: %{payment: nil, images: %{}}

  def inspector(assigns) do
    ~H"""
    <div :if={is_nil(@block)} class="px-1 py-4 text-center">
      <.icon name="hero-cursor-arrow-rays" class="size-5 text-base-content/30" />
      <p class="mt-2 text-xs text-base-content/45">Select a block to change its options.</p>
    </div>

    <div :if={@block} class="space-y-4">
      <div class="flex items-center gap-2 border-b border-base-300 pb-2">
        <.icon name={icon_for(@block.type)} class="size-4 text-base-content/45" />
        <p class="text-sm font-medium">{label_for(@block.type)}</p>
      </div>

      <form id={"block-form-#{@block.id}"} phx-change="update_block" class="space-y-3">
        <%!-- _id, not id: an input named id overrides the form's DOM id. --%>
        <input type="hidden" name="_id" value={@block.id} />
        <.option
          :for={{xml, key, kind, _default} <- editable_attrs(@block.type)}
          name={xml}
          label={option_label(xml)}
          kind={kind}
          value={Map.get(@block.opts, key)}
        />
        <label :if={@block.type in Catalog.text_types()} class="block">
          <span class="mb-1 block text-xs text-base-content/60">Text</span> <textarea
            name="text"
            rows={if @block.type == :custom_text, do: "5", else: "2"}
            class="w-full rounded-field border border-base-300 bg-base-100 px-2 py-1.5 text-sm focus:outline-none focus:border-(--qb-field-focus)"
          >{@block.text}</textarea>
        </label>
      </form>
      <.image_picker :if={@block.type == :image and @uploads} block={@block} uploads={@uploads} />
      <p :if={@block.type == :payment} id="payment-block-hint" class="text-2xs text-base-content/50">
        The UPI ID comes from Settings › Integrations and the bank lines from
        Settings › Invoice › Payment details. The QR carries each invoice's amount.
      </p>
      <.children_editor :if={Catalog.child_element(@block.type)} block={@block} />
    </div>
    """
  end

  # An upload's path is set by the server, so it never shows as a text field.
  defp editable_attrs(type) do
    Enum.reject(Catalog.attrs(type), fn {_xml, _key, kind, _default} -> kind == :upload end)
  end

  attr :block, :map, required: true
  attr :uploads, :map, required: true

  defp image_picker(assigns) do
    ~H"""
    <form
      id="image-upload-form"
      phx-change="validate_upload"
      class="space-y-2 border-t border-base-300 pt-3"
    >
      <p class="text-2xs font-medium uppercase tracking-wider text-base-content/45">Image</p>
      <div class="flex items-center gap-2">
        <label class={[secondary_button_class(), "cursor-pointer"]}>
          <.icon name="hero-arrow-up-tray" class="size-4" />
          {if @block.opts.path == "", do: "Upload", else: "Replace"}
          <.live_file_input upload={@uploads.image} class="hidden" />
        </label>
        <button
          :if={@block.opts.path != ""}
          type="button"
          id="remove-image"
          phx-click="remove_image"
          class="text-xs text-base-content/50 hover:text-red-600 dark:hover:text-red-400"
        >
          Remove
        </button>
      </div>
      <p class="text-2xs text-base-content/45">
        PNG, JPEG or WebP up to 2MB — a seal, stamp or signature.
      </p>
      <.upload_progress upload={@uploads.image} />
    </form>
    """
  end

  attr :upload, :map, required: true

  defp upload_progress(assigns) do
    ~H"""
    <div :for={entry <- @upload.entries} class="flex items-center gap-2 text-2xs text-base-content/60">
      <span class="truncate">{entry.client_name}</span>
      <div class="h-1 flex-1 overflow-hidden rounded-full bg-base-200">
        <div class="h-full bg-base-content/50 transition-all" style={"width: #{entry.progress}%"}>
        </div>
      </div>
    </div>
    """
  end

  @borders [{"none", "None"}, {"hairline", "Hairline frame"}, {"band", "Accent band"}]
  @watermarks [{"none", "None"}, {"status", "Invoice status"}, {"custom", "Custom text"}]
  @fits [{"page", "Whole page"}, {"top", "Top strip"}, {"contain", "Fit inside"}]
  @opacities [{"100", "Full"}, {"60", "Faded"}, {"30", "Light"}]
  @spaces [{"0mm", "None"}, {"20mm", "20 mm"}, {"35mm", "35 mm"}, {"50mm", "50 mm"}]

  @doc """
  The whole-sheet options: logo, frame, watermark and letterhead.

  The background is set by upload only. `logo` is the company logo's inline `src`.
  """
  attr :page, :map, required: true
  attr :uploads, :map, required: true
  attr :extras, :map, default: %{payment: nil, images: %{}}
  attr :upload_error, :string, default: nil
  attr :logo, :string, default: nil
  attr :logo_error, :string, default: nil

  def page_panel(assigns) do
    assigns =
      assign(assigns,
        borders: @borders,
        watermarks: @watermarks,
        fits: @fits,
        opacities: @opacities,
        spaces: @spaces,
        background_src: Map.get(assigns.extras.images || %{}, assigns.page.background)
      )

    ~H"""
    <div id="page-panel" class="mt-4 space-y-3 border-t border-base-300 pt-3">
      <div class="flex items-center gap-2">
        <.icon name="hero-document" class="size-4 text-base-content/45" />
        <p class="text-sm font-medium">Page</p>
      </div>

      <form id="logo-upload-form" phx-change="validate_logo" class="space-y-2">
        <p class="text-xs text-base-content/60">Logo</p>
        <div class="flex items-center gap-2">
          <span
            id="current-logo"
            class="flex h-12 w-20 shrink-0 items-center justify-center overflow-hidden rounded-field border border-base-300 bg-base-100 p-1"
          >
            <img
              :if={@logo}
              src={@logo}
              alt="Company logo"
              class="max-h-10 max-w-full object-contain"
            />
            <.icon :if={!@logo} name="hero-photo" class="size-5 text-base-content/25" />
          </span>
          <label class={[secondary_button_class(), "cursor-pointer"]}>
            <.icon name="hero-arrow-up-tray" class="size-4" />
            {if @logo, do: "Replace", else: "Upload logo"}
            <.live_file_input upload={@uploads.logo} class="hidden" />
          </label>
          <button
            :if={@logo}
            type="button"
            id="remove-logo"
            phx-click="remove_logo"
            data-confirm="Remove the company logo? Every design uses it."
            class="text-xs text-base-content/50 transition-colors hover:text-red-600 dark:hover:text-red-400"
          >
            Remove
          </button>
        </div>
        <p class="text-2xs text-base-content/45">
          Shown by the Logo block in every design. PNG, JPEG, GIF or WebP, up to 2MB.
        </p>
        <.upload_progress upload={@uploads.logo} />
        <p :if={@logo_error} id="logo-error" class="flex items-center gap-1 text-2xs text-error">
          <.icon name="hero-exclamation-circle" class="size-3.5 shrink-0" />{@logo_error}
        </p>
      </form>

      <form id="page-options-form" phx-change="update_page" class="space-y-3">
        <.page_select name="border" label="Frame" value={@page.border} options={@borders} />
        <.page_select
          name="watermark"
          label="Watermark"
          value={@page.watermark}
          options={@watermarks}
        />
        <label :if={@page.watermark == "custom"} class="block">
          <span class="mb-1 block text-xs text-base-content/60">Watermark text</span>
          <input
            type="text"
            name="page[watermark-text]"
            value={@page.watermark_text}
            maxlength="40"
            placeholder="e.g. COPY"
            class="w-full rounded-field border border-base-300 bg-base-100 px-2 py-1.5 text-sm focus:outline-none focus:border-(--qb-field-focus)"
          />
        </label>
        <div class="grid grid-cols-2 gap-2">
          <.page_select
            name="space-top"
            label="Space above"
            value={@page.space_top}
            options={@spaces}
          />
          <.page_select
            name="space-bottom"
            label="Space below"
            value={@page.space_bottom}
            options={@spaces}
          />
        </div>
        <.page_select
          :if={@page.background != ""}
          name="background-fit"
          label="Letterhead fit"
          value={@page.background_fit}
          options={@fits}
        />
        <.page_select
          :if={@page.background != ""}
          name="background-opacity"
          label="Letterhead strength"
          value={@page.background_opacity}
          options={@opacities}
        />
      </form>

      <form id="background-upload-form" phx-change="validate_upload" class="space-y-2">
        <p class="text-xs text-base-content/60">Letterhead or background</p>
        <div
          :if={@background_src}
          class="overflow-hidden rounded-field border border-base-300 bg-base-200/40"
        >
          <img
            id="current-letterhead"
            src={@background_src}
            alt="Current letterhead"
            class="max-h-28 w-full object-contain"
          />
        </div>
        <button
          :if={@background_src}
          type="button"
          id="use-background-as-logo"
          phx-click="use_background_as_logo"
          class="flex items-center gap-1 text-xs text-base-content/60 transition-colors hover:text-base-content"
        >
          <.icon name="hero-arrow-uturn-up" class="size-3.5" />
          Is this your logo? Use it as the logo instead
        </button>
        <div class="flex items-center gap-2">
          <label class={[secondary_button_class(), "cursor-pointer"]}>
            <.icon name="hero-arrow-up-tray" class="size-4" />
            {if @page.background == "", do: "Upload letterhead", else: "Replace"}
            <.live_file_input upload={@uploads.background} class="hidden" />
          </label>
          <button
            :if={@page.background != ""}
            type="button"
            id="remove-background"
            phx-click="remove_background"
            data-confirm="Remove the letterhead from this design?"
            class="text-xs text-base-content/50 hover:text-red-600 dark:hover:text-red-400"
          >
            Remove
          </button>
        </div>
        <p class="text-2xs text-base-content/45">
          Your printed letterhead or an existing invoice as a PNG or JPEG, up to 2MB.
          Use the spacing above to keep the text clear of its header and footer.
        </p>
        <.upload_progress upload={@uploads.background} />
        <p :if={@upload_error} id="upload-error" class="flex items-center gap-1 text-2xs text-error">
          <.icon name="hero-exclamation-circle" class="size-3.5 shrink-0" />{@upload_error}
        </p>
      </form>
    </div>
    """
  end

  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :options, :list, required: true

  defp page_select(assigns) do
    ~H"""
    <label class="block">
      <span class="mb-1 block text-xs text-base-content/60">{@label}</span>
      <select
        name={"page[#{@name}]"}
        class="w-full rounded-field border border-base-300 bg-base-100 px-2 py-1.5 text-sm focus:outline-none focus:border-(--qb-field-focus)"
      >
        <option :for={{value, text} <- @options} value={value} selected={value == @value}>
          {text}
        </option>
      </select>
    </label>
    """
  end

  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :kind, :any, required: true
  attr :value, :any, required: true

  defp option(%{kind: :boolean} = assigns) do
    ~H"""
    <label class="flex items-center gap-2">
      <input type="hidden" name={@name} value="false" />
      <input
        type="checkbox"
        name={@name}
        value="true"
        checked={@value == true}
        class="size-3.5 accent-base-content"
      /> <span class="text-xs text-base-content/70">{@label}</span>
    </label>
    """
  end

  defp option(%{kind: {:enum, _values}} = assigns) do
    assigns = assign(assigns, :options, elem(assigns.kind, 1))

    ~H"""
    <label class="block">
      <span class="mb-1 block text-xs text-base-content/60">{@label}</span>
      <select
        name={@name}
        class="w-full rounded-field border border-base-300 bg-base-100 px-2 py-1.5 text-sm focus:outline-none focus:border-(--qb-field-focus)"
      >
        <option :for={value <- @options} value={value} selected={value == @value}>{value}</option>
      </select>
    </label>
    """
  end

  defp option(assigns) do
    ~H"""
    <label class="block">
      <span class="mb-1 block text-xs text-base-content/60">{@label}</span>
      <input
        type={if @kind == :integer, do: "number", else: "text"}
        name={@name}
        value={@value}
        class="w-full rounded-field border border-base-300 bg-base-100 px-2 py-1.5 text-sm focus:outline-none focus:border-(--qb-field-focus)"
      />
    </label>
    """
  end

  # The layout keeps the "show-gstin" name; it shows a VAT number on VAT invoices.
  defp option_label("show-gstin"), do: "Show GSTIN / VAT No."

  defp option_label(xml) do
    xml |> String.replace("-", " ") |> String.capitalize()
  end

  # Required items render without a remove button.
  attr :block, :map, required: true

  defp children_editor(assigns) do
    assigns =
      assigns
      |> assign(:present, Enum.map(assigns.block.children, & &1.field))
      |> assign(:all, Catalog.child_fields(assigns.block.type))

    ~H"""
    <div class="space-y-1 border-t border-base-300 pt-3">
      <p class="pb-1 text-2xs font-medium uppercase tracking-wider text-base-content/45">
        {if @block.type == :items, do: "Columns", else: "Lines"}
      </p>

      <div
        :for={{field, index} <- Enum.with_index(@present)}
        class="flex items-center gap-1 rounded-field px-1 py-0.5 hover:bg-base-200/60"
      >
        <span class="flex-1 truncate text-xs">{field_label(@block, field)}</span>
        <button
          type="button"
          phx-click="move_child"
          phx-value-field={field}
          phx-value-dir="up"
          disabled={index == 0}
          class={[row_action_class(), "size-5 disabled:opacity-30"]}
        >
          <.icon name="hero-arrow-up" class="size-3" />
        </button>

        <button
          type="button"
          phx-click="move_child"
          phx-value-field={field}
          phx-value-dir="down"
          disabled={index == length(@present) - 1}
          class={[row_action_class(), "size-5 disabled:opacity-30"]}
        >
          <.icon name="hero-arrow-down" class="size-3" />
        </button>

        <span
          :if={@block.type == :items and Catalog.required_item_field?(field)}
          class="flex size-5 items-center justify-center text-base-content/25"
          title="Always shown"
        >
          <.icon name="hero-lock-closed" class="size-3" />
        </span>

        <button
          :if={!(@block.type == :items and Catalog.required_item_field?(field))}
          type="button"
          phx-click="toggle_child"
          phx-value-field={field}
          class={[row_action_class(), "size-5 hover:text-red-600 dark:hover:text-red-400"]}
        >
          <.icon name="hero-x-mark" class="size-3" />
        </button>
      </div>

      <button
        :for={field <- @all -- @present}
        type="button"
        phx-click="toggle_child"
        phx-value-field={field}
        class="flex w-full items-center gap-1.5 rounded-field px-1 py-0.5 text-left text-xs text-base-content/45 transition-colors hover:bg-base-200 hover:text-base-content"
      >
        <.icon name="hero-plus" class="size-3" /> <span class="truncate">{humanise(field)}</span>
      </button>
    </div>
    """
  end

  defp field_label(block, field) do
    case Enum.find(block.children, &(&1.field == field)) do
      %{label: label} when is_binary(label) and label != "" -> label
      _blank -> humanise(field)
    end
  end

  defp humanise(field), do: field |> String.replace("_", " ") |> String.capitalize()

  # Only values the layout parser accepts.
  @body_weights [
    {"light", "font-light", "Light text"},
    {"regular", "font-normal", "Regular text"},
    {"medium", "font-medium", "Medium text"}
  ]

  @spacings [
    {"tight", "hero-bars-4", "Tight line spacing"},
    {"normal", "hero-bars-3", "Normal line spacing"},
    {"relaxed", "hero-bars-2", "Relaxed line spacing"}
  ]

  @weights [
    {"medium", "font-medium", "Medium headings"},
    {"semibold", "font-semibold", "Semibold headings"},
    {"bold", "font-bold", "Bold headings"}
  ]

  @heading_cases [
    {"normal", "Aa", "normal-case", "Headings as typed"},
    {"upper", "AA", "tracking-wide", "Uppercase headings"},
    {"small-caps", "Aa", "[font-variant-caps:all-small-caps] tracking-wide", "Small-cap headings"}
  ]

  @cases [{"upper", "AA", "Uppercase labels"}, {"normal", "Aa", "Sentence-case labels"}]

  @trackings [
    {"tight", "AV", "Tight letter spacing"},
    {"normal", "AV", "Normal letter spacing"},
    {"wide", "A V", "Wide letter spacing"}
  ]

  @heading_scales [
    {"small", "Small headings"},
    {"normal", "Normal headings"},
    {"large", "Large headings"},
    {"xlarge", "Extra-large headings"}
  ]

  @label_sizes [
    {"small", "Small labels"},
    {"normal", "Normal labels"},
    {"large", "Large labels"}
  ]

  @block_spacings [
    {"tight", "Tight blocks"},
    {"normal", "Normal blocks"},
    {"relaxed", "Airy blocks"}
  ]

  @densities [
    {"compact", "Compact rows"},
    {"normal", "Normal rows"},
    {"relaxed", "Tall rows"}
  ]

  @table_headers [
    {"plain", "Plain header"},
    {"shaded", "Shaded header"},
    {"tinted", "Tinted header"},
    {"solid", "Solid header"}
  ]

  @heading_colors [
    {"text", "hero-swatch", "Headings in the text colour"},
    {"accent", "hero-sparkles", "Headings in the accent colour"}
  ]

  @paper_sizes ~w(A4 Letter A5 Legal)
  @margins ~w(6mm 10mm 14mm 18mm 22mm 26mm)
  @text_sizes 8..20

  @doc """
  The text tools: a toolbar over every typographic setting of one design.

  Fields are named after `InvoiceDoc.Layout.page_attrs/0`, so params go straight
  to `Layout.cast_page/2`.
  """
  attr :id, :string, default: "text-tools"
  attr :page, :map, required: true
  attr :class, :string, default: nil

  def text_tools(assigns) do
    assigns =
      assign(assigns,
        typefaces: Typefaces.groups(),
        body_weights: @body_weights,
        spacings: @spacings,
        weights: @weights,
        heading_cases: @heading_cases,
        cases: @cases,
        trackings: @trackings,
        heading_scales: @heading_scales,
        label_sizes: @label_sizes,
        block_spacings: @block_spacings,
        densities: @densities,
        table_headers: @table_headers,
        heading_colors: @heading_colors,
        paper_sizes: @paper_sizes,
        margins: @margins,
        text_sizes: @text_sizes
      )

    ~H"""
    <div class={["rounded-box border border-base-300 bg-base-200/60", @class]}>
      <form id={@id} phx-change="update_page" class="flex flex-col gap-1.5 p-1.5">
        <.tool_row label="Body">
          <.typeface_select
            id={"#{@id}-font"}
            name="page[font]"
            value={@page.font}
            groups={@typefaces}
            label="Typeface"
          />

          <label class="flex items-center">
            <span class="sr-only">Text size</span>
            <select
              id={"#{@id}-size"}
              name="page[base-font]"
              class={tool_select_class()}
              title="Text size"
            >
              <option :for={size <- @text_sizes} value={size} selected={size == @page.base_font}>
                {size} pt
              </option>
            </select>
          </label>

          <span class={tool_divider_class()} aria-hidden="true" />

          <fieldset class="flex items-center gap-0.5">
            <legend class="sr-only">Text weight</legend>
            <.tool_radio
              :for={{value, weight, label} <- @body_weights}
              name="page[body-weight]"
              value={value}
              checked={value == Map.get(@page, :body_weight, "regular")}
              glyph="A"
              glyph_class={weight}
              label={label}
            />
          </fieldset>

          <span class={tool_divider_class()} aria-hidden="true" />

          <%!-- Radios carry the chosen value and stay keyboard accessible behind the sr-only input. --%>
          <fieldset class="flex items-center gap-0.5">
            <legend class="sr-only">Line spacing</legend>
            <.tool_radio
              :for={{value, icon, label} <- @spacings}
              name="page[line-height]"
              value={value}
              checked={value == @page.line_height}
              icon={icon}
              label={label}
            />
          </fieldset>

          <span class={tool_divider_class()} aria-hidden="true" />

          <fieldset class="flex items-center gap-0.5">
            <legend class="sr-only">Letter spacing</legend>
            <.tool_radio
              :for={{value, glyph, label} <- @trackings}
              name="page[letter-spacing]"
              value={value}
              checked={value == @page.letter_spacing}
              glyph={glyph}
              glyph_class={tracking_glyph_class(value)}
              label={label}
            />
          </fieldset>

          <span class={tool_divider_class()} aria-hidden="true" />

          <%!-- Debounced: a colour drag fires on every step, and each change is a write. --%>
          <.tool_color name="page[text-color]" value={@page.text_color} glyph="A" label="Text colour" />

          <.tool_color
            name="page[muted-color]"
            value={@page.muted_color}
            glyph="A"
            glyph_class="opacity-60"
            label="Secondary text colour"
          />

          <span class={tool_divider_class()} aria-hidden="true" />

          <label class="flex items-center">
            <span class="sr-only">Figures</span>
            <select name="page[numerals]" class={tool_select_class()} title="Figures">
              <option value="proportional" selected={@page.numerals == "proportional"}>
                1234 Normal figures
              </option>
              <option value="tabular" selected={@page.numerals == "tabular"}>
                1234 Aligned figures
              </option>
            </select>
          </label>
        </.tool_row>

        <.tool_row label="Headings">
          <.typeface_select
            id={"#{@id}-heading-font"}
            name="page[heading-font]"
            value={@page.heading_font}
            groups={@typefaces}
            label="Heading typeface"
            match_label="Same as body"
          />

          <label class="flex items-center">
            <span class="sr-only">Heading size</span>
            <select name="page[heading-scale]" class={tool_select_class()} title="Heading size">
              <option
                :for={{value, label} <- @heading_scales}
                value={value}
                selected={value == @page.heading_scale}
              >
                {label}
              </option>
            </select>
          </label>

          <span class={tool_divider_class()} aria-hidden="true" />

          <fieldset class="flex items-center gap-0.5">
            <legend class="sr-only">Heading weight</legend>
            <.tool_radio
              :for={{value, weight, label} <- @weights}
              name="page[heading-weight]"
              value={value}
              checked={value == @page.heading_weight}
              glyph="A"
              glyph_class={weight}
              label={label}
            />
          </fieldset>

          <span class={tool_divider_class()} aria-hidden="true" />

          <fieldset class="flex items-center gap-0.5">
            <legend class="sr-only">Heading case</legend>
            <.tool_radio
              :for={{value, glyph, glyph_class, label} <- @heading_cases}
              name="page[heading-case]"
              value={value}
              checked={value == Map.get(@page, :heading_case, "normal")}
              glyph={glyph}
              glyph_class={glyph_class}
              label={label}
            />
          </fieldset>

          <%!-- The hidden input sends "normal" when the box is unticked; a ticked box overrides it. --%>
          <input type="hidden" name="page[heading-style]" value="normal" />
          <.tool_toggle
            id={"#{@id}-heading-italic"}
            name="page[heading-style]"
            value="italic"
            checked={Map.get(@page, :heading_style) == "italic"}
            glyph="I"
            glyph_class="italic font-serif"
            label="Italic headings"
          />

          <span class={tool_divider_class()} aria-hidden="true" />

          <fieldset class="flex items-center gap-0.5">
            <legend class="sr-only">Heading colour</legend>
            <.tool_radio
              :for={{value, icon, label} <- @heading_colors}
              name="page[heading-color]"
              value={value}
              checked={value == @page.heading_color}
              icon={icon}
              label={label}
            />
          </fieldset>
        </.tool_row>

        <.tool_row label="Labels">
          <label class="flex items-center">
            <span class="sr-only">Label size</span>
            <select name="page[label-size]" class={tool_select_class()} title="Label size">
              <option
                :for={{value, label} <- @label_sizes}
                value={value}
                selected={value == Map.get(@page, :label_size, "normal")}
              >
                {label}
              </option>
            </select>
          </label>

          <span class={tool_divider_class()} aria-hidden="true" />

          <fieldset class="flex items-center gap-0.5">
            <legend class="sr-only">Label case</legend>
            <.tool_radio
              :for={{value, glyph, label} <- @cases}
              name="page[label-case]"
              value={value}
              checked={value == @page.label_case}
              glyph={glyph}
              glyph_class="tracking-tight"
              label={label}
            />
          </fieldset>

          <.tool_color
            name="page[label-color]"
            value={@page.label_color}
            glyph="Aa"
            label="Label colour"
          />

          <span class={tool_divider_class()} aria-hidden="true" />

          <span class="pl-1 text-2xs font-medium uppercase tracking-wide text-base-content/45">
            Table
          </span>

          <label class="flex items-center">
            <span class="sr-only">Item table header</span>
            <select name="page[table-header]" class={tool_select_class()} title="Item table header">
              <option
                :for={{value, label} <- @table_headers}
                value={value}
                selected={value == Map.get(@page, :table_header, "plain")}
              >
                {label}
              </option>
            </select>
          </label>

          <label class="flex items-center">
            <span class="sr-only">Item table rows</span>
            <select name="page[table-density]" class={tool_select_class()} title="Item table rows">
              <option
                :for={{value, label} <- @densities}
                value={value}
                selected={value == @page.table_density}
              >
                {label}
              </option>
            </select>
          </label>
        </.tool_row>

        <.tool_row label="Page">
          <label class="flex items-center">
            <span class="sr-only">Paper size</span>
            <select name="page[size]" class={tool_select_class()} title="Paper size">
              <option :for={value <- @paper_sizes} value={value} selected={value == @page.size}>
                {value}
              </option>
            </select>
          </label>

          <label class="flex items-center">
            <span class="sr-only">Page margin</span>
            <select name="page[margin]" class={tool_select_class()} title="Page margin">
              <option :for={value <- @margins} value={value} selected={value == @page.margin}>
                {value} margin
              </option>
            </select>
          </label>

          <label class="flex items-center">
            <span class="sr-only">Space between blocks</span>
            <select
              name="page[paragraph-spacing]"
              class={tool_select_class()}
              title="Space between blocks"
            >
              <option
                :for={{value, label} <- @block_spacings}
                value={value}
                selected={value == @page.paragraph_spacing}
              >
                {label}
              </option>
            </select>
          </label>

          <button
            type="button"
            phx-click="reset_text"
            title="Clear formatting"
            class="ml-auto flex h-7 items-center gap-1.5 rounded-field px-2 text-xs text-base-content/60 transition-colors hover:bg-base-300/60 hover:text-base-content"
          >
            <.icon name="hero-arrow-uturn-left" class="size-3.5" /> Clear formatting
          </button>
        </.tool_row>
      </form>
    </div>
    """
  end

  # Each option is set in its own face, so the menu doubles as a specimen. The
  # closed select shows the chosen face too.
  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :string, required: true
  attr :groups, :list, required: true
  attr :label, :string, required: true
  attr :match_label, :string, default: nil

  defp typeface_select(assigns) do
    ~H"""
    <label class="flex items-center">
      <span class="sr-only">{@label}</span>
      <select
        id={@id}
        name={@name}
        class={[tool_select_class(), "max-w-36"]}
        title={@label}
        style={"font-family: #{face_stack(@groups, @value)}"}
      >
        <option :if={@match_label} value="match" selected={@value == "match"}>
          {@match_label}
        </option>
        <optgroup :for={{group, faces} <- @groups} label={group}>
          <option
            :for={{key, label, stack} <- faces}
            value={key}
            selected={key == @value}
            style={"font-family: #{stack}"}
          >
            {label}
          </option>
        </optgroup>
      </select>
    </label>
    """
  end

  # "match" and unknown keys show in the UI's own face.
  defp face_stack(groups, value) do
    Enum.find_value(groups, "inherit", fn {_group, faces} ->
      Enum.find_value(faces, fn {key, _label, stack} -> if key == value, do: stack end)
    end)
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :string, required: true
  attr :checked, :boolean, required: true
  attr :label, :string, required: true
  attr :glyph, :string, required: true
  attr :glyph_class, :string, default: nil

  defp tool_toggle(assigns) do
    ~H"""
    <label class="cursor-pointer" title={@label}>
      <input
        type="checkbox"
        id={@id}
        name={@name}
        value={@value}
        checked={@checked}
        class="peer sr-only"
      />
      <span class={[
        "flex size-7 items-center justify-center rounded-field text-xs text-base-content/55",
        "transition-colors hover:bg-base-300/60",
        "peer-checked:bg-base-100 peer-checked:text-base-content peer-checked:shadow-sm",
        "peer-focus-visible:ring-2 peer-focus-visible:ring-base-content/40"
      ]}>
        <span class={@glyph_class}>{@glyph}</span>
      </span>
      <span class="sr-only">{@label}</span>
    </label>
    """
  end

  attr :label, :string, required: true
  slot :inner_block, required: true

  defp tool_row(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center gap-1">
      <span class="w-14 shrink-0 pl-1 text-2xs font-medium uppercase tracking-wide text-base-content/45">
        {@label}
      </span>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :name, :string, required: true
  attr :value, :string, required: true
  attr :label, :string, required: true
  attr :glyph, :string, required: true
  attr :glyph_class, :string, default: nil

  defp tool_color(assigns) do
    ~H"""
    <label
      class="flex h-7 cursor-pointer items-center gap-1.5 rounded-field px-1.5 transition-colors hover:bg-base-300/60"
      title={@label}
    >
      <span class={["text-xs font-semibold text-base-content/70", @glyph_class]}>{@glyph}</span>
      <input
        type="color"
        name={@name}
        value={@value}
        phx-debounce="400"
        aria-label={@label}
        class="h-4 w-6 cursor-pointer rounded-sm border border-base-300 bg-transparent p-0"
      />
    </label>
    """
  end

  # Literal class strings so Tailwind emits them.
  defp tool_select_class do
    "h-7 cursor-pointer rounded-field border border-base-300 bg-base-100 px-1.5 text-xs " <>
      "text-base-content transition-colors hover:border-base-content/30"
  end

  defp tool_divider_class, do: "mx-0.5 h-5 w-px bg-base-300"

  defp tracking_glyph_class("tight"), do: "tracking-tighter"
  defp tracking_glyph_class("wide"), do: "tracking-widest"
  defp tracking_glyph_class(_normal), do: "tracking-normal"

  attr :name, :string, required: true
  attr :value, :string, required: true
  attr :checked, :boolean, required: true
  attr :label, :string, required: true
  attr :icon, :string, default: nil
  attr :glyph, :string, default: nil
  attr :glyph_class, :string, default: nil

  defp tool_radio(assigns) do
    ~H"""
    <label class="cursor-pointer" title={@label}>
      <input type="radio" name={@name} value={@value} checked={@checked} class="peer sr-only" />
      <span class={[
        "flex size-7 items-center justify-center rounded-field text-xs text-base-content/55",
        "transition-colors hover:bg-base-300/60",
        "peer-checked:bg-base-100 peer-checked:text-base-content peer-checked:shadow-sm",
        "peer-focus-visible:ring-2 peer-focus-visible:ring-base-content/40"
      ]}>
        <.icon :if={@icon} name={@icon} class="size-4" />
        <span :if={@glyph} class={@glyph_class}>{@glyph}</span>
      </span>
      <span class="sr-only">{@label}</span>
    </label>
    """
  end

  @doc """
  The template list on Settings › Customization: a live thumbnail per design and
  its actions. Typography is edited in the design editor, not here.
  """
  attr :templates, :list, required: true
  attr :invoice, :map, required: true
  attr :logo, :string, default: nil

  def template_list(assigns) do
    ~H"""
    <div class="grid grid-cols-1 gap-3 sm:grid-cols-2 xl:grid-cols-3">
      <.card :for={template <- @templates} padding="p-3" class="flex flex-col">
        <div class="mb-3 overflow-hidden rounded-field border border-base-300 bg-base-100">
          <Renderer.stylesheet doc={template.document} />
          <Renderer.thumbnail
            doc={template.document}
            invoice={@invoice}
            accent={template.accent}
            logo={@logo}
            scale={0.34}
          />
        </div>

        <div class="mb-2 flex items-start justify-between gap-2">
          <p class="min-w-0 flex-1 truncate text-sm font-medium">{template.name}</p>

          <span
            :if={template.is_default}
            class="shrink-0 rounded-field bg-base-200 px-1.5 py-0.5 text-2xs font-medium text-base-content/70"
          >
            Default
          </span>
        </div>

        <div class="mt-auto flex flex-wrap items-center gap-1.5">
          <.link
            navigate={~p"/invoice-templates/#{template.id}"}
            class={[action_button_class(), "h-8 px-2.5 text-xs"]}
          >
            <.icon name="hero-paint-brush" class="size-3.5" /> Design
          </.link>

          <button
            type="button"
            phx-click="duplicate_template"
            phx-value-id={template.id}
            class={[secondary_button_class(), "h-8 px-2.5 text-xs"]}
          >
            Duplicate
          </button>

          <.link
            id={"export-template-#{template.id}"}
            href={~p"/invoice-templates/#{template.id}/export"}
            download
            title="Download this design as an XML file"
            class={[secondary_button_class(), "h-8 px-2.5 text-xs"]}
          >
            <.icon name="hero-arrow-down-tray" class="size-3.5" /> Export
          </.link>

          <button
            :if={!template.is_default}
            type="button"
            phx-click="set_default_template"
            phx-value-id={template.id}
            class={[secondary_button_class(), "h-8 px-2.5 text-xs"]}
          >
            Make default
          </button>

          <button
            :if={!template.is_default}
            type="button"
            phx-click="delete_template"
            phx-value-id={template.id}
            data-confirm={"Move “#{template.name}” to the Bin? Invoices already issued with it keep the design they were issued with, and it can be restored from there."}
            class={[
              secondary_button_class(),
              "h-8 px-2.5 text-xs hover:text-red-600 dark:hover:text-red-400"
            ]}
          >
            Delete
          </button>
        </div>
      </.card>
    </div>
    """
  end
end
