defmodule QuantumBilling.UploadsTest do
  use QuantumBilling.DataCase, async: false

  alias QuantumBilling.Uploads

  # A one-pixel PNG, so the bytes written are a real image rather than a string
  # that happens to be called one.
  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
       )

  setup do
    source = Path.join(System.tmp_dir!(), "upload-#{System.unique_integer([:positive])}.png")
    File.write!(source, @png)

    on_exit(fn -> File.rm(source) end)

    %{source: source}
  end

  describe "store/2" do
    test "writes the file and returns a servable path", %{source: source} do
      assert {:ok, path} = Uploads.store(source, "image/png")
      remove_upload_on_exit(path)

      assert String.starts_with?(path, "/uploads/")
      assert String.ends_with?(path, ".png")

      on_disk = Path.join(Uploads.directory(), Path.basename(path))
      assert File.read!(on_disk) == @png
    end

    # The name comes from the contents, so the same image twice is one file.
    test "is idempotent for identical contents", %{source: source} do
      assert {:ok, first} = Uploads.store(source, "image/png")
      remove_upload_on_exit(first)
      assert {:ok, second} = Uploads.store(source, "image/png")

      assert first == second
    end

    test "names the file from its contents, not from the uploaded filename", %{source: source} do
      assert {:ok, path} = Uploads.store(source, "image/png")
      remove_upload_on_exit(path)

      refute path =~ "upload-"
      assert Path.basename(path, ".png") =~ ~r/^biz_1-[0-9a-f]{32}$/
    end

    test "refuses a content type it will not serve", %{source: source} do
      assert {:error, message} = Uploads.store(source, "application/pdf")
      assert message =~ "PNG"
    end

    test "refuses a file over the size limit" do
      big = Path.join(System.tmp_dir!(), "big-#{System.unique_integer([:positive])}.png")
      File.write!(big, :binary.copy(<<0>>, Uploads.max_bytes() + 1))
      on_exit(fn -> File.rm(big) end)

      assert {:error, message} = Uploads.store(big, "image/png")
      assert message =~ "smaller than"
    end

    test "refuses SVG outright, however harmless it looks" do
      svg_path = Path.join(System.tmp_dir!(), "valid-#{System.unique_integer([:positive])}.svg")
      File.write!(svg_path, ~s[<svg viewBox="0 0 100 100"><circle cx="50" cy="50" r="40"/></svg>])
      on_exit(fn -> File.rm(svg_path) end)

      # SVG is refused outright: a blocklist over SVG does not hold, and uploads are
      # served from the application's own origin.
      assert {:error, message} = Uploads.store(svg_path, "image/svg+xml")
      assert message =~ "PNG, JPEG, GIF or WebP"
      refute message =~ "SVG"
    end

    test "refuses the bypasses the old regex filter would have missed" do
      bypasses = [
        ~s[<svg><animate attributeName="href" values="javascript:alert(1)"/></svg>],
        ~s[<svg><set attributeName="onload" to="alert(1)"/></svg>],
        ~s[<svg><use href="data:image/svg+xml;base64,PHN2Zz48c2NyaXB0PmFsZXJ0KDEpPC9zY3JpcHQ+PC9zdmc+"/></svg>],
        ~s[<svg><a xlink:href="&#106;avascript:alert(1)"><text>x</text></a></svg>]
      ]

      for {contents, index} <- Enum.with_index(bypasses) do
        path =
          Path.join(
            System.tmp_dir!(),
            "bypass-#{index}-#{System.unique_integer([:positive])}.svg"
          )

        File.write!(path, contents)
        on_exit(fn -> File.rm(path) end)

        assert {:error, _message} = Uploads.store(path, "image/svg+xml")
      end
    end

    test "refuses a file whose bytes are not the type it claims to be" do
      # The browser's content type sets the stored extension and the served
      # Content-Type, so it must match the bytes.
      path = Path.join(System.tmp_dir!(), "liar-#{System.unique_integer([:positive])}.png")
      File.write!(path, ~s[<svg><script>alert(1)</script></svg>])
      on_exit(fn -> File.rm(path) end)

      assert {:error, message} = Uploads.store(path, "image/png")
      assert message =~ "does not look like"
    end

    test "accepts each bitmap format by its own magic bytes" do
      samples = [
        {"image/png", <<0x89, "PNG\r\n", 0x1A, "\n", 0, 0, 0, 0>>, ".png"},
        {"image/jpeg", <<0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0>>, ".jpg"},
        {"image/gif", <<"GIF89a", 0, 0>>, ".gif"},
        {"image/webp", <<"RIFF", 0, 0, 0, 0, "WEBP", 0, 0>>, ".webp"}
      ]

      for {type, bytes, extension} <- samples do
        path = Path.join(System.tmp_dir!(), "ok-#{System.unique_integer([:positive])}")
        File.write!(path, bytes)
        on_exit(fn -> File.rm(path) end)

        assert {:ok, stored} = Uploads.store(path, type), "#{type} was refused"
        remove_upload_on_exit(stored)
        assert String.ends_with?(stored, extension)
      end
    end
  end

  describe "delete/1" do
    test "removes a stored file", %{source: source} do
      {:ok, path} = Uploads.store(source, "image/png")
      on_disk = Path.join(Uploads.directory(), Path.basename(path))
      assert File.exists?(on_disk)

      assert Uploads.delete(path) == :ok
      refute File.exists?(on_disk)
    end

    test "identical uploads belong to separate businesses", %{source: source} do
      {:ok, other} =
        QuantumBilling.Businesses.create(QuantumBilling.AccountsFixtures.owner_fixture(), %{
          name: "Second Firm"
        })

      {:ok, first} = Uploads.store(source, "image/png")

      second =
        Repo.with_business(other, fn ->
          {:ok, path} = Uploads.store(source, "image/png")
          remove_upload_on_exit(path)
          assert :ok = QuantumBilling.DesignAssets.record(path)
          path
        end)

      refute first == second
      assert :ok = Uploads.delete(first)
      assert :ok = Uploads.delete(second)
      assert :error = Uploads.locate(Path.basename(first))
      assert {:ok, file, "image/png"} = Uploads.locate(Path.basename(second))
      assert File.read!(file) == @png
    end

    test "retains a readable legacy file after removal" do
      name = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower) <> ".png"
      File.mkdir_p!(Uploads.directory())
      file = Path.join(Uploads.directory(), name)
      File.write!(file, @png)
      on_exit(fn -> File.rm(file) end)
      assert :ok = Uploads.delete("/uploads/" <> name)
      assert {:ok, ^file, "image/png"} = Uploads.locate(name)
    end

    test "treats an already-missing file as success" do
      assert Uploads.delete("/uploads/does-not-exist.png") == :ok
    end

    test "is a no-op for a blank path" do
      assert Uploads.delete(nil) == :ok
    end

    # A stored path is a database value, and a database value is worth
    # distrusting before it becomes a filesystem path.
    test "refuses to follow a path out of the uploads directory" do
      assert {:error, _} = Uploads.delete("/uploads/../../../etc/passwd")
      assert {:error, _} = Uploads.delete("/etc/passwd")
    end
  end

  describe "adopt/1" do
    setup do
      {:ok, other} =
        QuantumBilling.Businesses.create(QuantumBilling.AccountsFixtures.owner_fixture(), %{
          name: "Restored Firm"
        })

      %{other: other}
    end

    test "copies another business's upload under this business's prefix", %{
      source: source,
      other: other
    } do
      {:ok, original} = Uploads.store(source, "image/png")
      remove_upload_on_exit(original)

      copy =
        Repo.with_business(other, fn ->
          assert {:ok, copy} = Uploads.adopt(original)
          remove_upload_on_exit(copy)
          assert String.starts_with?(copy, "/uploads/#{other.schema}-")
          copy
        end)

      assert Path.basename(copy) |> String.split("-", parts: 2) |> List.last() ==
               Path.basename(original) |> String.split("-", parts: 2) |> List.last()

      # The first business removing its file leaves the copy.
      assert :ok = Uploads.delete(original)
      assert :error = Uploads.locate(Path.basename(original))
      assert {:ok, file, "image/png"} = Uploads.locate(Path.basename(copy))
      assert File.read!(file) == @png
    end

    test "leaves this business's own and legacy paths as they are", %{source: source} do
      {:ok, own} = Uploads.store(source, "image/png")
      remove_upload_on_exit(own)
      legacy = "/uploads/" <> String.duplicate("ab", 16) <> ".png"

      assert Uploads.adopt(own) == {:ok, own}
      assert Uploads.adopt(legacy) == {:ok, legacy}
    end

    test "is an error when the other business's file is not on this server", %{other: other} do
      missing = "/uploads/#{Repo.business_schema!()}-#{String.duplicate("cd", 16)}.png"

      assert :error = Repo.with_business(other, fn -> Uploads.adopt(missing) end)
    end
  end

  describe "sweep/2" do
    setup do
      directory =
        Path.join(System.tmp_dir!(), "uploads-sweep-#{System.unique_integer([:positive])}")

      File.mkdir_p!(directory)
      previous = Application.fetch_env(:quantum_billing, :uploads_dir)
      Application.put_env(:quantum_billing, :uploads_dir, directory)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:quantum_billing, :uploads_dir, value)
          :error -> Application.delete_env(:quantum_billing, :uploads_dir)
        end

        File.rm_rf!(directory)
      end)

      %{directory: directory}
    end

    test "deletes unused stored files written before the cutoff, and nothing else", %{
      directory: directory
    } do
      day_ago = System.os_time(:second) - 86_400
      write = fn name, written_at -> write_file(directory, name, written_at) end

      used = write.("biz_1-#{String.duplicate("1a", 16)}.png", day_ago)
      unused = write.("biz_1-#{String.duplicate("2b", 16)}.png", day_ago)
      unused_legacy = write.(String.duplicate("3c", 16) <> ".jpg", day_ago)
      just_stored = write.("biz_1-#{String.duplicate("4d", 16)}.png", System.os_time(:second))
      not_an_upload = write.("notes.txt", day_ago)
      not_a_stored_name = write.("Logo Final.png", day_ago)

      cutoff = DateTime.add(DateTime.utc_now(), -1, :hour)

      assert {:ok, 2} = Uploads.sweep(MapSet.new([used]), cutoff)

      assert File.exists?(Path.join(directory, used))
      refute File.exists?(Path.join(directory, unused))
      refute File.exists?(Path.join(directory, unused_legacy))
      assert File.exists?(Path.join(directory, just_stored))
      assert File.exists?(Path.join(directory, not_an_upload))
      assert File.exists?(Path.join(directory, not_a_stored_name))
    end

    test "never follows or removes a symlink", %{directory: directory} do
      target = write_file(directory, "notes.txt", System.os_time(:second) - 86_400)
      link = "biz_1-#{String.duplicate("5e", 16)}.png"
      File.ln_s!(Path.join(directory, target), Path.join(directory, link))

      assert {:ok, 0} = Uploads.sweep(MapSet.new(), DateTime.utc_now())
      assert File.exists?(Path.join(directory, link))
    end

    test "succeeds with nothing to do when the directory does not exist", %{
      directory: directory
    } do
      File.rm_rf!(directory)

      assert {:ok, 0} = Uploads.sweep(MapSet.new(), DateTime.utc_now())
    end
  end

  defp write_file(directory, name, written_at) do
    file = Path.join(directory, name)
    File.write!(file, @png)
    File.touch!(file, written_at)
    name
  end
end
