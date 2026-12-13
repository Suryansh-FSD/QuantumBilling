defmodule QuantumBilling.DesignAssets do
  @moduledoc """
  Which uploaded images belong to the current business.

  Business-prefixed and legacy upload names both require an ownership check.
  Everything that serves or inlines an image checks `owned?/1`: the logo, or
  an image recorded here on upload.
  """

  import Ecto.Query, warn: false

  alias QuantumBilling.DesignAssets.DesignAsset
  alias QuantumBilling.Repo
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.Organization

  # Saved designs: templates, and the copy each invoice and quotation keeps.
  @layout_tables ~w(invoice_templates invoices quotations)

  @path_format ~r"\A/uploads/(?:biz_[1-9][0-9]*-[0-9a-f]{32}|[a-z0-9]{8,64})\.(png|jpg|gif|webp)\z"

  @doc "Whether `path` has the shape of a stored upload. Says nothing about ownership."
  def path?(path) when is_binary(path), do: Regex.match?(@path_format, path)
  def path?(_path), do: false

  @doc """
  Records an uploaded image as this business's. Idempotent: uploading the same
  file twice hashes to the same path and records it once.
  """
  def record(path, kind \\ "image") when is_binary(path) do
    if path?(path) and kind in DesignAsset.kinds() do
      %DesignAsset{path: path, kind: kind}
      |> Repo.insert(on_conflict: :nothing, conflict_target: :path)

      :ok
    else
      {:error, :invalid_path}
    end
  end

  @doc """
  Whether `path` is one of this business's design images. A logo may also be used as a design asset.
  """
  def recorded?(path) when is_binary(path),
    do: Repo.exists?(from a in DesignAsset, where: a.path == ^path)

  def recorded?(_path), do: false

  @doc """
  Whether the current business may use and serve `path`: its logo, or an image
  it recorded.
  """
  # The logo is compared as stored (it is set by the server, and older logos may
  # predate the hashed names); a recorded asset must also look like an upload.
  def owned?(path) when is_binary(path) do
    Settings.get_organization().doc_logo_path == path or (path?(path) and recorded?(path))
  end

  def owned?(_path), do: false

  @doc """
  Every upload path the current business still points at: its logo, the images
  it recorded, and any image in a saved design. `Uploads.sweep/2` keeps these.
  """
  def paths_in_use do
    logos = Repo.all(from o in Organization, select: o.doc_logo_path)
    recorded = Repo.all(from a in DesignAsset, select: a.path)

    (logos ++ recorded ++ Enum.flat_map(@layout_tables, &layout_paths/1))
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  # Matched in Postgres: a business can hold many invoices, each with its design.
  # Raw SQL skips Ecto's prefix, so the table is named with its schema.
  defp layout_paths(table) do
    %{rows: rows} =
      Repo.query!("""
      SELECT DISTINCT m[1]
      FROM "#{Repo.business_schema!()}".#{table},
           regexp_matches(layout_xml, '/uploads/[A-Za-z0-9_.-]+', 'g') AS m
      """)

    Enum.map(rows, fn [path] -> path end)
  end
end
