defmodule QuantumBillingWeb.InvoiceDoc.Typefaces do
  @moduledoc """
  The typefaces an invoice design can use, as CSS font stacks.

  Inter ships with the app and is embedded in the PDF. The rest are system
  stacks: each lists fonts common on Windows, macOS and Linux and ends in a
  generic family, so a missing font falls back to a close match, never to boxes.
  """

  # {key, label, group, stack}. Keys are stored in layouts: never rename one.
  @faces [
    {"sans", "System sans", "Sans serif",
     ~s|ui-sans-serif, system-ui, -apple-system, "Segoe UI", Roboto, sans-serif|},
    {"inter", "Inter", "Sans serif", ~s|"QB Inter", ui-sans-serif, system-ui, sans-serif|},
    {"grotesque", "Grotesque", "Sans serif",
     ~s|"Helvetica Neue", Helvetica, Arial, "Liberation Sans", "Nimbus Sans", sans-serif|},
    {"humanist", "Humanist", "Sans serif",
     ~s|Seravek, "Gill Sans Nova", Ubuntu, Calibri, "DejaVu Sans", source-sans-pro, sans-serif|},
    {"geometric", "Geometric", "Sans serif",
     ~s|Avenir, Montserrat, Corbel, "URW Gothic", source-sans-pro, sans-serif|},
    {"rounded", "Rounded", "Sans serif",
     ~s|ui-rounded, "Hiragino Maru Gothic ProN", Quicksand, Comfortaa, Manjari, | <>
       ~s|"Arial Rounded MT", "Arial Rounded MT Bold", Calibri, source-sans-pro, sans-serif|},
    {"condensed", "Condensed", "Sans serif",
     ~s|Bahnschrift, "DIN Alternate", "Franklin Gothic Medium", "Nimbus Sans Narrow", | <>
       ~s|sans-serif-condensed, sans-serif|},
    {"serif", "System serif", "Serif",
     ~s|ui-serif, Georgia, Cambria, "Times New Roman", Times, serif|},
    {"classic", "Classic serif", "Serif",
     ~s|"Times New Roman", Times, "Liberation Serif", "Nimbus Roman", serif|},
    {"charter", "Charter", "Serif",
     ~s|Charter, "Bitstream Charter", "Sitka Text", Cambria, serif|},
    {"oldstyle", "Old style", "Serif",
     ~s|"Iowan Old Style", "Palatino Linotype", "URW Palladio L", P052, serif|},
    {"didone", "Didone", "Serif",
     ~s|Didot, "Bodoni MT", "Noto Serif Display", "URW Palladio L", P052, Sylfaen, serif|},
    {"slab", "Slab serif", "Serif",
     ~s|Rockwell, "Rockwell Nova", "Roboto Slab", "DejaVu Serif", "Sitka Small", serif|},
    {"mono", "System mono", "Monospace",
     ~s|ui-monospace, SFMono-Regular, Menlo, Consolas, "Liberation Mono", monospace|},
    {"typewriter", "Typewriter", "Monospace",
     ~s|"Courier New", Courier, "Nimbus Mono PS", "Liberation Mono", monospace|}
  ]

  @keys Enum.map(@faces, &elem(&1, 0))
  @stacks Map.new(@faces, fn {key, _label, _group, stack} -> {key, stack} end)

  @doc "Every typeface key, in menu order."
  def keys, do: @keys

  @doc "The CSS font stack for `key`; an unknown key gets the system sans."
  def stack(key), do: Map.get(@stacks, key, @stacks["sans"])

  @doc "The menu: `[{group, [{key, label, stack}]}]`, in order."
  def groups do
    @faces
    |> Enum.chunk_by(&elem(&1, 2))
    |> Enum.map(fn [{_k, _l, group, _s} | _] = faces ->
      {group, Enum.map(faces, fn {key, label, _group, stack} -> {key, label, stack} end)}
    end)
  end
end
