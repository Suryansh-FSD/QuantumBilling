defmodule QuantumBilling.EInvoice.IRPClientTest do
  # Not async: live?/0 tests set IRP_* variables, which every process reads.
  use QuantumBilling.DataCase, async: false

  alias QuantumBilling.EInvoice.IRPClient
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Invoices.InvoiceItem
  alias QuantumBilling.Settings

  @gstin "27AABCA1234A1Z5"

  # Sets IRP_* for the test and puts back what was there before.
  defp keep_irp_env(_context) do
    saved = Map.new(~w(IRP_CLIENT_ID IRP_CLIENT_SECRET IRP_SANDBOX), &{&1, System.get_env(&1)})

    on_exit(fn ->
      Enum.each(saved, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end)
  end

  defp go_live(_context) do
    System.put_env("IRP_CLIENT_ID", "id")
    System.put_env("IRP_CLIENT_SECRET", "secret")
    System.put_env("IRP_SANDBOX", "false")

    {:ok, _organization} =
      Settings.update_section(
        Settings.ensure_organization(),
        %{
          "company_name" => "Acme Traders Private Limited",
          "address" => "221B Example Street",
          "city" => "Mumbai",
          "pincode" => "400001",
          "gstin" => @gstin,
          "pan" => "AABCA1234A",
          "state" => "Maharashtra (27)"
        },
        :general
      )

    :ok
  end

  defp live_invoice(company_gstin) do
    %Invoice{
      invoice_number: "INV-9902",
      invoice_date: ~D[2026-03-01],
      company_gstin: company_gstin,
      client_name: "Northwind Traders",
      client_gstin: "29AAACI4166L1ZB",
      place_of_supply: "Karnataka (29)",
      taxable_value: 100_000,
      igst_amount: 18_000,
      grand_total: 118_000,
      total_items: 1,
      items: [
        %InvoiceItem{
          position: 1,
          description: "Design retainer",
          hsn_sac: "998314",
          quantity: 1,
          unit: "Nos",
          rate: 100_000,
          tax_rate: 18,
          amount: 100_000
        }
      ]
    }
  end

  defp live_irn_invoice(gstin),
    do: %{live_invoice(gstin) | irn: String.duplicate("a", 64), irn_mode: "live"}

  defp refuse_requests do
    Req.Test.stub(IRPClient, fn _conn -> flunk("no request should reach the IRP") end)
  end

  test "generate_irn/2 simulates realistic IRP response in sandbox mode" do
    invoice = %Invoice{
      invoice_number: "INV-9901",
      company_gstin: "27AABCU9603R1ZM",
      client_gstin: "29AAACI4166L1ZB",
      grand_total: 118_000,
      total_items: 1,
      invoice_date: ~D[2026-03-01],
      items: [%{hsn_sac: "998314"}]
    }

    assert {:ok, result} = IRPClient.generate_irn(invoice, force_sandbox: true)
    assert is_binary(result.irn)
    assert byte_size(result.irn) == 64
    assert is_binary(result.ack_no)
    assert %DateTime{} = result.ack_date
    assert is_binary(result.signed_qr_code)
    assert result.mode == "demo"
  end

  test "cancel_irn/3 cancels a demo IRN locally, without calling the IRP" do
    refuse_requests()
    irn = String.duplicate("d", 64)
    invoice = %{live_invoice(nil) | irn: irn, irn_mode: "demo"}

    assert {:ok, %{irn: ^irn, cancel_date: %DateTime{}}} =
             IRPClient.cancel_irn(invoice, "2", "Data entry mistake")
  end

  test "cancel_irn/3 refuses a live IRN while this server isn't connected to the IRP" do
    refuse_requests()
    invoice = %{live_invoice(@gstin) | irn: String.duplicate("l", 64), irn_mode: "live"}

    assert {:error, :live_cancellation_unavailable} =
             IRPClient.cancel_irn(invoice, "2", "Data entry mistake")
  end

  test "generate_irn/2 still simulates an invoice issued without a GSTIN" do
    assert {:ok, %{mode: "demo"}} = IRPClient.generate_irn(live_invoice(nil), force_sandbox: true)
  end

  describe "generate_irn/2 in live mode" do
    setup [:keep_irp_env, :go_live]

    test "refuses an invoice issued without a GSTIN, and sends nothing" do
      refuse_requests()

      assert {:error, message} = IRPClient.generate_irn(live_invoice(nil))
      assert message =~ "issued without your GSTIN"
    end

    test "refuses an invoice whose saved GSTIN is not valid, and sends nothing" do
      refuse_requests()

      assert {:error, message} = IRPClient.generate_irn(live_invoice("NOT-A-GSTIN"))
      assert message =~ "issued without your GSTIN"
    end

    test "refuses an invoice issued under a GSTIN Settings no longer holds" do
      refuse_requests()

      assert {:error, message} = IRPClient.generate_irn(live_invoice("29AAACI4166L1ZB"))
      assert message =~ "issued under GSTIN 29AAACI4166L1ZB"
      assert message =~ @gstin
    end

    test "requests the IRN under the invoice's own GSTIN" do
      test_pid = self()

      Req.Test.stub(IRPClient, fn conn ->
        send(test_pid, {:gstin_header, Plug.Conn.get_req_header(conn, "gstin")})

        Req.Test.json(conn, %{
          "status" => "1",
          "data" => %{
            "Irn" => String.duplicate("a", 64),
            "AckNo" => 112_010_000_000_001,
            "AckDt" => "2026-03-01T10:00:00Z",
            "SignedQRCode" => "qr",
            "SignedInvoice" => "jwt"
          }
        })
      end)

      assert {:ok, %{mode: "live", ack_no: "112010000000001"}} =
               IRPClient.generate_irn(live_invoice(@gstin))

      assert_received {:gstin_header, [@gstin]}
    end
  end

  describe "cancel_irn/3 in live mode" do
    setup [:keep_irp_env, :go_live]

    test "refuses an invoice issued without a GSTIN, and sends nothing" do
      refuse_requests()

      assert {:error, message} = IRPClient.cancel_irn(live_irn_invoice(nil), "1", "Duplicate")
      assert message =~ "issued without your GSTIN"
    end

    test "sends the cancellation under the invoice's own GSTIN, reading NIC's India time" do
      test_pid = self()

      Req.Test.stub(IRPClient, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)

        send(
          test_pid,
          {:cancel, conn.request_path, Plug.Conn.get_req_header(conn, "gstin"), body}
        )

        Req.Test.json(conn, %{
          "status" => "1",
          "data" => %{"Irn" => String.duplicate("a", 64), "CancelDate" => "2026-03-01 10:00:00"}
        })
      end)

      assert {:ok, %{cancel_date: cancel_date}} =
               IRPClient.cancel_irn(live_irn_invoice(@gstin), "1", "Duplicate")

      # NIC sends CancelDate without an offset, in India time.
      assert cancel_date == ~U[2026-03-01 04:30:00Z]

      assert_received {:cancel, "/einv/api/invoice/cancel", [@gstin], body}

      assert %{"Irn" => _, "CnlRsn" => "1", "CnlRem" => "Duplicate"} = Jason.decode!(body)
    end

    test "returns the IRP's own error" do
      Req.Test.stub(IRPClient, fn conn ->
        Req.Test.json(conn, %{
          "status" => "0",
          "error" => [%{"ErrorCode" => "9999", "ErrorMessage" => "Invoice is not active"}]
        })
      end)

      assert {:error, message} = IRPClient.cancel_irn(live_irn_invoice(@gstin), "1", "Duplicate")
      assert message =~ "Invoice is not active"
    end
  end

  describe "live?/0" do
    setup :keep_irp_env

    test "is false without credentials, or while IRP_SANDBOX is on" do
      System.delete_env("IRP_CLIENT_ID")
      System.delete_env("IRP_CLIENT_SECRET")
      System.put_env("IRP_SANDBOX", "false")
      refute IRPClient.live?()

      System.put_env("IRP_CLIENT_ID", "id")
      System.put_env("IRP_CLIENT_SECRET", "secret")
      System.put_env("IRP_SANDBOX", "true")
      refute IRPClient.live?()

      System.put_env("IRP_SANDBOX", "false")
      assert IRPClient.live?()
    end
  end
end
