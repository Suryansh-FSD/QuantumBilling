defmodule QuantumBilling.Uploads do
  @moduledoc """
  Stores uploaded files on local disk and returns the path they are served from.

  Files go to `UPLOADS_DIR` when it is set, otherwise `priv/static/uploads`,
  which is not a static path: `UploadController` serves them after checking
  access. Set `UPLOADS_DIR` in production so uploads live outside the
  versioned release directory and survive upgrades. Names combine the business
  schema and a content hash. Legacy files without a business prefix may be shared
  and are retained. `sweep/2` removes files no business uses any more.
  """

  alias QuantumBilling.Repo

  # Bitmap formats only. SVG is refused: a blocklist cannot make it safe to serve
  # from this origin.
  @content_types %{
    "image/png" => ".png",
    "image/jpeg" => ".jpg",
    "image/gif" => ".gif",
    "image/webp" => ".webp"
  }

  @max_bytes 2_000_000

  # A business's own upload: its schema, then what follows it.
  @prefixed_name ~r/\A(biz_[1-9][0-9]*)-([0-9a-f]{32}\.(?:png|jpg|gif|webp))\z/

  # Every name `store/2` writes or has written. `sweep/2` touches nothing else.
  @stored_name ~r/\A(?:biz_[1-9][0-9]*-[0-9a-f]{32}|[a-z0-9]{8,64})\.(?:png|jpg|gif|webp)\z/

  @doc "The file extensions `store/2` accepts, for `allow_upload/3`."
  def accepted_extensions, do: Map.values(@content_types)

  @doc "The largest file `store/2` will accept, in bytes."
  def max_bytes, do: @max_bytes

  @doc """
  Copies `source_path` into uploads: `{:ok, "/uploads/<business>-<hash>.<ext>"}`. `content_type` sets the extension.
  """
  def store(source_path, content_type) do
    with {:ok, extension} <- extension_for(content_type),
         {:ok, contents} <- read_within_limit(source_path),
         :ok <- validate_content(contents, content_type) do
      name = "#{Repo.business_schema!()}-#{hash(contents)}#{extension}"
      destination = Path.join(directory(), name)

      with :ok <- File.mkdir_p(directory()),
           :ok <- File.write(destination, contents) do
        {:ok, "/uploads/#{name}"}
      else
        {:error, reason} -> {:error, "could not be saved (#{:file.format_error(reason)})"}
      end
    end
  end

  # The magic bytes must match the declared type, which comes from the browser.
  defp validate_content(<<0x89, "PNG\r\n", 0x1A, "\n", _rest::binary>>, "image/png"), do: :ok
  defp validate_content(<<0xFF, 0xD8, 0xFF, _rest::binary>>, "image/jpeg"), do: :ok
  defp validate_content(<<"GIF87a", _rest::binary>>, "image/gif"), do: :ok
  defp validate_content(<<"GIF89a", _rest::binary>>, "image/gif"), do: :ok

  defp validate_content(<<"RIFF", _size::binary-size(4), "WEBP", _rest::binary>>, "image/webp"),
    do: :ok

  defp validate_content(_contents, type) do
    {:error, "does not look like a #{type} image"}
  end

  @doc "Removes a file belonging to the current business. Retains legacy and foreign files."
  def delete(nil), do: :ok

  def delete("/uploads/" <> name) do
    cond do
      String.contains?(name, ["/", "\\", "..", <<0>>]) ->
        {:error, "not a stored upload"}

      String.starts_with?(name, Repo.business_schema!() <> "-") ->
        case File.rm(Path.join(directory(), name)) do
          :ok -> :ok
          {:error, :enoent} -> :ok
          {:error, reason} -> {:error, :file.format_error(reason)}
        end

      true ->
        # Legacy names may still be referenced in another business's schema.
        :ok
    end
  end

  def delete(_other), do: {:error, "not a stored upload"}

  @doc """
  The file and content type for a stored upload's name, or `:error` for anything else (paths, unknown types).
  """
  def locate(name) when is_binary(name) do
    with false <- String.contains?(name, ["/", "\\", "..", <<0>>]),
         {content_type, _extension} <-
           Enum.find(@content_types, fn {_type, ext} -> Path.extname(name) == ext end),
         file = Path.join(directory(), name),
         true <- File.regular?(file) do
      {:ok, file, content_type}
    else
      _not_a_stored_upload -> :error
    end
  end

  @doc """
  The URL to show a stored upload at, or `nil` when its file is not on this
  server. The file's modification time rides along as `?v=`, so a file that
  is restored or uploaded again gets a fresh URL rather than an image the
  browser already failed to load. `/uploads/:file` ignores the query.
  """
  def versioned_url("/uploads/" <> name) do
    with {:ok, file, _content_type} <- locate(name),
         {:ok, %File.Stat{mtime: mtime}} <- File.stat(file, time: :posix) do
      "/uploads/#{name}?v=#{mtime}"
    else
      _missing -> nil
    end
  end

  def versioned_url(_path), do: nil

  @doc """
  A stored upload as a `data:` URI, so a page can show it without a second
  request to `/uploads`. `nil` when the file is missing or larger than
  `max_bytes`, so a big file is never carried inside every page.
  """
  def data_url("/uploads/" <> name, max_bytes) when is_integer(max_bytes) do
    with {:ok, file, content_type} <- locate(name),
         {:ok, %File.Stat{size: size}} when size <= max_bytes <- File.stat(file),
         {:ok, contents} <- File.read(file) do
      "data:#{content_type};base64,#{Base.encode64(contents)}"
    else
      _missing_or_too_large -> nil
    end
  end

  def data_url(_path, _max_bytes), do: nil

  @doc """
  Gives the current business its own copy of another business's upload: `{:ok, path}`.

  A backup restored into another business still points at the first one's
  files, which that business may delete. The copy has this business's prefix.
  Its own paths, legacy paths and anything else come back unchanged. `:error`
  when the file is missing on this server or cannot be copied.
  """
  def adopt("/uploads/" <> name = path) do
    own = Repo.business_schema!()

    case Regex.run(@prefixed_name, name) do
      [_name, ^own, _rest] -> {:ok, path}
      [_name, _other, rest] -> copy_as(name, "#{own}-#{rest}")
      nil -> {:ok, path}
    end
  end

  def adopt(path) when is_binary(path), do: {:ok, path}
  def adopt(_other), do: :error

  # Always copied, even over an earlier copy, so the file is new to `sweep/2`.
  defp copy_as(name, new_name) do
    with {:ok, source, _content_type} <- locate(name),
         :ok <- File.mkdir_p(directory()),
         :ok <- File.cp(source, Path.join(directory(), new_name)) do
      {:ok, "/uploads/" <> new_name}
    else
      _missing_or_not_copied -> :error
    end
  end

  @doc """
  Deletes stored files not in `in_use` and last written before `cutoff`: `{:ok, count}`.

  `in_use` holds file names, without `/uploads/`, gathered from every business.
  Only names `store/2` writes are considered, so nothing else in the directory
  is touched. The cutoff spares a file stored moments ago whose setting or
  design is not saved yet.
  """
  def sweep(%MapSet{} = in_use, %DateTime{} = cutoff) do
    cutoff = DateTime.to_unix(cutoff)

    case File.ls(directory()) do
      {:ok, names} ->
        removed =
          Enum.count(names, fn name ->
            Regex.match?(@stored_name, name) and not MapSet.member?(in_use, name) and
              written_before?(name, cutoff) and File.rm(Path.join(directory(), name)) == :ok
          end)

        {:ok, removed}

      {:error, :enoent} ->
        {:ok, 0}

      {:error, reason} ->
        {:error, :file.format_error(reason)}
    end
  end

  # lstat, so a symlink is never followed or removed.
  defp written_before?(name, cutoff) do
    case File.lstat(Path.join(directory(), name), time: :posix) do
      {:ok, %File.Stat{type: :regular, mtime: mtime}} -> mtime < cutoff
      _not_a_regular_file -> false
    end
  end

  @doc "Where uploads are written: `UPLOADS_DIR`, or the release's `priv/static/uploads`."
  def directory do
    Application.get_env(:quantum_billing, :uploads_dir) ||
      Path.join(:code.priv_dir(:quantum_billing), "static/uploads")
  end

  defp extension_for(content_type) do
    case Map.fetch(@content_types, content_type) do
      {:ok, extension} -> {:ok, extension}
      :error -> {:error, "must be a PNG, JPEG, GIF or WebP image"}
    end
  end

  defp read_within_limit(source_path) do
    case File.read(source_path) do
      {:ok, contents} when byte_size(contents) > @max_bytes ->
        {:error, "must be smaller than #{div(@max_bytes, 1_000_000)}MB"}

      {:ok, contents} ->
        {:ok, contents}

      {:error, reason} ->
        {:error, "could not be read (#{:file.format_error(reason)})"}
    end
  end

  defp hash(contents) do
    :crypto.hash(:sha256, contents) |> Base.encode16(case: :lower) |> binary_part(0, 32)
  end
end
