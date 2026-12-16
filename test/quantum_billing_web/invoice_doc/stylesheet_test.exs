defmodule QuantumBillingWeb.InvoiceDoc.StylesheetTest do
  @moduledoc "The typography settings reach the CSS, and the defaults print as before."
  use ExUnit.Case, async: true

  alias QuantumBillingWeb.InvoiceDoc.Document
  alias QuantumBillingWeb.InvoiceDoc.Layout
  alias QuantumBillingWeb.InvoiceDoc.Stylesheet
  alias QuantumBillingWeb.InvoiceDoc.Typefaces

  defp css(params, opts \\ []) do
    page = Layout.cast_page(Layout.default_page(), params)
    Stylesheet.css(%Document{page: page}, opts)
  end

  test "the defaults keep the old appearance" do
    css = css(%{})

    assert css =~ "font-size: 12px;"
    assert css =~ "font-weight: 400;"
    assert css =~ "--qb-label-size: 9px;"
    assert css =~ "--qb-heading-case: none;"
    assert css =~ "--qb-heading-tracking: -0.01em;"
    assert css =~ "--qb-heading-style: normal;"
    refute css =~ "QB Inter"
    refute css =~ "padding-left: 8px"
  end

  test "each typeface sets its own stack on the body and the headings" do
    for face <- Typefaces.keys() do
      css = css(%{"font" => face, "heading-font" => face})
      stack = Typefaces.stack(face)

      assert css =~ "font-family: #{stack};"
      assert css =~ "--qb-heading-family: #{stack};"
    end
  end

  test "a heading face can differ from the body" do
    css = css(%{"font" => "inter", "heading-font" => "didone"})

    assert css =~ "font-family: #{Typefaces.stack("inter")};"
    assert css =~ "--qb-heading-family: #{Typefaces.stack("didone")};"
  end

  # Inter ships with the app; the PDF renderer has no network, so it is inlined there.
  test "Inter is declared only when used, and inlined for the PDF" do
    assert css(%{"heading-font" => "inter"}) =~ ~s|url("/fonts/inter-latin.woff2")|

    inline = css(%{"font" => "inter"}, fonts: :inline)
    assert inline =~ ~s|font-family: "QB Inter"|
    assert inline =~ "data:font/woff2;base64,"
  end

  test "the newer text settings reach the CSS" do
    css =
      css(%{
        "base-font" => "18",
        "body-weight" => "light",
        "heading-scale" => "xlarge",
        "heading-case" => "upper",
        "heading-style" => "italic",
        "label-size" => "large"
      })

    assert css =~ "font-size: 18px;"
    assert css =~ "font-weight: 300;"
    assert css =~ ".qb-doc__heading--lg { font-size: 24px; }"
    assert css =~ "--qb-heading-case: uppercase;"
    assert css =~ "--qb-heading-tracking: 0.04em;"
    assert css =~ "--qb-heading-style: italic;"
    assert css =~ "--qb-label-size: 10.5px;"
  end

  test "small caps use the font's own small capitals" do
    assert css(%{"heading-case" => "small-caps"}) =~ "--qb-heading-caps: all-small-caps;"
  end

  test "a filled table header pads its outer cells" do
    assert css(%{"table-header" => "shaded"}) =~ "background: #f4f4f5;"

    solid = css(%{"table-header" => "solid"})
    assert solid =~ "background: var(--qb-accent); color: #fff;"

    assert solid =~
             ".qb-doc__items th:first-child, .qb-doc__items td:first-child { padding-left: 8px; }"

    assert css(%{"table-header" => "tinted"}) =~ "color-mix(in srgb, var(--qb-accent) 10%, #fff)"
  end

  # The server PDF sets its own @page; it takes only the letterhead's
  # edge-to-edge rules, with the design's margin moved inside the sheet.
  test "pdf mode carries the letterhead rules but no @page" do
    page =
      Layout.default_page()
      |> Layout.cast_page(%{"margin" => "18mm"})
      |> Map.put(:background, "/uploads/letterhead.png")

    css = Stylesheet.css(%Document{page: page}, mode: :pdf)

    assert css =~ "padding: calc(18mm + 0mm) 18mm calc(18mm + 0mm);"
    assert css =~ ~r/letterhead \{\s*box-sizing: border-box;/
    refute css =~ "@page"

    # No letterhead, no edge-to-edge rules.
    refute Stylesheet.css(%Document{page: %{page | background: ""}}, mode: :pdf) =~
             "min-height: 100vh"
  end

  # A letterhead invoice that runs onto a second page keeps the margin there too.
  test "a letterhead sheet repeats its padding on every printed page" do
    page = Map.put(Layout.default_page(), :background, "/uploads/letterhead.png")

    for mode <- [:print, :pdf] do
      assert Stylesheet.css(%Document{page: page}, mode: mode) =~ "box-decoration-break: clone;"
    end
  end

  test "a letterhead sheet takes its own paper's proportions on screen" do
    for {size, ratio} <- [
          {"A4", "210 / 297"},
          {"Letter", "8.5 / 11"},
          {"Legal", "8.5 / 14"},
          {"A5", "148 / 210"}
        ] do
      page =
        Layout.default_page()
        |> Layout.cast_page(%{"size" => size})
        |> Map.put(:background, "/uploads/letterhead.png")

      assert Stylesheet.css(%Document{page: page}) =~ "aspect-ratio: #{ratio};"
    end
  end

  test "the thumbnail frame follows the paper" do
    assert Stylesheet.paper_frame_percent(%{size: "A4"}) == 141.4
    assert Stylesheet.paper_frame_percent(%{size: "Letter"}) == 129.4
    assert Stylesheet.paper_frame_percent(%{size: "Legal"}) == 164.7
    assert Stylesheet.paper_frame_percent(%{size: "A5"}) == 141.9
  end

  test "the paper sizes reach @page when printing" do
    assert css(%{"size" => "A5"}, mode: :print) =~ "@page { size: A5;"
    assert css(%{"size" => "Legal"}, mode: :print) =~ "@page { size: Legal;"
  end

  # A page map built in code skips casting; the size is still held in range.
  test "an out-of-range size in a hand-built page is clamped" do
    page = %{Layout.default_page() | base_font: 400}
    assert Stylesheet.css(%Document{page: page}) =~ "font-size: 20px;"
  end
end
