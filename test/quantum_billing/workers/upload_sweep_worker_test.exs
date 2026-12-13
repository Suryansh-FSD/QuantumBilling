defmodule QuantumBilling.Workers.UploadSweepWorkerTest do
  # Points the uploads directory at a temporary one, which is global.
  use QuantumBilling.DataCase, async: false

  alias QuantumBilling.AccountsFixtures
  alias QuantumBilling.Businesses
  alias QuantumBilling.DesignAssets
  alias QuantumBilling.Settings
  alias QuantumBilling.Templates
  alias QuantumBilling.Uploads
  alias QuantumBilling.Workers.UploadSweepWorker
  alias QuantumBillingWeb.InvoiceDoc.Layout

  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
       )

  setup do
    directory =
      Path.join(System.tmp_dir!(), "uploads-worker-#{System.unique_integer([:positive])}")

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

  # A stored file last written two days ago, past the sweep's one-day grace.
  defp old_upload(directory, schema, fill) do
    name = "#{schema}-#{String.duplicate(fill, 16)}.png"
    file = Path.join(directory, name)
    File.write!(file, @png)
    File.touch!(file, System.os_time(:second) - 2 * 86_400)
    "/uploads/" <> name
  end

  defp on_disk?(directory, path), do: File.exists?(Path.join(directory, Path.basename(path)))

  test "keeps every file a business uses, archived ones included, and deletes the rest", %{
    directory: directory
  } do
    schema = Repo.business_schema!()

    logo = old_upload(directory, schema, "1a")
    recorded = old_upload(directory, schema, "2b")
    in_design = old_upload(directory, schema, "3c")
    unused = old_upload(directory, schema, "4d")
    abandoned = old_upload(directory, schema, "5e")

    {:ok, _} =
      Settings.update_section(
        Settings.get_organization(),
        %{"doc_logo_path" => logo},
        :customization
      )

    :ok = DesignAssets.record(recorded, "background")

    # Only the design shows it: no setting or asset row names it.
    template = Templates.ensure_default()

    xml =
      template |> Templates.document_of() |> Layout.put_background(in_design) |> Layout.to_xml()

    template |> Ecto.Changeset.change(layout_xml: xml) |> Repo.update!()

    owner = AccountsFixtures.owner_fixture()
    {:ok, archived} = Businesses.create(owner, %{name: "Archived Firm"})

    archived_logo =
      Repo.with_business(archived, fn ->
        path = old_upload(directory, archived.schema, "6f")

        {:ok, _} =
          Settings.update_section(
            Settings.get_organization(),
            %{"doc_logo_path" => path},
            :customization
          )

        path
      end)

    {:ok, _} = Businesses.archive(owner, archived)

    assert {:ok, %{removed: 2}} = UploadSweepWorker.perform(%Oban.Job{args: %{}})

    for path <- [logo, recorded, in_design, archived_logo], do: assert(on_disk?(directory, path))
    refute on_disk?(directory, unused)
    refute on_disk?(directory, abandoned)
  end

  test "keeps a file stored in the last day, before its setting is saved", %{directory: directory} do
    source = Path.join(System.tmp_dir!(), "upload-#{System.unique_integer([:positive])}.png")
    File.write!(source, @png)
    on_exit(fn -> File.rm(source) end)

    {:ok, path} = Uploads.store(source, "image/png")

    assert {:ok, %{removed: 0}} = UploadSweepWorker.perform(%Oban.Job{args: %{}})
    assert on_disk?(directory, path)
  end
end
