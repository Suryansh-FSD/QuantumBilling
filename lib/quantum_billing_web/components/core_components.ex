defmodule QuantumBillingWeb.CoreComponents do
  @moduledoc """
  The core UI components: flash notices, buttons, form inputs, page headers
  and Heroicons, plus the `show/2` and `hide/2` JS helpers and
  `translate_error/1`. Styled with Tailwind CSS and daisyUI tokens.
  """
  use Phoenix.Component
  use Gettext, backend: QuantumBillingWeb.Gettext

  alias Phoenix.LiveView.JS

  @doc """
  Renders flash notices.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash
        id="welcome-back"
        kind={:info}
        phx-mounted={show("#welcome-back") |> JS.remove_attribute("hidden")}
        hidden
      >
        Welcome Back!
      </.flash>
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns =
      assigns
      |> assign_new(:id, fn -> "flash-#{assigns.kind}" end)
      # The plain flash string, never the rendered slot: markup breaks out of the attribute.
      |> assign(:dismiss_key, Phoenix.Flash.get(assigns.flash, assigns.kind))

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      data-msg={@dismiss_key}
      phx-hook=".FlashDismiss"
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")}
      role="alert"
      class="toast toast-top toast-end z-50"
      {@rest}
    >
      <div class={[
        "alert alert-sm w-64 sm:w-72 max-w-64 sm:max-w-72 gap-2 px-3 py-2 text-sm text-wrap",
        @kind == :info && "alert-info",
        @kind == :error && "alert-error"
      ]}>
        <.icon :if={@kind == :info} name="hero-information-circle" class="size-4 shrink-0" />
        <.icon :if={@kind == :error} name="hero-exclamation-circle" class="size-4 shrink-0" />
        <div>
          <p :if={@title} class="font-semibold">{@title}</p>

          <p>{msg}</p>
        </div>
        <div class="flex-1" />
        <button type="button" class="group self-start cursor-pointer" aria-label={gettext("close")}>
          <.icon name="hero-x-mark" class="size-4 opacity-40 group-hover:opacity-70" />
        </button>
      </div>
    </div>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".FlashDismiss">
      // Dismissing works by pushing `lv:clear-flash`, which needs a live socket.
      // A flash rendered by the static HTML can be dismissed before that socket
      // exists — the click hides it, the server never hears, and the connected
      // render puts the toast straight back. Remembering the dismissal here
      // keeps it shut until the message itself changes.
      export default {
        mounted() {
          this.el.addEventListener("click", () => {
            this.dismissed = this.el.dataset.msg
          })
        },

        updated() {
          if (this.dismissed && this.dismissed === this.el.dataset.msg) {
            this.el.style.display = "none"
          } else {
            this.dismissed = null
          }
        }
      }
    </script>
    """
  end

  @doc """
  Renders a button with navigation support.

  ## Examples

      <.button>Send!</.button>
      <.button phx-click="go" variant="primary">Send!</.button>
      <.button navigate={~p"/"}>Home</.button>
  """
  attr :rest, :global, include: ~w(href navigate patch method download name value disabled)
  attr :class, :any
  attr :variant, :string, values: ~w(primary secondary ghost)
  attr :size, :string, default: "md", values: ~w(sm md)
  slot :inner_block, required: true

  # Twenty-sized: 28px by default, 24px for toolbar buttons (`size="sm"`).
  def button(%{rest: rest} = assigns) do
    variants = %{
      "primary" => "btn-primary",
      "secondary" =>
        "border-base-300 bg-base-100 font-normal text-base-content/80 shadow-none hover:bg-base-200",
      "ghost" => "btn-ghost font-normal text-base-content/70",
      nil => "btn-primary btn-soft"
    }

    sizes = %{"sm" => "h-6 min-h-6 px-2", "md" => "h-7 min-h-7 px-2.5"}

    assigns =
      assign_new(assigns, :class, fn ->
        [
          "btn gap-1.5 text-sm font-medium",
          Map.fetch!(sizes, assigns.size),
          Map.fetch!(variants, assigns[:variant])
        ]
      end)

    if rest[:href] || rest[:navigate] || rest[:patch] do
      ~H"""
      <.link class={@class} {@rest}>
        {render_slot(@inner_block)}
      </.link>
      """
    else
      ~H"""
      <button class={@class} {@rest}>
        {render_slot(@inner_block)}
      </button>
      """
    end
  end

  @doc """
  Renders an input with label and error messages.

  A `Phoenix.HTML.FormField` may be passed as argument,
  which is used to retrieve the input name, id, and values.
  Otherwise all attributes may be passed explicitly.

  ## Types

  This function accepts all HTML input types, considering that:

    * You may also set `type="select"` to render a `<select>` tag

    * `type="checkbox"` is used exclusively to render boolean values

    * For live file uploads, see `Phoenix.Component.live_file_input/1`

  See https://developer.mozilla.org/en-US/docs/Web/HTML/Element/input
  for more information. Unsupported types, such as radio, are best
  written directly in your templates.

  ## Examples

  ```heex
  <.input field={@form[:email]} type="email" />
  <.input name="my-input" errors={["oh no!"]} />
  ```

  ## Select type

  When using `type="select"`, you must pass the `options` and optionally
  a `value` to mark which option should be preselected.

  ```heex
  <.input field={@form[:user_type]} type="select" options={["Admin": "admin", "User": "user"]} />
  ```

  For more information on what kind of data can be passed to `options` see
  [`options_for_select`](https://phoenix-html.hexdocs.pm/Phoenix.HTML.Form.html#options_for_select/2).
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any

  attr :type, :string,
    default: "text",
    values: ~w(checkbox color date datetime-local email file month number password
               search select tel text textarea time url week hidden)

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :options, :list, doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"
  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"
  attr :class, :any, default: nil, doc: "the input class to use over defaults"
  attr :error_class, :any, default: nil, doc: "the input error class to use over defaults"

  attr :rest, :global,
    include: ~w(accept autocomplete capture cols disabled form list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "hidden"} = assigns) do
    ~H"""
    <input type="hidden" id={@id} name={@name} value={@value} {@rest} />
    """
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Phoenix.HTML.Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div class="fieldset mb-2">
      <label for={@id}>
        <input
          type="hidden"
          name={@name}
          value="false"
          disabled={@rest[:disabled]}
          form={@rest[:form]}
        />
        <span class="label">
          <input
            type="checkbox"
            id={@id}
            name={@name}
            value="true"
            checked={@checked}
            class={@class || "checkbox checkbox-sm"}
            {@rest}
          />{@label}
        </span>
      </label>

      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <label for={@id}>
        <span :if={@label} class="label mb-1">{@label}</span>
        <select
          id={@id}
          name={@name}
          class={[@class || "w-full select", @errors != [] && (@error_class || "select-error")]}
          multiple={@multiple}
          {@rest}
        >
          <option :if={@prompt} value="">{@prompt}</option>
          {Phoenix.HTML.Form.options_for_select(@options, @value)}
        </select>
      </label>

      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    assigns = put_debounce(assigns)

    ~H"""
    <div class="fieldset mb-2">
      <label for={@id}>
        <span :if={@label} class="label mb-1">{@label}</span> <textarea
          id={@id}
          name={@name}
          class={[
            @class || "w-full textarea",
            @errors != [] && (@error_class || "textarea-error")
          ]}
          {@rest}
        >{Phoenix.HTML.Form.normalize_value("textarea", @value)}</textarea>
      </label>

      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  # A password field with an eye button that shows and hides what was typed,
  # entirely in the browser: the value never makes a round trip to be revealed.
  def input(%{type: "password"} = assigns) do
    assigns = put_debounce(assigns)

    ~H"""
    <div class="fieldset mb-2">
      <label for={@id}>
        <span :if={@label} class="label mb-1">{@label}</span>
      </label>

      <div class="relative">
        <input
          type="password"
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value(@type, @value)}
          class={[
            @class || "w-full input",
            "pr-10",
            @errors != [] && (@error_class || "input-error")
          ]}
          {@rest}
        />
        <button
          type="button"
          id={"#{@id}-reveal"}
          phx-click={toggle_password(@id)}
          aria-label="Show password"
          aria-controls={@id}
          aria-pressed="false"
          title="Show or hide"
          class="absolute inset-y-0 right-0 flex w-9 items-center justify-center rounded-r-field text-base-content/45 transition-colors hover:text-base-content focus-visible:text-base-content"
        >
          <.icon name="hero-eye" class="size-4" />
          <.icon name="hero-eye-slash" class="hidden size-4" />
        </button>
      </div>

      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(assigns) do
    assigns = put_debounce(assigns)

    ~H"""
    <div class="fieldset mb-2">
      <label for={@id}>
        <span :if={@label} class="label mb-1">{@label}</span>
        <input
          type={@type}
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value(@type, @value)}
          class={[
            @class || "w-full input",
            @errors != [] && (@error_class || "input-error")
          ]}
          {@rest}
        />
      </label>

      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  # Typed fields wait for a pause before sending phx-change, so a form isn't
  # re-rendered on every keystroke. An explicit phx-debounce wins; nil turns it off.
  @debounced_types ~w(text email tel url password search number textarea)

  defp put_debounce(%{type: type} = assigns) when type in @debounced_types do
    update(assigns, :rest, &Map.put_new(&1, :"phx-debounce", "300"))
  end

  defp put_debounce(assigns), do: assigns

  # Client-side only, and sticky across LiveView patches, so typing elsewhere
  # in the form does not hide the value again.
  defp toggle_password(id) do
    JS.toggle_attribute({"type", "password", "text"}, to: "##{id}")
    |> JS.toggle_attribute({"aria-pressed", "false", "true"})
    |> JS.toggle_attribute({"aria-label", "Show password", "Hide password"})
    |> JS.toggle_class("hidden", to: {:inner, "span"})
  end

  defp error(assigns) do
    ~H"""
    <p class="qb-field-error mt-1 flex items-center gap-1 text-2xs text-error">
      <.icon name="hero-exclamation-circle" class="size-3.5 shrink-0" /> {render_slot(@inner_block)}
    </p>
    """
  end

  @doc """
  The page's top bar, Twenty style: an optional icon and a small breadcrumb
  title on the left, a muted subtitle beside it on wide screens, actions on
  the right.
  """
  attr :icon, :string, default: nil, doc: "a hero icon shown before the title"
  attr :class, :any, default: nil
  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def header(assigns) do
    ~H"""
    <header class={[
      "mb-2 flex min-h-8 flex-wrap items-center justify-between gap-x-4 gap-y-1",
      @class
    ]}>
      <div class="flex min-w-0 items-center gap-2">
        <.icon :if={@icon} name={@icon} class="size-4 shrink-0 text-base-content/60" />
        <h1 class="truncate text-sm font-medium text-base-content">
          {render_slot(@inner_block)}
        </h1>

        <p :if={@subtitle != []} class="hidden truncate text-sm text-base-content/45 md:block">
          {render_slot(@subtitle)}
        </p>
      </div>

      <div :if={@actions != []} class="flex flex-none flex-wrap items-center gap-1.5">
        {render_slot(@actions)}
      </div>
    </header>
    """
  end

  @doc """
  Renders a [Heroicon](https://heroicons.com).

  Heroicons come in three styles – outline, solid, and mini.
  By default, the outline style is used, but solid and mini may
  be applied by using the `-solid` and `-mini` suffix.

  You can customize the size and colors of the icons by setting
  width, height, and background color classes.

  Icons are extracted from the `deps/heroicons` directory and bundled within
  your compiled app.css by the plugin in `assets/vendor/heroicons.js`.

  ## Examples

      <.icon name="hero-x-mark" />
      <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
  """
  attr :name, :string, required: true
  attr :class, :any, default: "size-4"

  def icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} />
    """
  end

  @doc """
  Renders a button whose action refreshes, syncs or retries something.

  Its arrow icon spins only while this button's own click is loading, and
  `aria-busy` follows the same state. Pass the button's look in `class`, plus
  the usual `phx-click`.

  ## Examples

      <.refresh_button id="refresh-webhooks" phx-click="refresh" class={secondary_button_class()}>
        Refresh
      </.refresh_button>
  """
  attr :id, :string, required: true, doc: "needed by the RefreshButton hook"
  attr :class, :any, required: true
  attr :rest, :global
  slot :inner_block, required: true

  def refresh_button(assigns) do
    ~H"""
    <button
      type="button"
      id={@id}
      class={@class}
      aria-busy="false"
      phx-hook="RefreshButton"
      {@rest}
    >
      <.icon name="hero-arrow-path" class="size-4 icon-spin-on-load" />
      {render_slot(@inner_block)}
    </button>
    """
  end

  ## JS Commands

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 300,
      transition:
        {"transition-all ease-out duration-300",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95",
         "opacity-100 translate-y-0 sm:scale-100"}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 200,
      transition:
        {"transition-all ease-in duration-200", "opacity-100 translate-y-0 sm:scale-100",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95"}
    )
  end

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    # Messages are dynamic, so translate through the backend ("errors" domain).
    if count = opts[:count] do
      Gettext.dngettext(QuantumBillingWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(QuantumBillingWeb.Gettext, "errors", msg, opts)
    end
  end
end
