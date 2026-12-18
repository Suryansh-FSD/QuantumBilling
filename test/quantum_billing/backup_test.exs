defmodule QuantumBilling.BackupTest do
  use QuantumBilling.DataCase, async: false

  alias QuantumBilling.Backup
  alias QuantumBilling.Calendars.Connection
  alias QuantumBilling.Clients
  alias QuantumBilling.Compliance.Filing
  alias QuantumBilling.Compliance.Task
  alias QuantumBilling.EWayBills
  alias QuantumBilling.Invoices
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Recurring
  alias QuantumBilling.Settings
  alias QuantumBilling.Templates

  defp client_fixture(attrs \\ %{}) do
    {:ok, client} =
      Clients.create_client(
        Map.merge(
          %{
            client_type: "Registered Business",
            name: "Acme Corp",
            gstin: "27AAACA1234A1Z5",
            phone: "9876543210",
            email: "billing@acme.test",
            billing_line1: "Main St",
            billing_city: "Mumbai",
            billing_state: "Maharashtra (27)",
            billing_pin: "400001"
          },
          attrs
        )
      )

    client
  end

  defp invoice_fixture(client) do
    {:ok, invoice} =
      Invoices.create_invoice(%{
        "client_id" => client.id,
        "client_name" => client.name,
        "client_gstin" => client.gstin,
        "invoice_date" => "2026-03-01",
        "place_of_supply" => "Maharashtra (27)",
        "items" => %{
          "0" => %{
            "description" => "Consulting",
            "hsn_sac" => "998313",
            "quantity" => "2",
            "unit" => "Hrs",
            "rate" => "5000",
            "tax_rate" => "18"
          }
        }
      })

    invoice
  end

  describe "export_json/0" do
    test "produces JSON rather than raising on Ecto structs" do
      client = client_fixture()
      invoice_fixture(client)

      json = Backup.export_json()
      data = Jason.decode!(json)

      assert data["version"] == "3.5"
      assert [%{"name" => "Acme Corp"}] = data["clients"]
      assert [%{"invoice_number" => number}] = data["invoices"]
      assert is_binary(number)
      assert [%{"description" => "Consulting"}] = data["invoice_items"]
    end

    test "leaves stored credentials out of the file" do
      {:ok, _organization} =
        Settings.update_section(
          Settings.get_organization(),
          %{"smtp_host" => "smtp.example.com", "smtp_password" => "hunter2-in-the-backup"},
          :smtp
        )

      {:ok, _organization} =
        Settings.update_section(
          Settings.get_organization(),
          %{
            "razorpay_key_id" => "rzp_live_travels",
            "razorpay_key_secret" => "whsec_in_the_backup",
            "razorpay_webhook_secret" => "rzp_webhook_in_the_backup"
          },
          :integrations
        )

      json = Backup.export_json()

      # A backup is a file people email to each other; live credentials do not
      # belong in one, and these decrypt on read.
      refute json =~ "hunter2-in-the-backup"
      refute json =~ "whsec_in_the_backup"
      refute json =~ "rzp_webhook_in_the_backup"

      data = Jason.decode!(json)
      refute Map.has_key?(data["organization"], "razorpay_webhook_secret")
      refute Map.has_key?(data["organization"], "smtp_password")

      # The audit trail says the password changed, never what it is.
      assert Enum.any?(
               data["audit_logs"],
               &(get_in(&1, ["details", "changes", "smtp_password"]) == %{"redacted" => true})
             )

      # Configuration that is not a credential still travels.
      assert json =~ "rzp_live_travels"
    end
  end

  describe "quotations" do
    setup do
      scope = %{
        QuantumBilling.Accounts.Scope.for_user(QuantumBilling.AccountsFixtures.user_fixture())
        | business: Repo.business()
      }

      %{scope: scope}
    end

    test "travel with their items, link, Bin state and invoice", %{scope: scope} do
      open = QuantumBilling.QuotationsFixtures.quotation_fixture(scope)
      {:ok, open} = QuantumBilling.Quotations.ensure_public_token(open)

      accepted =
        QuantumBilling.QuotationsFixtures.accepted_quotation_fixture(scope, %{
          "custom_fields" => %{}
        })

      {:ok, invoice} =
        accepted
        |> QuantumBilling.Quotations.invoice_params()
        |> Map.put("invoice_date", Date.to_iso8601(QuantumBilling.Quotations.today()))
        |> Invoices.create_invoice(quotation_id: accepted.id)

      binned = QuantumBilling.QuotationsFixtures.quotation_fixture(scope)
      {:ok, _binned} = QuantumBilling.Quotations.delete_quotation(scope, binned)

      json = Backup.export_json()
      data = Jason.decode!(json)
      assert length(data["quotations"]) == 3
      assert length(data["quotation_items"]) == 3
      refute Enum.any?(data["quotations"], &Map.has_key?(&1, "user_id"))

      exported_accepted = Enum.find(data["quotations"], &(&1["id"] == accepted.id))
      assert exported_accepted["revision"] == accepted.revision
      assert exported_accepted["accepted_revision"] == accepted.accepted_revision
      assert exported_accepted["accepted_total"] == accepted.accepted_total
      assert exported_accepted["accepted_at"]

      assert {:ok, %{quotations: 3, quotation_items: 3}} = Backup.restore_json(json)

      restored_accepted = QuantumBilling.Quotations.get_quotation(accepted.id)
      assert restored_accepted.revision == accepted.revision
      assert restored_accepted.accepted_revision == accepted.accepted_revision
      assert restored_accepted.accepted_total == accepted.accepted_total
      assert restored_accepted.accepted_at == accepted.accepted_at

      restored = QuantumBilling.Quotations.get_quotation_by_token(open.public_token)
      assert restored.id == open.id
      assert [%{description: "Web Development Services"}] = restored.items
      assert Repo.get!(Invoice, invoice.id).quotation_id == accepted.id
      assert QuantumBilling.Quotations.get_quotation(binned.id) == nil
      assert QuantumBilling.Quotations.get_deleted_quotation(binned.id)

      # Sequences moved past the restored ids.
      fresh = QuantumBilling.QuotationsFixtures.quotation_fixture(scope)
      assert fresh.id > binned.id
    end

    test "restores legacy quotation rows without revision metadata", %{scope: scope} do
      open = QuantumBilling.QuotationsFixtures.quotation_fixture(scope)
      accepted = QuantumBilling.QuotationsFixtures.accepted_quotation_fixture(scope)

      legacy_data =
        Backup.export_json()
        |> Jason.decode!()
        |> Map.update!("quotations", fn rows ->
          Enum.map(rows, fn row ->
            Map.drop(row, ["revision", "accepted_revision", "accepted_total", "accepted_at"])
          end)
        end)

      assert {:ok, %{quotations: 2}} = Backup.restore_json(Jason.encode!(legacy_data))
      assert QuantumBilling.Quotations.get_quotation(open.id).revision == 1
      assert QuantumBilling.Quotations.get_quotation(accepted.id).revision == 1
    end

    test "brings back e-way bill extensions and transport documents" do
      invoice = invoice_fixture(client_fixture())

      {:ok, bill} =
        EWayBills.generate_e_way_bill(invoice, %{
          "distance_km" => "300",
          "mode_of_transport" => "Rail",
          "transport_document_number" => "RR4455",
          "transport_document_date" => "2026-03-02"
        })

      soon = NaiveDateTime.utc_now() |> NaiveDateTime.add(3600) |> NaiveDateTime.truncate(:second)
      bill = bill |> Ecto.Changeset.change(valid_until: soon) |> Repo.update!()

      {:ok, extended} =
        EWayBills.extend_validity(bill, %{
          "reason" => "Transshipment",
          "remarks" => "Wagon change at Itarsi",
          "from_place" => "Itarsi",
          "from_state" => "Madhya Pradesh (23)",
          "from_pincode" => "461111",
          "remaining_distance_km" => "200",
          "consignment_status" => "In Movement",
          "mode_of_transport" => "Rail",
          "transport_document_number" => "RR4456",
          "transport_document_date" => "2026-03-03"
        })

      json = Backup.export_json()

      assert {:ok, %{e_way_bill_extensions: 1}} = Backup.restore_json(json)

      restored = EWayBills.get_e_way_bill(bill.id)
      assert restored.transport_document_number == "RR4456"
      assert restored.valid_until == extended.valid_until
      assert [%{reason: "Transshipment", previous_valid_until: ^soon}] = restored.extensions
    end

    test "a 3.3 file restores e-way bill expiry from IST to UTC" do
      invoice = invoice_fixture(client_fixture())
      {:ok, bill} = EWayBills.generate_e_way_bill(invoice, %{})

      json =
        Backup.export_json()
        |> Jason.decode!()
        |> Map.delete("e_way_bill_extensions")
        |> Map.put("version", "3.3")
        |> update_in(["e_way_bills", Access.all(), "valid_until"], fn _utc ->
          "2026-11-25T23:59:59"
        end)
        |> Jason.encode!()

      assert {:ok, %{e_way_bill_extensions: 0, e_way_bills: 1}} = Backup.restore_json(json)
      assert EWayBills.get_e_way_bill(bill.id).valid_until == ~N[2026-11-25 18:29:59]
    end

    test "a 3.2 file without quotations still restores" do
      client_fixture()

      json =
        Backup.export_json()
        |> Jason.decode!()
        |> Map.drop(["quotations", "quotation_items"])
        |> Map.put("version", "3.2")
        |> Jason.encode!()

      assert {:ok, %{quotations: 0, clients: 1}} = Backup.restore_json(json)
    end
  end

  describe "design assets" do
    @asset "/uploads/" <> String.duplicate("4b", 16) <> ".png"

    test "travel with the backup and are restored" do
      :ok = QuantumBilling.DesignAssets.record(@asset, "background")
      json = Backup.export_json()

      Repo.delete_all(QuantumBilling.DesignAssets.DesignAsset)
      refute QuantumBilling.DesignAssets.recorded?(@asset)

      assert {:ok, %{design_assets: 1}} = Backup.restore_json(json)
      assert QuantumBilling.DesignAssets.recorded?(@asset)
    end

    test "a malformed asset row in the file is dropped" do
      data =
        Backup.export_json()
        |> Jason.decode!()
        |> Map.put("design_assets", [
          %{"id" => 1, "path" => "/etc/passwd", "kind" => "background"},
          %{"id" => 2, "path" => @asset, "kind" => "script"},
          %{"id" => 3, "path" => @asset, "kind" => "image"}
        ])

      assert {:ok, %{design_assets: 1}} = Backup.restore_json(Jason.encode!(data))
      assert QuantumBilling.DesignAssets.recorded?(@asset)
    end
  end

  describe "images uploaded in another business" do
    @png Base.decode64!(
           "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
         )

    # Unique bytes, so this test's file is its own.
    defp store_image do
      source = Path.join(System.tmp_dir!(), "backup-#{System.unique_integer([:positive])}.png")
      File.write!(source, @png <> :crypto.strong_rand_bytes(8))
      {:ok, path} = QuantumBilling.Uploads.store(source, "image/png")
      File.rm(source)
      remove_upload_on_exit(path)
      path
    end

    test "are copied for the business they are restored into" do
      alias QuantumBilling.DesignAssets
      alias QuantumBilling.Uploads
      alias QuantumBillingWeb.InvoiceDoc.Layout

      logo = store_image()
      letterhead = store_image()

      {:ok, _} =
        Settings.update_section(
          Settings.get_organization(),
          %{"doc_logo_path" => logo},
          :customization
        )

      :ok = DesignAssets.record(letterhead, "background")
      template = Templates.ensure_default()

      xml =
        template
        |> Templates.document_of()
        |> Layout.put_background(letterhead)
        |> Layout.to_xml()

      template |> Ecto.Changeset.change(layout_xml: xml) |> Repo.update!()

      json = Backup.export_json()

      {:ok, other} =
        QuantumBilling.Businesses.create(QuantumBilling.AccountsFixtures.owner_fixture(), %{
          name: "Restored Firm"
        })

      {restored_logo, restored_letterhead} =
        Repo.with_business(other, fn ->
          assert {:ok, _counts} = Backup.restore_json(json)

          restored_logo = Settings.get_organization().doc_logo_path
          [%{path: restored_letterhead}] = Repo.all(DesignAssets.DesignAsset)
          Enum.each([restored_logo, restored_letterhead], &remove_upload_on_exit/1)

          for path <- [restored_logo, restored_letterhead] do
            assert String.starts_with?(path, "/uploads/#{other.schema}-")
          end

          assert DesignAssets.owned?(restored_logo)
          assert DesignAssets.owned?(restored_letterhead)

          layouts =
            Repo.all(from t in QuantumBilling.Templates.InvoiceTemplate, select: t.layout_xml)

          assert Enum.any?(layouts, &(&1 =~ restored_letterhead))
          refute Enum.any?(layouts, &(&1 =~ letterhead))

          {restored_logo, restored_letterhead}
        end)

      # The first business removing its images leaves the restored business's.
      assert :ok = Uploads.delete(logo)
      assert :ok = Uploads.delete(letterhead)

      for path <- [restored_logo, restored_letterhead] do
        assert {:ok, _file, "image/png"} = Uploads.locate(Path.basename(path))
      end
    end

    test "restored into the same business keep their paths" do
      logo = store_image()

      {:ok, _} =
        Settings.update_section(
          Settings.get_organization(),
          %{"doc_logo_path" => logo},
          :customization
        )

      assert {:ok, _counts} = Backup.restore_json(Backup.export_json())
      assert Settings.get_organization().doc_logo_path == logo
    end

    test "missing on this server keep their paths" do
      missing = "/uploads/biz_999-#{String.duplicate("ef", 16)}.png"

      data =
        Backup.export_json()
        |> Jason.decode!()
        |> Map.put("organization", %{"doc_logo_path" => missing})

      assert {:ok, _counts} = Backup.restore_json(Jason.encode!(data))
      assert Settings.get_organization().doc_logo_path == missing
    end
  end

  describe "restore_json/1" do
    test "preserves the intended recurring billing day and fills it for older backups" do
      client = client_fixture()

      {:ok, profile} =
        Recurring.create_profile(%{
          title: "Monthly retainer",
          client_id: client.id,
          next_run_date: ~D[2026-01-31],
          auto_send_email: false
        })

      assert {:ok, _invoice} = Recurring.process_profile(profile, ~D[2026-01-31])
      backup = Backup.export_json()
      assert {:ok, _counts} = Backup.restore_json(backup)

      assert %{next_run_date: ~D[2026-02-28], billing_day: 31} =
               Recurring.get_profile!(profile.id)

      legacy_backup =
        backup
        |> Jason.decode!()
        |> Map.update!("recurring_profiles", fn rows ->
          Enum.map(rows, &Map.delete(&1, "billing_day"))
        end)
        |> Jason.encode!()

      assert {:ok, _counts} = Backup.restore_json(legacy_backup)

      assert %{next_run_date: ~D[2026-02-28], billing_day: 28} =
               Recurring.get_profile!(profile.id)
    end

    test "brings back everything it deletes" do
      client = client_fixture()
      invoice = invoice_fixture(client)
      Templates.ensure_default()

      json = Backup.export_json()

      # Wipe the lot, as a fresh machine would be.
      Repo.delete_all(QuantumBilling.Invoices.InvoiceItem)
      Repo.delete_all(Invoice)
      Repo.delete_all(QuantumBilling.Clients.Client)

      assert Invoices.list_invoices() == []

      assert {:ok, counts} = Backup.restore_json(json)

      assert counts.clients == 1
      assert counts.invoices == 1
      assert counts.invoice_items == 1

      [restored] = Invoices.list_invoices()
      assert restored.number == invoice.invoice_number

      restored = Invoices.get_invoice(restored.id)
      assert [item] = restored.items
      assert item.description == "Consulting"
      assert restored.grand_total == invoice.grand_total
      assert restored.client_id
    end

    test "brings back field definitions and the values they hold" do
      owner = QuantumBilling.AccountsFixtures.owner_fixture()
      business = QuantumBilling.Businesses.default!()

      scope =
        QuantumBilling.Accounts.Scope.put_membership(
          QuantumBilling.Accounts.Scope.for_user(owner),
          QuantumBilling.Businesses.get_membership(owner, business.id)
        )

      {:ok, definition} =
        QuantumBilling.CustomFields.create_definition(scope, "client", %{
          "label" => "PO Number",
          "type" => "text"
        })

      {:ok, client} =
        Clients.update_client(client_fixture(), %{"custom_fields" => %{"po_number" => "PO-9"}})

      json = Backup.export_json()

      Repo.delete_all(QuantumBilling.Clients.Client)
      Repo.delete_all(QuantumBilling.CustomFields.FieldDefinition)

      assert {:ok, counts} = Backup.restore_json(json)
      assert counts.field_definitions == 1

      assert [%{key: "po_number", label: "PO Number"}] =
               QuantumBilling.CustomFields.active_definitions("client")

      assert Clients.get_client(client.id).custom_fields == %{"po_number" => "PO-9"}

      # A malformed definition in the file is dropped, not restored.
      tampered =
        json
        |> Jason.decode!()
        |> update_in(["field_definitions"], fn [row] ->
          [row, %{row | "id" => definition.id + 1, "key" => "Bad Key", "type" => "script"}]
        end)
        |> Jason.encode!()

      assert {:ok, %{field_definitions: 1}} = Backup.restore_json(tampered)
    end

    test "a 3.0 file, from before custom fields, restores with empty values" do
      client = client_fixture()
      invoice_fixture(client)

      legacy =
        Backup.export_json()
        |> Jason.decode!()
        |> Map.put("version", "3.0")
        |> Map.delete("field_definitions")
        |> update_in(["clients"], fn rows -> Enum.map(rows, &Map.delete(&1, "custom_fields")) end)
        |> update_in(["invoices"], fn rows -> Enum.map(rows, &Map.delete(&1, "custom_fields")) end)
        |> Jason.encode!()

      assert {:ok, _counts} = Backup.restore_json(legacy)
      assert Clients.get_client(client.id).custom_fields == %{}
    end

    test "a 3.1 file, from before VAT, restores everything as GST" do
      client = client_fixture()
      invoice = invoice_fixture(client)

      drop = fn rows, keys -> Enum.map(rows, &Map.drop(&1, keys)) end

      legacy =
        Backup.export_json()
        |> Jason.decode!()
        |> Map.put("version", "3.1")
        |> Map.delete("tax_rates")
        |> update_in(["clients"], &drop.(&1, ~w(tax_number country)))
        |> update_in(
          ["invoice_items"],
          &drop.(&1, ~w(tax_rate_id tax_rate_bp tax_category tax_name))
        )
        |> update_in(
          ["invoices"],
          &drop.(&1, ~w(tax_regime vat_amount tax_breakdown company_tax_number client_tax_number
                       reverse_charge prices_include_tax round_to_whole_units))
        )
        |> Jason.encode!()

      assert {:ok, %{tax_rates: 0}} = Backup.restore_json(legacy)

      restored = Invoices.get_invoice!(invoice.id)
      assert restored.tax_regime == "gst"
      assert restored.vat_amount == 0
      assert restored.tax_breakdown == []
      assert restored.grand_total == invoice.grand_total
      assert Clients.get_client(client.id).country == "IN"
    end

    test "a VAT business keeps its rates and each line's rate snapshot" do
      owner = QuantumBilling.AccountsFixtures.owner_fixture()
      business = QuantumBilling.Businesses.default!()

      scope =
        QuantumBilling.Accounts.Scope.for_user(owner)
        |> QuantumBilling.Accounts.Scope.put_membership(
          QuantumBilling.Businesses.get_membership(owner, business.id)
        )

      {:ok, _} =
        Settings.update_section(
          Settings.get_organization(),
          %{"tax_regime" => "vat", "vat_country" => "AE", "vat_number" => "100123456700003"},
          :tax
        )

      {:ok, _rates} = QuantumBilling.TaxRates.ensure_presets(scope, "AE")
      standard = QuantumBilling.TaxRates.default_rate()

      {:ok, invoice} =
        Invoices.create_invoice(%{
          "invoice_date" => "2026-11-02",
          "client_name" => "Gulf Trading LLC",
          "client_tax_number" => "100200300400003",
          "reverse_charge" => "false",
          "items" => %{
            "0" => %{
              "description" => "Consulting",
              "quantity" => "1",
              "rate" => "1000",
              "tax_rate_id" => to_string(standard.id)
            }
          }
        })

      json = Backup.export_json()

      assert {:ok, counts} = Backup.restore_json(json)
      assert counts.tax_rates == 4

      restored = Invoices.get_invoice!(invoice.id)
      assert restored.tax_regime == "vat"
      assert restored.vat_amount == 5_000
      assert restored.client_tax_number == "100200300400003"
      assert [%{"rate_bp" => 500, "tax" => 5_000}] = restored.tax_breakdown
      assert [%{tax_rate_id: id, tax_rate_bp: 500, tax_name: "Standard 5%"}] = restored.items
      assert id == standard.id
      assert QuantumBilling.TaxRates.default_rate().id == standard.id
      assert Settings.get_organization().tax_regime == "vat"
    end

    test "brings back compliance tasks, without saying who made them" do
      user = QuantumBilling.AccountsFixtures.user_fixture()

      task =
        Repo.insert!(%Task{
          title: "Renew licence",
          notes: "Ask the accountant",
          category: "other",
          kind: "reminder",
          due_date: ~D[2026-11-20],
          remind_days_before: 3,
          repeat: "monthly",
          repeat_scheduled_at: ~U[2026-11-20 00:00:00Z],
          created_by_id: user.id
        })

      json = Backup.export_json()
      Repo.delete_all(Task)

      assert {:ok, counts} = Backup.restore_json(json)
      assert counts.compliance_tasks == 1

      restored = Repo.get!(Task, task.id)
      assert restored.title == "Renew licence"
      assert restored.kind == "reminder"
      assert restored.remind_days_before == 3
      assert restored.repeat_scheduled_at == task.repeat_scheduled_at
      assert restored.created_by_id == nil
    end

    test "brings back returns marked filed, without saying who marked them" do
      user = QuantumBilling.AccountsFixtures.user_fixture()

      filing =
        Repo.insert!(%Filing{
          type: "GSTR-3B",
          period_key: "042026",
          filed_on: ~D[2026-05-19],
          arn: "AA2705261234567",
          note: "Filed by the accountant",
          user_id: user.id
        })

      json = Backup.export_json()
      Repo.delete_all(Filing)

      assert {:ok, counts} = Backup.restore_json(json)
      assert counts.compliance_filings == 1

      restored = Repo.get!(Filing, filing.id)
      assert {restored.type, restored.period_key} == {"GSTR-3B", "042026"}
      assert restored.filed_on == ~D[2026-05-19]
      assert restored.arn == "AA2705261234567"
      assert restored.note == "Filed by the accountant"
      assert restored.user_id == nil
    end

    test "calendar logins stay out of the file, and survive a restore" do
      secret = "calendar-password-not-real"

      connection =
        Repo.insert!(%Connection{
          provider: "caldav",
          secret: secret,
          username: "calendar-login-name",
          url: "https://calendar.example.com/dav/"
        })

      json = Backup.export_json()

      refute json =~ secret
      refute json =~ "calendar-login-name"
      refute json =~ "calendar_connections"

      assert {:ok, _counts} = Backup.restore_json(json)
      assert Repo.get!(Connection, connection.id).secret == secret
    end

    # What is in the Bin is still data the business holds. A restore that
    # dropped `deleted_at` would put every deleted invoice back on the books.
    test "what was in the Bin is still in the Bin afterwards" do
      client = client_fixture()
      kept = invoice_fixture(client)
      {:ok, binned} = client |> invoice_fixture() |> Invoices.delete_invoice()

      {:ok, profile} =
        Recurring.create_profile(%{
          title: "Monthly Retainer",
          frequency: "Monthly",
          next_run_date: Date.utc_today(),
          client_id: client.id,
          auto_send_email: false
        })

      {:ok, binned_profile} = Recurring.delete_profile(profile)

      json = Backup.export_json()

      # Emptied between the export and the restore, so that what comes back
      # can only have come from the file.
      {:ok, _restored} = Invoices.restore_invoice(binned)
      {:ok, _restored} = Recurring.restore_profile(binned_profile)
      assert Invoices.list_deleted_invoices() == []

      assert {:ok, counts} = Backup.restore_json(json)
      assert counts.invoices == 2

      assert [%{id: kept_id}] = Invoices.list_invoices()
      assert kept_id == kept.id

      assert [%Invoice{id: binned_id, deleted_at: deleted_at}] = Invoices.list_deleted_invoices()
      assert binned_id == binned.id
      assert deleted_at == binned.deleted_at

      assert Recurring.list_profiles() == []
      assert [%{id: profile_id}] = Recurring.list_deleted_profiles()
      assert profile_id == profile.id
      assert Recurring.due_profiles() == []
    end

    # The same for clients and e-way bills in the Bin.
    test "a client and an e-way bill that were in the Bin are still in it afterwards" do
      kept = client_fixture()

      {:ok, binned_client} =
        %{client_type: "Unregistered", name: "Old Customer", gstin: nil}
        |> client_fixture()
        |> Clients.delete_client()

      {:ok, bill} =
        EWayBills.generate_e_way_bill(invoice_fixture(kept), %{
          "distance_km" => "180",
          "vehicle_number" => "MH04CD5678"
        })

      {:ok, binned_bill} = EWayBills.delete_e_way_bill(bill)

      json = Backup.export_json()

      # Emptied between the export and the restore, so that what comes back
      # can only have come from the file.
      {:ok, _restored} = Clients.restore_client(binned_client)
      {:ok, _restored} = EWayBills.restore_e_way_bill(binned_bill)
      assert Clients.list_deleted_clients() == []
      assert EWayBills.list_deleted_e_way_bills() == []

      assert {:ok, _counts} = Backup.restore_json(json)

      assert Enum.map(Clients.list_clients(), & &1.id) == [kept.id]
      assert [%{id: client_id, deleted_at: client_deleted_at}] = Clients.list_deleted_clients()
      assert client_id == binned_client.id
      assert client_deleted_at == binned_client.deleted_at

      assert EWayBills.list_e_way_bills() == []
      assert [%{id: bill_id, deleted_at: bill_deleted_at}] = EWayBills.list_deleted_e_way_bills()
      assert bill_id == bill.id
      assert bill_deleted_at == binned_bill.deleted_at
      assert EWayBills.live_bill_for_invoice(bill.invoice_id) == nil
    end

    test "restores settings without clobbering credentials that are not in the file" do
      {:ok, _organization} =
        Settings.update_section(
          Settings.get_organization(),
          %{"company_name" => "Acme Exports", "gstin" => "27AAACA1234A1Z5"},
          :general
        )

      json = Backup.export_json()

      {:ok, _organization} =
        Settings.update_section(
          Settings.get_organization(),
          %{"company_name" => "Something Else"},
          :general
        )

      assert {:ok, _counts} = Backup.restore_json(json)
      assert Settings.get_organization().company_name == "Acme Exports"
    end

    test "a later insert does not collide with restored ids" do
      client = client_fixture()
      invoice_fixture(client)
      json = Backup.export_json()

      Repo.delete_all(QuantumBilling.Invoices.InvoiceItem)
      Repo.delete_all(Invoice)
      Repo.delete_all(QuantumBilling.Clients.Client)

      assert {:ok, _counts} = Backup.restore_json(json)

      # Rows keep their original ids, so the sequences have to be moved past
      # them or the next insert fails on the primary key.
      assert %{id: id} = client_fixture(%{name: "Globex", gstin: "27AAACN1234C1ZP"})
      assert is_integer(id)
    end

    test "refuses a file that is not a backup, changing nothing" do
      client = client_fixture()
      invoice_fixture(client)

      assert {:error, message} = Backup.restore_json("{}")
      assert message =~ "not a QuantumBilling backup"

      assert {:error, message} = Backup.restore_json("not json at all")
      assert message =~ "not valid JSON"

      assert {:error, message} = Backup.restore_json(~s({"version":"1.0"}))
      assert message =~ "cannot be restored"

      # Nothing was deleted on the way to any of those errors.
      assert length(Invoices.list_invoices()) == 1
      assert length(Clients.list_clients()) == 1
    end

    test "restores a 2.0 file, moving its invoice e-way bill columns into rows" do
      client = client_fixture()
      invoice = invoice_fixture(client)

      # A 2.0 export kept the bill on the invoice; users still hold these files.
      legacy =
        Backup.export_json()
        |> Jason.decode!()
        |> Map.put("version", "2.0")
        |> Map.delete("e_way_bills")
        |> Map.delete("e_way_bill_part_b_updates")
        |> update_in(["invoices"], fn [row] ->
          [
            Map.merge(row, %{
              "ewb_number" => "391000123456",
              "ewb_date" => "2026-03-01",
              "ewb_valid_until" => "2026-03-03T00:00:00",
              "distance_km" => 320,
              "mode_of_transport" => "Road",
              "vehicle_number" => "MH12AB1234",
              "transporter_id" => "27AAACG1234A1ZP",
              "transporter_name" => "Blue Dart"
            })
          ]
        end)
        |> Jason.encode!()

      assert {:ok, counts} = Backup.restore_json(legacy)
      assert counts.e_way_bills == 1

      assert [bill] = Repo.all(QuantumBilling.EWayBills.EWayBill)
      assert bill.ewb_number == "391000123456"
      assert bill.distance_km == 320
      assert bill.vehicle_number == "MH12AB1234"
      assert bill.transporter_name == "Blue Dart"
      assert bill.status == "Active"
      assert bill.invoice_id == invoice.id
      assert bill.valid_until == ~N[2026-03-02 18:30:00]
      # Nothing in a 2.0 file says how the bill was issued.
      assert bill.portal_mode == "demo"
    end

    test "keeps the portal mode, and infers it for files written before it was recorded" do
      client = client_fixture()
      invoice = invoice_fixture(client)
      {:ok, _bill} = QuantumBilling.EWayBills.generate_e_way_bill(invoice, %{})

      Repo.update!(
        Ecto.Changeset.change(invoice,
          irn: String.duplicate("a", 64),
          signed_invoice: "MOCK_SIGNED_JWT_x",
          irn_mode: "demo"
        )
      )

      # Round trip.
      assert {:ok, _counts} = Backup.restore_json(Backup.export_json())
      assert Repo.get!(Invoice, invoice.id).irn_mode == "demo"
      assert [%{portal_mode: "demo"}] = Repo.all(QuantumBilling.EWayBills.EWayBill)

      # An older 3.0 file, without either field.
      older =
        Backup.export_json()
        |> Jason.decode!()
        |> update_in(["invoices"], fn rows -> Enum.map(rows, &Map.delete(&1, "irn_mode")) end)
        |> update_in(["e_way_bills"], fn rows ->
          Enum.map(rows, &Map.delete(&1, "portal_mode"))
        end)
        |> Jason.encode!()

      assert {:ok, _counts} = Backup.restore_json(older)
      assert Repo.get!(Invoice, invoice.id).irn_mode == "demo"
      assert [%{portal_mode: "demo"}] = Repo.all(QuantumBilling.EWayBills.EWayBill)
    end

    test "restores a 2.1 file, reading its whole-rupee amounts as paise" do
      client = client_fixture(%{credit_limit: "50000"})
      invoice = invoice_fixture(client)

      # 2.1 held whole rupees and whole-number quantities.
      to_rupees = fn row, fields ->
        Enum.reduce(fields, row, fn field, acc ->
          Map.update(acc, field, nil, &(&1 && div(&1, 100)))
        end)
      end

      legacy =
        Backup.export_json()
        |> Jason.decode!()
        |> Map.put("version", "2.1")
        |> update_in(["invoices"], fn rows ->
          Enum.map(
            rows,
            &to_rupees.(&1, ~w(taxable_value cgst_amount sgst_amount igst_amount
                               cess_amount round_off grand_total))
          )
        end)
        |> update_in(["invoice_items"], fn rows ->
          Enum.map(rows, &(&1 |> to_rupees.(~w(rate amount)) |> Map.put("quantity", 2)))
        end)
        |> update_in(["clients"], fn rows ->
          Enum.map(rows, &to_rupees.(&1, ~w(credit_limit opening_balance outstanding)))
        end)
        |> update_in(["organization"], &(&1 && to_rupees.(&1, ~w(ewb_threshold_value))))
        |> Jason.encode!()

      assert {:ok, _counts} = Backup.restore_json(legacy)

      restored = Invoices.get_invoice!(invoice.id)
      assert restored.grand_total == invoice.grand_total
      assert restored.taxable_value == 1_000_000
      assert [%{rate: 500_000, amount: 1_000_000} = item] = restored.items
      assert Decimal.equal?(item.quantity, 2)
      assert Clients.get_client!(client.id).credit_limit == 5_000_000
      assert Settings.get_organization().ewb_threshold_value == 5_000_000
    end

    test "a 2.0 file with no e-way bill on its invoices restores no bills" do
      client = client_fixture()
      invoice_fixture(client)

      legacy =
        Backup.export_json()
        |> Jason.decode!()
        |> Map.put("version", "2.0")
        |> Map.delete("e_way_bills")
        |> Jason.encode!()

      assert {:ok, counts} = Backup.restore_json(legacy)
      assert counts.e_way_bills == 0
      assert counts.invoices == 1
    end

    test "a corrupt row aborts the restore instead of half-applying it" do
      client = client_fixture()
      invoice_fixture(client)

      corrupt =
        Backup.export_json()
        |> Jason.decode!()
        |> put_in(["invoices"], [%{"id" => 1, "invoice_date" => "not-a-date"}])
        |> Jason.encode!()

      assert {:error, message} = Backup.restore_json(corrupt)
      assert message =~ "invoice_date"

      # The transaction rolled back, so the data that was there is still there.
      assert length(Invoices.list_invoices()) == 1
    end
  end

  describe "stream_json/2" do
    test "produces the same document export_json/0 does" do
      client = client_fixture()
      invoice_fixture(client)

      {:ok, iodata} = Backup.stream_json(fn chunk, acc -> [acc | chunk] end, [])

      streamed = iodata |> IO.iodata_to_binary() |> Jason.decode!()
      whole = Backup.export_json() |> Jason.decode!()

      # `generated_at` is the moment of the call, so it is the one field the
      # two are entitled to disagree on.
      assert Map.delete(streamed, "generated_at") == Map.delete(whole, "generated_at")
    end

    test "emits the file in pieces, starting before the data is gathered" do
      client = client_fixture()
      for _ <- 1..25, do: invoice_fixture(client)

      {:ok, chunks} =
        Backup.stream_json(fn chunk, acc -> [IO.iodata_to_binary(chunk) | acc] end, [])

      chunks = Enum.reverse(chunks)

      # Streamed: the download starts on the first chunk and is never held in memory whole.
      assert length(chunks) > 25
      assert hd(chunks) =~ ~s("version":"3.5")

      document = chunks |> Enum.join() |> Jason.decode!()
      assert length(document["invoices"]) == 25
    end

    test "is valid JSON for an empty database" do
      Repo.delete_all(QuantumBilling.Invoices.InvoiceItem)
      Repo.delete_all(Invoice)
      Repo.delete_all(QuantumBilling.Clients.Client)

      # An empty section is `[]`, not a stray comma — the separator handling is
      # what usually gets this wrong.
      document = Backup.export_json() |> Jason.decode!()

      assert document["clients"] == []
      assert document["invoices"] == []
      assert document["invoice_items"] == []
    end
  end

  describe "restore_json/1 at volume" do
    test "inserts in batches rather than one statement per section" do
      client = client_fixture()
      # Enough rows to cross an insert_all batch boundary (Postgres caps parameters at 65,535).
      for _ <- 1..120, do: invoice_fixture(client)

      json = Backup.export_json()

      Repo.delete_all(QuantumBilling.Invoices.InvoiceItem)
      Repo.delete_all(Invoice)
      Repo.delete_all(QuantumBilling.Clients.Client)

      assert {:ok, counts} = Backup.restore_json(json)

      assert counts.invoices == 120
      assert counts.invoice_items == 120
      assert Repo.aggregate(Invoice, :count, :id) == 120
    end
  end

  describe "restore preview" do
    test "preflight reads business data without writing rows or upload files" do
      client_fixture()
      json = Backup.export_json()
      before_clients = Repo.aggregate(QuantumBilling.Clients.Client, :count, :id)
      before_audit = Repo.aggregate(QuantumBilling.Audit.AuditLog, :count, :id)
      upload_dir = System.get_env("UPLOADS_DIR") || "priv/static/uploads"
      before_files = if File.dir?(upload_dir), do: Enum.sort(File.ls!(upload_dir)), else: []

      assert {:ok, plan} = Backup.preview_json(json)
      assert plan.source_version == "3.5"
      assert plan.incoming.clients == 1
      assert plan.replaced.clients == before_clients
      assert plan.digest == :crypto.hash(:sha256, json) |> Base.encode16(case: :lower)
      assert Repo.aggregate(QuantumBilling.Clients.Client, :count, :id) == before_clients
      assert Repo.aggregate(QuantumBilling.Audit.AuditLog, :count, :id) == before_audit

      assert if(File.dir?(upload_dir), do: Enum.sort(File.ls!(upload_dir)), else: []) ==
               before_files
    end

    test "diagnoses duplicate IDs, bad types and broken references by field" do
      client = client_fixture()
      json = Backup.export_json() |> Jason.decode!()
      duplicate = Map.update!(json, "clients", fn rows -> rows ++ rows end)

      assert {:error, {:invalid_backup, diagnostics}} =
               Backup.preview_json(Jason.encode!(duplicate))

      assert Enum.any?(diagnostics, &String.contains?(&1, "clients.id: duplicate"))

      bad = json |> put_in(["clients", Access.at(0), "credit_limit"], "not-money")
      assert {:error, {:invalid_backup, diagnostics}} = Backup.preview_json(Jason.encode!(bad))
      assert Enum.any?(diagnostics, &String.contains?(&1, "clients[1].credit_limit"))
      assert Clients.get_client(client.id)
    end

    test "confirmation is bound to the exact bytes" do
      client_fixture()
      json = Backup.export_json()
      assert {:ok, %{digest: digest}} = Backup.preview_json(json)
      assert {:error, _} = Backup.restore_confirmed_json(json <> " ", digest)
      assert {:ok, %{clients: 1}} = Backup.restore_confirmed_json(json, digest)
    end
  end

  describe "bank statements and transactions" do
    test "export and restore round-trip preserves statements, transactions, invoice links, and sequences" do
      owner = QuantumBilling.AccountsFixtures.owner_fixture()
      business = QuantumBilling.Businesses.default!()

      scope =
        owner
        |> QuantumBilling.Accounts.Scope.for_user()
        |> QuantumBilling.Accounts.Scope.put_membership(
          QuantumBilling.Businesses.get_membership(owner, business.id)
        )

      invoice = invoice_fixture(client_fixture())

      {:ok, statement} =
        QuantumBilling.Banking.create_statement(
          scope,
          %{
            filename: "hdfc-march.csv",
            account_label: "HDFC Operating",
            account_last4: "4321",
            bank_name: "HDFC Bank",
            currency: "INR"
          },
          %{
            file_fingerprint:
              QuantumBilling.Banking.BankStatement.file_fingerprint("backup-stmt"),
            status: "partially_reconciled",
            total_rows: 2,
            imported_rows: 2,
            duplicate_rows: 0
          }
        )

      {:ok, matched_tx} =
        QuantumBilling.Banking.create_transaction(
          scope,
          statement,
          %{
            transaction_date: ~D[2026-03-05],
            description: "NEFT Acme Corp",
            reference: "UTR998877",
            amount: invoice.grand_total,
            direction: "credit",
            currency: "INR"
          },
          %{
            status: "matched",
            matched_invoice_id: invoice.id,
            confirmed_by_id: owner.id,
            confirmed_at: DateTime.utc_now(:second)
          }
        )

      {:ok, unmatched_tx} =
        QuantumBilling.Banking.create_transaction(
          scope,
          statement,
          %{
            transaction_date: ~D[2026-03-06],
            description: "Bank Charges",
            amount: 500,
            direction: "debit",
            currency: "INR"
          }
        )

      json = Backup.export_json()
      data = Jason.decode!(json)

      assert [%{"filename" => "hdfc-march.csv"}] = data["bank_statements"]
      assert length(data["bank_transactions"]) == 2
      refute Enum.any?(data["bank_statements"], &Map.has_key?(&1, "imported_by_id"))
      refute Enum.any?(data["bank_transactions"], &Map.has_key?(&1, "confirmed_by_id"))

      assert {:ok, %{bank_statements: 1, bank_transactions: 2}} = Backup.restore_json(json)

      restored_stmt = QuantumBilling.Banking.get_statement(scope, statement.id)
      assert {:ok, restored_stmt} = restored_stmt
      assert restored_stmt.filename == "hdfc-march.csv"
      assert restored_stmt.status == "partially_reconciled"
      assert restored_stmt.account_key == "hdfc bank:4321"

      assert {:ok, restored_matched} =
               QuantumBilling.Banking.get_transaction(scope, matched_tx.id)

      assert restored_matched.status == "matched"
      assert restored_matched.matched_invoice_id == invoice.id
      assert restored_matched.confirmed_by_id == nil
      assert restored_matched.confirmed_at == matched_tx.confirmed_at

      assert {:ok, restored_unmatched} =
               QuantumBilling.Banking.get_transaction(scope, unmatched_tx.id)

      assert restored_unmatched.status == "unmatched"
      assert restored_unmatched.direction == "debit"

      # Sequences moved past restored IDs.
      {:ok, fresh_stmt} =
        QuantumBilling.Banking.create_statement(
          scope,
          %{filename: "after-restore.csv", currency: "INR"},
          %{
            file_fingerprint:
              QuantumBilling.Banking.BankStatement.file_fingerprint("after-restore")
          }
        )

      assert fresh_stmt.id > statement.id
    end

    test "restores legacy 3.4 backup payloads that omit bank_statements and bank_transactions" do
      client_fixture()

      legacy_json =
        Backup.export_json()
        |> Jason.decode!()
        |> Map.put("version", "3.4")
        |> Map.drop(["bank_statements", "bank_transactions"])
        |> Jason.encode!()

      assert {:ok, %{bank_statements: 0, bank_transactions: 0}} =
               Backup.restore_json(legacy_json)
    end
  end
end
