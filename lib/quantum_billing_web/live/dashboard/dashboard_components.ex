defmodule QuantumBillingWeb.DashboardComponents do
  @moduledoc """
  Dashboard building blocks: stat cards, area and donut charts, date badges and summary rows.
  """
  use Phoenix.Component

  import QuantumBillingWeb.CoreComponents, only: [icon: 1]
  import QuantumBillingWeb.SharedComponents, only: [card: 1]

  @doc "Renders a stat card: icon badge, label, value and an optional trend line (`delta_text`)."
  attr :id, :string, default: nil
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :icon, :string, required: true

  attr :tone, :atom,
    default: :neutral,
    values: [:neutral, :info, :success, :warning, :danger, :accent],
    doc: "colours the icon badge; `:neutral` is the original grey"

  attr :icon_class, :string,
    default: nil,
    doc: "overrides `tone` outright, for a badge that needs its own classes"

  attr :delta_text, :string, default: nil
  attr :delta_class, :string, default: "text-success"
  attr :delta_icon, :string, default: nil

  def stat_card(assigns) do
    ~H"""
    <.card id={@id}>
      <div class={[
        "mb-2.5 flex size-7 items-center justify-center rounded-field",
        @icon_class || tone_class(@tone)
      ]}>
        <.icon name={@icon} class="size-3.5" />
      </div>

      <p class="text-xs text-base-content/60">{@label}</p>

      <p class="mt-0.5 text-2xl font-semibold tracking-tight">{@value}</p>

      <p :if={@delta_text} class={["mt-1 flex items-center gap-1 text-xs", @delta_class]}>
        <.icon :if={@delta_icon} name={@delta_icon} class="size-3" /> {@delta_text}
      </p>
    </.card>
    """
  end

  # Literal class strings so Tailwind emits them.
  defp tone_class(:info), do: "bg-blue-500/10 text-blue-600 dark:text-blue-400"
  defp tone_class(:success), do: "bg-emerald-500/10 text-emerald-600 dark:text-emerald-400"
  defp tone_class(:warning), do: "bg-amber-500/10 text-amber-600 dark:text-amber-400"
  defp tone_class(:danger), do: "bg-rose-500/10 text-rose-600 dark:text-rose-400"
  defp tone_class(:accent), do: "bg-violet-500/10 text-violet-600 dark:text-violet-400"
  defp tone_class(:neutral), do: "bg-base-200 text-base-content/60"

  @doc """
  Renders a smooth multi-series area chart.

  `series` is a list of `%{label:, tone:, values:}` sharing the `labels` x-axis;
  `tone` is `:blue`, `:violet` or `:emerald`. The plot is a stretched 0-100
  viewBox with non-scaling strokes; markers are HTML so they stay round, and
  the draw-in is a sweeping clip (dash animations break with non-scaling strokes).
  """
  attr :id, :string, required: true, doc: "namespaces the gradient defs"
  attr :series, :list, required: true
  attr :labels, :list, required: true
  attr :max, :any, required: true
  attr :axis_labels, :list, required: true, doc: "five y-axis labels, top down"

  attr :format, :any,
    default: nil,
    doc: "formats a value for the hover tooltip; defaults to plain digits"

  attr :class, :any, default: nil

  def area_chart(assigns) do
    count = length(assigns.labels)
    max = if is_number(assigns.max) and assigns.max > 0, do: assigns.max, else: 1
    format = assigns.format || (&plain_number/1)

    plotted =
      Enum.map(assigns.series, fn s ->
        points =
          s.values
          |> Enum.with_index()
          |> Enum.map(fn {value, i} ->
            %{
              x: x_at(i, count),
              y: 100 - value / max * 100,
              value: value,
              display: format.(value)
            }
          end)

        coords = Enum.map(points, &{&1.x, &1.y})

        Map.merge(s, %{
          points: points,
          line: curve(coords),
          area: area(coords)
        })
      end)

    columns =
      assigns.labels
      |> Enum.with_index()
      |> Enum.map(fn {label, i} ->
        %{
          label: label,
          x: x_at(i, count),
          anchor: anchor(i, count),
          readings:
            Enum.map(plotted, fn s ->
              %{label: s.label, tone: s.tone, display: Enum.at(s.points, i).display}
            end)
        }
      end)

    dots =
      Enum.flat_map(plotted, fn s ->
        Enum.map(s.points, &Map.put(&1, :tone, s.tone))
      end)

    assigns = assign(assigns, plotted: plotted, columns: columns, dots: dots)

    ~H"""
    <div class={["flex min-h-56 gap-3", @class]}>
      <div class="flex shrink-0 flex-col text-xs text-base-content/45">
        <div class="flex min-h-0 flex-1 flex-col justify-between">
          <span :for={label <- @axis_labels}>{label}</span>
        </div>
        <%!-- Matches the x-label row so the y labels align with their gridlines. --%>
        <div class="mt-2 h-4" aria-hidden="true"></div>
      </div>

      <div class="flex min-w-0 flex-1 flex-col">
        <div class="group/chart relative min-h-0 flex-1">
          <div class="absolute inset-0 flex flex-col justify-between">
            <div :for={_label <- @axis_labels} class="h-0 border-t border-base-200" />
          </div>

          <svg
            viewBox="0 0 100 100"
            preserveAspectRatio="none"
            class="absolute inset-0 size-full overflow-visible"
            aria-hidden="true"
          >
            <defs>
              <linearGradient :for={s <- @plotted} id={"#{@id}-#{s.tone}"} x1="0" y1="0" x2="0" y2="1">
                <stop offset="0%" class={gradient_top_class(s.tone)} />
                <stop offset="100%" class={gradient_bottom_class(s.tone)} />
              </linearGradient>

              <%!-- Oversized so scaling cannot clip the stroke. --%>
              <clipPath id={"#{@id}-sweep"} clipPathUnits="userSpaceOnUse">
                <rect class="qb-chart-sweep" x="-4" y="-20" width="108" height="140" />
              </clipPath>
            </defs>

            <path
              :for={s <- @plotted}
              class="qb-chart-area"
              d={s.area}
              fill={"url(##{@id}-#{s.tone})"}
            />
            <g clip-path={"url(##{@id}-sweep)"}>
              <path
                :for={s <- @plotted}
                class={["qb-chart-line", line_class(s.tone)]}
                d={s.line}
                fill="none"
                stroke-width="2"
                stroke-linecap="round"
                stroke-linejoin="round"
                vector-effect="non-scaling-stroke"
              />
            </g>
          </svg>

          <span
            :for={dot <- @dots}
            class={[
              "qb-chart-dot absolute size-2.5 -translate-x-1/2 -translate-y-1/2 rounded-full",
              "border-2 border-base-100 shadow-sm",
              dot_fill_class(dot.tone)
            ]}
            style={"left: #{fmt(dot.x)}%; top: #{fmt(dot.y)}%"}
          />

          <%!-- Full-height hover target per month. --%>
          <div class="absolute inset-0 flex">
            <div :for={column <- @columns} class="group/col relative flex-1">
              <div
                class={[
                  "absolute inset-y-0 w-px -translate-x-1/2 bg-base-content/20",
                  "opacity-0 transition-opacity group-hover/col:opacity-100"
                ]}
                style={"left: #{fmt(column.x)}%"}
              />

              <div
                class={[
                  "pointer-events-none absolute top-1 z-10 w-max",
                  "rounded-field border border-base-300 bg-base-100 px-2.5 py-1.5 shadow-lg",
                  "opacity-0 transition-opacity group-hover/col:opacity-100",
                  anchor_class(column.anchor)
                ]}
                style={"left: #{fmt(column.x)}%"}
              >
                <p class="text-2xs font-medium uppercase tracking-wide text-base-content/45">
                  {column.label}
                </p>

                <p
                  :for={reading <- column.readings}
                  class="mt-0.5 flex items-center gap-1.5 whitespace-nowrap text-xs"
                >
                  <span class={["size-1.5 shrink-0 rounded-full", dot_fill_class(reading.tone)]} />
                  <span class="text-base-content/60">{reading.label}</span>
                  <span class="ml-auto font-medium">{reading.display}</span>
                </p>
              </div>
            </div>
          </div>
        </div>

        <%!-- Absolutely positioned so labels sit under their points; the end labels hang inward. --%>
        <div class="relative mt-2 h-4">
          <span
            :for={column <- @columns}
            class={["absolute text-xs text-base-content/60", anchor_class(column.anchor)]}
            style={"left: #{fmt(column.x)}%"}
          >
            {column.label}
          </span>
        </div>
      </div>
    </div>
    """
  end

  # A single reading sits in the middle.
  defp x_at(i, count) when count > 1, do: i / (count - 1) * 100
  defp x_at(_i, _count), do: 50.0

  # Monotone cubic (Fritsch-Carlson) curves: unlike Catmull-Rom they never overshoot the data.
  defp curve([]), do: ""
  defp curve([{x, y}]), do: "M #{fmt(x)} #{fmt(y)}"

  defp curve([{x0, y0} | _] = points) do
    body =
      points
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.zip(Enum.chunk_every(tangents(points), 2, 1, :discard))
      |> Enum.map_join(" ", fn {[{x1, y1}, {x2, y2}], [m1, m2]} ->
        run = (x2 - x1) / 3

        "C #{fmt(x1 + run)} #{fmt(y1 + m1 * run)}, " <>
          "#{fmt(x2 - run)} #{fmt(y2 - m2 * run)}, #{fmt(x2)} #{fmt(y2)}"
      end)

    "M #{fmt(x0)} #{fmt(y0)} " <> body
  end

  defp tangents(points) do
    secants =
      points
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [{x1, y1}, {x2, y2}] -> (y2 - y1) / (x2 - x1) end)

    interior =
      secants
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [before, aftr] -> interior_slope(before, aftr) end)

    limit([hd(secants)] ++ interior ++ [List.last(secants)], secants)
  end

  defp interior_slope(before, aftr) when before * aftr <= 0, do: 0.0
  defp interior_slope(before, aftr), do: (before + aftr) / 2

  # Fritsch-Carlson: scale tangents back onto the radius-3 circle to stay monotone.
  defp limit(raw, secants) do
    raw
    |> Enum.with_index()
    |> Map.new(fn {slope, i} -> {i, slope} end)
    |> then(fn slopes ->
      secants
      |> Enum.with_index()
      |> Enum.reduce(slopes, &limit_segment/2)
    end)
    |> Enum.sort()
    |> Enum.map(&elem(&1, 1))
  end

  defp limit_segment({secant, index}, slopes) when secant == 0.0 do
    slopes |> Map.put(index, 0.0) |> Map.put(index + 1, 0.0)
  end

  defp limit_segment({secant, index}, slopes) do
    start = Map.fetch!(slopes, index) / secant
    finish = Map.fetch!(slopes, index + 1) / secant
    radius = start * start + finish * finish

    if radius > 9 do
      scale = 3 / :math.sqrt(radius)

      slopes
      |> Map.put(index, scale * start * secant)
      |> Map.put(index + 1, scale * finish * secant)
    else
      slopes
    end
  end

  defp area([]), do: ""

  defp area(points) do
    {first_x, _} = hd(points)
    {last_x, _} = List.last(points)

    "#{curve(points)} L #{fmt(last_x)} 100 L #{fmt(first_x)} 100 Z"
  end

  defp fmt(number), do: :erlang.float_to_binary(number * 1.0, decimals: 2)

  defp plain_number(value) when is_float(value), do: plain_number(round(value))
  defp plain_number(value), do: format_number(value)

  @doc """
  A short amount for a chart axis or tooltip: Indian units for INR (`"₹25L"`),
  thousands and millions otherwise (`"AED 2.5M"`).
  """
  def money_axis_label(minor, currency \\ "INR") do
    symbol = QuantumBillingWeb.Format.currency_symbol(currency)
    symbol = if QuantumBilling.Currency.letter_symbol?(currency), do: symbol <> " ", else: symbol
    major = minor / QuantumBilling.Currency.unit(currency)
    symbol <> axis_label(major, QuantumBilling.Currency.get(currency).grouping)
  end

  defp axis_label(major, :indian) when major >= 10_000_000, do: short(major / 10_000_000) <> "Cr"
  defp axis_label(major, :indian) when major >= 100_000, do: short(major / 100_000) <> "L"
  defp axis_label(major, _grouping) when major >= 1_000_000_000, do: short(major / 1.0e9) <> "B"
  defp axis_label(major, _grouping) when major >= 1_000_000, do: short(major / 1_000_000) <> "M"
  defp axis_label(major, _grouping) when major >= 1_000, do: short(major / 1_000) <> "K"
  defp axis_label(major, _grouping), do: "#{round(major)}"

  defp short(number) do
    number
    |> :erlang.float_to_binary(decimals: 1)
    |> String.replace_suffix(".0", "")
  end

  defp gradient_top_class(:blue), do: "[stop-color:var(--color-blue-500)] [stop-opacity:0.28]"
  defp gradient_top_class(:violet), do: "[stop-color:var(--color-violet-400)] [stop-opacity:0.28]"

  defp gradient_top_class(:emerald),
    do: "[stop-color:var(--color-emerald-500)] [stop-opacity:0.28]"

  defp gradient_bottom_class(:blue), do: "[stop-color:var(--color-blue-500)] [stop-opacity:0]"
  defp gradient_bottom_class(:violet), do: "[stop-color:var(--color-violet-400)] [stop-opacity:0]"

  defp gradient_bottom_class(:emerald),
    do: "[stop-color:var(--color-emerald-500)] [stop-opacity:0]"

  defp anchor(0, count) when count > 1, do: :start
  defp anchor(i, count) when i == count - 1 and count > 1, do: :end
  defp anchor(_i, _count), do: :middle

  defp anchor_class(:start), do: "translate-x-0"
  defp anchor_class(:end), do: "-translate-x-full"
  defp anchor_class(:middle), do: "-translate-x-1/2"

  defp line_class(:blue), do: "stroke-blue-500"
  defp line_class(:violet), do: "stroke-violet-400"
  defp line_class(:emerald), do: "stroke-emerald-500"

  defp dot_fill_class(:blue), do: "bg-blue-500"
  defp dot_fill_class(:violet), do: "bg-violet-400"
  defp dot_fill_class(:emerald), do: "bg-emerald-500"

  @doc """
  Renders an SVG donut chart with a centred total and a legend, from
  `%{label:, value:, tone:}` maps. `tone` is `:strong`, `:medium`, `:positive`,
  `:soft`, `:muted`, `:neutral` or `:faint`; `palette` is `:mono` (default) or `:color`.

  A segment may also carry `amount` (minor units, shown when `currency` is set)
  and `href`, which turns its legend row into a link. Hovering or focusing a
  segment or its legend row dims the others and shows that segment in the centre.
  """
  attr :id, :string, default: "donut"
  attr :segments, :list, required: true
  attr :total, :integer, required: true
  attr :total_label, :string, default: "Total"
  attr :palette, :atom, default: :mono, values: [:mono, :color]
  attr :show_percent, :boolean, default: false
  attr :currency, :string, default: nil, doc: "shows each segment's `amount` in this currency"

  def donut_chart(assigns) do
    segments = donut_geometry(assigns.segments)
    amounts? = assigns.currency != nil and Enum.all?(segments, &is_integer(Map.get(&1, :amount)))

    assigns =
      assigns
      |> assign(:segments, segments)
      |> assign(:amounts?, amounts?)
      |> assign(:amount_total, if(amounts?, do: Enum.sum_by(segments, & &1.amount)))

    ~H"""
    <div id={@id} phx-hook=".DonutHover" class="@container">
      <div class="flex flex-col items-center gap-4 @md:flex-row">
        <div class="relative size-40 shrink-0">
          <svg
            viewBox="0 0 42 42"
            class="size-40 -rotate-90 overflow-visible"
            role="img"
            aria-label={"#{format_number(@total)} #{@total_label}, by status"}
          >
            <circle
              :for={seg <- @segments}
              data-key={seg.key}
              cx="21"
              cy="21"
              r="15.9155"
              fill="none"
              stroke-width="6"
              class={[
                stroke_class(@palette, seg.tone),
                "[stroke-dasharray:var(--dash)] starting:[stroke-dasharray:0_100]",
                "transition-[stroke-dasharray,opacity] duration-700 ease-out motion-reduce:transition-none",
                "data-dim:opacity-25"
              ]}
              style={"--dash: #{seg.dasharray}"}
              stroke-dashoffset={seg.dashoffset}
            >
              <title>{seg.label}: {format_number(seg.value)}, {seg.percent}%</title>
            </circle>
          </svg>

          <div class="pointer-events-none absolute inset-0 flex items-center justify-center text-center">
            <div data-centre="" class="flex flex-col items-center">
              <span class="text-2xl font-semibold leading-tight tracking-tight tabular-nums">
                {format_number(@total)}
              </span>
              <span class="text-xs text-base-content/60">{@total_label}</span>
              <span
                :if={@amounts?}
                class="mt-0.5 text-xs font-medium text-base-content/70 tabular-nums"
              >
                {QuantumBillingWeb.Format.money(@amount_total, @currency)}
              </span>
            </div>

            <div
              :for={seg <- @segments}
              data-centre={seg.key}
              hidden
              class="flex max-w-24 flex-col items-center"
            >
              <span class="text-xl font-semibold leading-tight tracking-tight tabular-nums">
                {format_number(seg.value)}
              </span>
              <span class="w-full truncate text-xs leading-tight text-base-content/60">
                {seg.label}
              </span>
              <span class="mt-0.5 text-xs font-medium leading-tight text-base-content/70 tabular-nums">
                {seg.percent}%
              </span>
              <span :if={@amounts?} class="text-xs leading-tight text-base-content/55 tabular-nums">
                {QuantumBillingWeb.Format.money(seg.amount, @currency)}
              </span>
            </div>
          </div>
        </div>

        <ul class="w-full min-w-0 flex-1 space-y-0.5">
          <li :for={seg <- @segments}>
            <.link
              :if={seg[:href]}
              navigate={seg.href}
              data-key={seg.key}
              class={[
                legend_row_class(),
                "hover:bg-base-200 focus-visible:bg-base-200 focus-visible:outline-none"
              ]}
            >
              <.donut_legend_body
                seg={seg}
                palette={@palette}
                show_percent={@show_percent}
                amounts?={@amounts?}
                currency={@currency}
              />
            </.link>
            <div :if={!seg[:href]} data-key={seg.key} class={legend_row_class()}>
              <.donut_legend_body
                seg={seg}
                palette={@palette}
                show_percent={@show_percent}
                amounts?={@amounts?}
                currency={@currency}
              />
            </div>
          </li>
        </ul>
      </div>
    </div>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".DonutHover">
      // Hovering or focusing a segment or its legend row dims the rest and puts
      // that segment in the centre of the ring.
      export default {
        mounted() {
          this.active = null
          this.enter = (event) => {
            const target = event.target.closest && event.target.closest("[data-key]")
            if (target && this.el.contains(target)) this.show(target.dataset.key)
          }
          this.leave = (event) => {
            const to = event.relatedTarget
            const next = to && to.closest && to.closest("[data-key]")
            if (!next || !this.el.contains(next)) this.show(null)
          }
          this.el.addEventListener("mouseover", this.enter)
          this.el.addEventListener("focusin", this.enter)
          this.el.addEventListener("mouseout", this.leave)
          this.el.addEventListener("focusout", this.leave)
        },
        updated() {
          // A refresh can drop the hovered segment; fall back to the total
          // rather than hide every centre.
          const kept = this.active !== null &&
            [...this.el.querySelectorAll("[data-centre]")].some((node) => node.dataset.centre === this.active)
          this.show(kept ? this.active : null)
        },
        show(key) {
          this.active = key
          this.el.querySelectorAll("[data-key]").forEach((node) => {
            node.toggleAttribute("data-dim", key !== null && node.dataset.key !== key)
          })
          this.el.querySelectorAll("[data-centre]").forEach((node) => {
            node.hidden = node.dataset.centre !== (key ?? "")
          })
        }
      }
    </script>
    """
  end

  attr :seg, :map, required: true
  attr :palette, :atom, required: true
  attr :show_percent, :boolean, required: true
  attr :amounts?, :boolean, required: true
  attr :currency, :string, default: nil

  defp donut_legend_body(assigns) do
    ~H"""
    <span class={["size-2.5 shrink-0 rounded-full", dot_class(@palette, @seg.tone)]} />
    <span class="truncate text-base-content/70">{@seg.label}</span>
    <span class="whitespace-nowrap text-right font-medium tabular-nums">
      {format_number(@seg.value)}
      <span :if={@show_percent} class="font-normal text-base-content/45">
        ({@seg.percent}%)
      </span>
    </span>
    <span
      :if={@amounts?}
      class="col-span-2 col-start-2 -mt-0.5 truncate text-xs text-base-content/45 tabular-nums"
    >
      {QuantumBillingWeb.Format.money(@seg.amount, @currency)}
    </span>
    """
  end

  defp legend_row_class do
    "grid grid-cols-[auto_minmax(0,1fr)_auto] items-center gap-x-2.5 rounded-field px-2 py-1.5 text-sm transition-[background-color,opacity] duration-150 data-dim:opacity-45"
  end

  # Literal class strings so Tailwind emits them.
  defp stroke_class(:mono, :strong), do: "stroke-base-content"
  defp stroke_class(:mono, :medium), do: "stroke-base-content/60"
  defp stroke_class(:mono, :positive), do: "stroke-base-content/45"
  defp stroke_class(:mono, :soft), do: "stroke-base-content/35"
  defp stroke_class(:mono, :muted), do: "stroke-base-content/25"
  defp stroke_class(:mono, :neutral), do: "stroke-base-content/50"
  defp stroke_class(:mono, :faint), do: "stroke-base-content/15"
  defp stroke_class(:color, :strong), do: "stroke-blue-500"
  defp stroke_class(:color, :medium), do: "stroke-amber-500"
  defp stroke_class(:color, :positive), do: "stroke-emerald-500"
  defp stroke_class(:color, :soft), do: "stroke-rose-500"
  defp stroke_class(:color, :muted), do: "stroke-violet-500"
  defp stroke_class(:color, :neutral), do: "stroke-slate-400"
  defp stroke_class(:color, :faint), do: "stroke-base-content/20"

  defp dot_class(:mono, :strong), do: "bg-base-content"
  defp dot_class(:mono, :medium), do: "bg-base-content/60"
  defp dot_class(:mono, :positive), do: "bg-base-content/45"
  defp dot_class(:mono, :soft), do: "bg-base-content/35"
  defp dot_class(:mono, :muted), do: "bg-base-content/25"
  defp dot_class(:mono, :neutral), do: "bg-base-content/50"
  defp dot_class(:mono, :faint), do: "bg-base-content/15"
  defp dot_class(:color, :strong), do: "bg-blue-500"
  defp dot_class(:color, :medium), do: "bg-amber-500"
  defp dot_class(:color, :positive), do: "bg-emerald-500"
  defp dot_class(:color, :soft), do: "bg-rose-500"
  defp dot_class(:color, :muted), do: "bg-violet-500"
  defp dot_class(:color, :neutral), do: "bg-slate-400"
  defp dot_class(:color, :faint), do: "bg-base-content/20"

  # Percent of the ring per segment; the circle's circumference is 100. Two or
  # more segments get a small surface gap between them, centred on the seam.
  @donut_gap 0.8

  defp donut_geometry(segments) do
    total = Enum.sum_by(segments, & &1.value)
    gap = if length(segments) > 1, do: @donut_gap, else: 0

    {rows, _acc} =
      segments
      |> Enum.with_index()
      |> Enum.map_reduce(0, fn {seg, index}, acc ->
        pct = seg.value / total * 100
        dash = max(pct - gap, 0.4) |> Float.round(3)

        row =
          Map.merge(seg, %{
            key: "s#{index}",
            dasharray: "#{dash} #{Float.round(100 - dash, 3)}",
            dashoffset: Float.round(-(acc + gap / 2), 3),
            percent: :erlang.float_to_binary(pct, decimals: 1)
          })

        {row, acc + pct}
      end)

    rows
  end

  @doc """
  Renders the small bordered month/day badge used in the compliance calendar.
  """
  attr :month, :string, required: true
  attr :day, :string, required: true

  attr :tone, :atom,
    default: :neutral,
    values: [:neutral, :due_soon, :overdue],
    doc: "tints the badge so a missed deadline is visible before the text is read"

  def compliance_date_badge(assigns) do
    ~H"""
    <div class={[
      "flex size-10 shrink-0 flex-col items-center justify-center rounded-field border",
      badge_tone_class(@tone)
    ]}>
      <span class="text-2xs font-medium uppercase opacity-60">{@month}</span>
      <span class="text-sm font-semibold leading-tight">{@day}</span>
    </div>
    """
  end

  defp badge_tone_class(:overdue),
    do:
      "border-rose-200 bg-rose-50 text-rose-700 dark:border-rose-900 dark:bg-rose-950 dark:text-rose-300"

  defp badge_tone_class(:due_soon),
    do:
      "border-amber-200 bg-amber-50 text-amber-700 dark:border-amber-900 dark:bg-amber-950 dark:text-amber-300"

  defp badge_tone_class(:neutral), do: "border-base-300 bg-base-200 text-base-content"

  defp format_number(n) when is_integer(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  @doc """
  Renders one entry of the "Top Clients" list.
  """
  attr :rank, :integer, required: true
  attr :name, :string, required: true
  attr :value, :string, required: true

  def top_client_row(assigns) do
    ~H"""
    <li class="flex items-center justify-between gap-3 text-sm">
      <span class="flex min-w-0 items-center gap-2.5">
        <span class="w-4 shrink-0 text-xs text-base-content/45">{@rank}.</span>
        <span class="truncate text-base-content/80">{@name}</span>
      </span>
      <span class="whitespace-nowrap font-medium">{@value}</span>
    </li>
    """
  end

  @doc "The amount for a tax summary column, or a dash when it doesn't apply to that tax type."
  attr :amount, :integer, default: nil
  attr :currency, :string, default: "INR"

  def tax_cell(assigns) do
    ~H"""
    <span :if={is_nil(@amount)} class="text-base-content/35">&mdash;</span>
    <span :if={@amount}>{QuantumBillingWeb.Format.money(@amount, @currency, decimals: 2)}</span>
    """
  end
end
