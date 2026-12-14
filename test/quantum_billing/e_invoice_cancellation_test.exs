defmodule QuantumBilling.EInvoiceCancellationTest do
  use QuantumBilling.DataCase, async: false

  alias QuantumBilling.Audit
  alias QuantumBilling.EInvoice.IRPClient
  alias QuantumBilling.Invoices
  alias QuantumBilling.Invoices.Invoice

  setup do
    {:ok, _} =
      QuantumBilling.Settings.update_section(
        QuantumBilling.Settings.get_organization(),
        %{
          "company_name" => "Acme Solutions Pvt Ltd",
          "gstin" => "27AABCU9603R1ZM",
          "state" => "Maharashtra (27)",
          "city" => "Mumbai",
          "pincode" => "400001",
          "address" => "123 Business Park, Andheri East, Mumbai"
        },
        :general
      )

    # live?/0 reads these; each test sets what it needs and gets the old values back.
    saved = Map.new(~w(IRP_CLIENT_ID IRP_CLIENT_SECRET IRP_SANDBOX), &{&1, System.get_env(&1)})

    on_exit(fn ->
      Enum.each(saved, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end)

    System.put_env("IRP_SANDBOX", "true")
    :ok
  end

  defp register_irn(invoice, mode, ack_date \\ DateTime.utc_now()) do
    {:ok, registered} =
      invoice
      |> Ecto.Changeset.change(%{
        status: "E-Invoice Generated",
        irn: "9876543210abcdef9876543210abcdef9876543210abcdef9876543210abcdef",
        ack_number: "1234567890",
        ack_date: DateTime.truncate(ack_date, :second),
        irn_mode: mode
      })
      |> QuantumBilling.Repo.update()

    registered
  end

  defp create_test_invoice(overrides \\ %{}) do
    attrs =
      Map.merge(
        %{
          "invoice_date" => "2026-03-01",
          "due_date" => "2026-03-15",
          "payment_terms" => "Net 15 Days",
          "place_of_supply" => "Maharashtra (27)",
          "client_name" => "Test Buyer Pvt Ltd",
          "client_gstin" => "27AAACB2212R1ZU",
          "client_email" => "buyer@example.com",
          "client_billing_address" => "456 Market St, Mumbai",
          "items" => %{
            "0" => %{
              "description" => "Consulting Services",
              "hsn_sac" => "998311",
              "quantity" => "1",
              "unit" => "Nos",
              "rate" => "10000",
              "tax_rate" => "18",
              "position" => "0"
            }
          }
        },
        overrides
      )

    {:ok, invoice} = Invoices.create_invoice(attrs)
    invoice
  end

  describe "Invoice.within_24_hour_irn_window?/1" do
    test "returns true when within 24 hours of ack_date" do
      recent = %Invoice{ack_date: DateTime.add(DateTime.utc_now(), -3600, :second)}
      assert Invoice.within_24_hour_irn_window?(recent)
    end

    test "returns false when ack_date is older than 24 hours" do
      expired = %Invoice{ack_date: DateTime.add(DateTime.utc_now(), -90_000, :second)}
      refute Invoice.within_24_hour_irn_window?(expired)
    end

    test "returns false when ack_date is nil" do
      no_ack = %Invoice{ack_date: nil}
      refute Invoice.within_24_hour_irn_window?(no_ack)
    end
  end

  describe "Invoices.cancel_e_invoice/4" do
    test "cancels e-invoice within 24-hour statutory window and saves metadata" do
      invoice = create_test_invoice()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      # Simulate an invoice with an active IRN registered 2 hours ago
      {:ok, registered} =
        invoice
        |> Ecto.Changeset.change(%{
          status: "E-Invoice Generated",
          irn: "9876543210abcdef9876543210abcdef9876543210abcdef9876543210abcdef",
          ack_number: "1234567890",
          ack_date: DateTime.add(now, -7200, :second),
          irn_mode: "demo"
        })
        |> QuantumBilling.Repo.update()

      assert {:ok, cancelled} =
               Invoices.cancel_e_invoice(registered, "2", "Clerical data entry mistake")

      assert cancelled.status == "Cancelled"
      assert cancelled.irn_cancellation_reason == "2"
      assert cancelled.irn_cancellation_remarks == "Clerical data entry mistake"
      assert %DateTime{} = cancelled.irn_cancelled_at
      assert Invoice.irn_cancelled?(cancelled)
    end

    test "refuses cancellation when statutory 24-hour window has expired" do
      invoice = create_test_invoice()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      # Registered 25 hours ago
      {:ok, registered} =
        invoice
        |> Ecto.Changeset.change(%{
          status: "E-Invoice Generated",
          irn: "9876543210abcdef9876543210abcdef9876543210abcdef9876543210abcdef",
          ack_number: "1234567890",
          ack_date: DateTime.add(now, -25 * 3600, :second),
          irn_mode: "demo"
        })
        |> QuantumBilling.Repo.update()

      assert {:error, :statutory_window_expired} =
               Invoices.cancel_e_invoice(registered, "1", "Duplicate")
    end

    test "refuses cancellation when invoice has no IRN" do
      invoice = create_test_invoice()
      assert {:error, :no_irn} = Invoices.cancel_e_invoice(invoice, "1", "Duplicate")
    end

    test "refuses cancellation when invoice is already cancelled" do
      invoice = create_test_invoice()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      {:ok, registered} =
        invoice
        |> Ecto.Changeset.change(%{
          status: "Cancelled",
          irn: "9876543210abcdef9876543210abcdef9876543210abcdef9876543210abcdef",
          ack_number: "1234567890",
          ack_date: now
        })
        |> QuantumBilling.Repo.update()

      assert {:error, :already_cancelled} =
               Invoices.cancel_e_invoice(registered, "1", "Duplicate")
    end

    test "refuses cancellation when remarks exceed 100 characters" do
      invoice = create_test_invoice()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      {:ok, registered} =
        invoice
        |> Ecto.Changeset.change(%{
          status: "E-Invoice Generated",
          irn: "9876543210abcdef9876543210abcdef9876543210abcdef9876543210abcdef",
          ack_number: "1234567890",
          ack_date: now,
          irn_mode: "demo"
        })
        |> QuantumBilling.Repo.update()

      long_remarks = String.duplicate("a", 101)

      assert {:error, :cancellation_remarks_too_long} =
               Invoices.cancel_e_invoice(registered, "1", long_remarks)
    end

    test "refuses cancellation when remarks are blank" do
      invoice = create_test_invoice()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      {:ok, registered} =
        invoice
        |> Ecto.Changeset.change(%{
          status: "E-Invoice Generated",
          irn: "9876543210abcdef9876543210abcdef9876543210abcdef9876543210abcdef",
          ack_number: "1234567890",
          ack_date: now,
          irn_mode: "demo"
        })
        |> QuantumBilling.Repo.update()

      assert {:error, :blank_cancellation_remarks} =
               Invoices.cancel_e_invoice(registered, "1", "   ")
    end

    test "refuses cancellation when reason code is invalid" do
      invoice = create_test_invoice()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      {:ok, registered} =
        invoice
        |> Ecto.Changeset.change(%{
          status: "E-Invoice Generated",
          irn: "9876543210abcdef9876543210abcdef9876543210abcdef9876543210abcdef",
          ack_number: "1234567890",
          ack_date: now,
          irn_mode: "demo"
        })
        |> QuantumBilling.Repo.update()

      assert {:error, :invalid_cancellation_reason} =
               Invoices.cancel_e_invoice(registered, "99", "Invalid reason")
    end

    test "refuses live IRN cancellation when live mode credentials are unavailable" do
      invoice = create_test_invoice()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      {:ok, registered} =
        invoice
        |> Ecto.Changeset.change(%{
          status: "E-Invoice Generated",
          irn: "9876543210abcdef9876543210abcdef9876543210abcdef9876543210abcdef",
          ack_number: "1234567890",
          ack_date: now,
          irn_mode: "live"
        })
        |> QuantumBilling.Repo.update()

      # In test environment, live?() is false (sandbox mode)
      assert {:error, :live_cancellation_unavailable} =
               Invoices.cancel_e_invoice(registered, "1", "Duplicate entry")
    end

    test "cancels a live IRN on the IRP and records who did it" do
      System.put_env("IRP_CLIENT_ID", "id")
      System.put_env("IRP_CLIENT_SECRET", "secret")
      System.put_env("IRP_SANDBOX", "false")

      registered = create_test_invoice() |> register_irn("live")
      test_pid = self()

      Req.Test.stub(IRPClient, fn conn ->
        send(test_pid, {:gstin_header, Plug.Conn.get_req_header(conn, "gstin")})

        Req.Test.json(conn, %{
          "status" => "1",
          "data" => %{"Irn" => registered.irn, "CancelDate" => "2026-03-01 15:30:00"}
        })
      end)

      user = QuantumBilling.AccountsFixtures.user_fixture()

      assert {:ok, cancelled} =
               Invoices.cancel_e_invoice(registered, "3", "Order cancelled", user_id: user.id)

      assert_received {:gstin_header, ["27AABCU9603R1ZM"]}
      assert cancelled.status == "Cancelled"
      assert cancelled.irn_cancelled_at == ~U[2026-03-01 10:00:00Z]

      assert %{user_id: user_id, details: %{"reason" => "Order Cancelled"}} =
               QuantumBilling.Repo.get_by!(Audit.AuditLog,
                 action: "invoice_irn_cancelled",
                 resource_id: to_string(registered.id)
               )

      assert user_id == user.id
    end

    test "refuses a live IRN when the IRP rejects it, and leaves the invoice as it was" do
      System.put_env("IRP_CLIENT_ID", "id")
      System.put_env("IRP_CLIENT_SECRET", "secret")
      System.put_env("IRP_SANDBOX", "false")

      registered = create_test_invoice() |> register_irn("live")

      Req.Test.stub(IRPClient, fn conn ->
        Req.Test.json(conn, %{
          "status" => "0",
          "error" => [%{"ErrorCode" => "9999", "ErrorMessage" => "Invoice is not active"}]
        })
      end)

      assert {:error, message} = Invoices.cancel_e_invoice(registered, "1", "Duplicate")
      assert message =~ "Invoice is not active"

      reloaded = Invoices.get_invoice!(registered.id)
      assert reloaded.status == "E-Invoice Generated"
      refute Invoice.irn_cancelled?(reloaded)
    end
  end
end
