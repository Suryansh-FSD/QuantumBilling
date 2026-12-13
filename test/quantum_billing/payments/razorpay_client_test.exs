defmodule QuantumBilling.Payments.RazorpayClientTest do
  use QuantumBilling.DataCase, async: false

  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Payments
  alias QuantumBilling.Payments.RazorpayClient
  alias QuantumBilling.Settings

  defp invoice do
    %Invoice{
      invoice_number: "INV-4001",
      invoice_date: ~D[2026-03-01],
      client_name: "Acme Corp",
      client_email: "billing@acme.test",
      grand_total: 1_180_000,
      currency: "INR"
    }
  end

  defp without_sandbox(fun) do
    previous = Application.get_env(:quantum_billing, :razorpay_sandbox)
    Application.put_env(:quantum_billing, :razorpay_sandbox, false)

    try do
      fun.()
    after
      Application.put_env(:quantum_billing, :razorpay_sandbox, previous)
    end
  end

  describe "create_payment_link/1 without credentials" do
    test "refuses, rather than inventing a link that leads nowhere" do
      without_sandbox(fn ->
        assert {:error, message} = RazorpayClient.create_payment_link(invoice())

        # Fails loudly rather than fabricating a payment link.
        assert message =~ "not configured"
        refute RazorpayClient.configured?()
      end)
    end

    test "simulates one only where simulation is switched on" do
      assert RazorpayClient.sandbox?()

      assert {:ok, %{link_id: link_id, short_url: url}} =
               RazorpayClient.create_payment_link(invoice())

      # Recognisable as simulated wherever it turns up later.
      assert link_id =~ "plink_sandbox_"
      assert url =~ "sandbox"
      assert RazorpayClient.configured?()
    end
  end

  describe "create_payment_link/1 with credentials" do
    setup do
      System.put_env("RAZORPAY_KEY_ID", "rzp_test_key")
      System.put_env("RAZORPAY_KEY_SECRET", "rzp_test_secret")
      on_exit(fn -> System.delete_env("RAZORPAY_KEY_ID") end)
      on_exit(fn -> System.delete_env("RAZORPAY_KEY_SECRET") end)

      previous = Req.default_options()
      Req.default_options(plug: {Req.Test, __MODULE__})
      on_exit(fn -> Req.default_options(previous) end)

      :ok
    end

    test "asks for the grand total as it is stored, already in paise" do
      test_pid = self()

      Req.Test.stub(__MODULE__, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:payload, Jason.decode!(body)})
        Req.Test.json(conn, %{"id" => "plink_123", "short_url" => "https://rzp.io/i/x"})
      end)

      assert {:ok, %{link_id: "plink_123"}} = RazorpayClient.create_payment_link(invoice())

      assert_receive {:payload, %{"amount" => 1_180_000, "currency" => "INR"}}
    end

    test "reuses the saved link for two requests that start with the same invoice" do
      invoice = Repo.insert!(invoice())
      business = Repo.business()
      test = self()
      Req.Test.set_req_test_to_shared()

      Req.Test.stub(__MODULE__, fn conn ->
        send(test, {:create_link, conn.method})
        Req.Test.json(conn, %{"id" => "plink_123", "short_url" => "https://rzp.io/i/x"})
      end)

      results =
        1..2
        |> Enum.map(fn _ ->
          Task.async(fn ->
            Repo.with_business(business, fn -> Payments.generate_payment_link(invoice) end)
          end)
        end)
        |> Task.await_many()

      assert Enum.map(results, fn {:ok, item} -> item.razorpay_payment_link_id end) ==
               ["plink_123", "plink_123"]

      assert_received {:create_link, "POST"}
      refute_received {:create_link, _}
    end

    test "recovers and saves the existing provider link after a duplicate reference" do
      invoice = Repo.insert!(invoice())
      stub_duplicate_link()

      assert {:ok, updated} = Payments.generate_payment_link(invoice)
      assert updated.razorpay_payment_link_id == "plink_123"
      assert updated.razorpay_payment_url == "https://rzp.io/i/x"
      assert Repo.reload!(invoice).razorpay_payment_link_id == "plink_123"
    end

    test "does not reuse a link that identifies a different invoice" do
      invoice = Repo.insert!(invoice())
      stub_duplicate_link(%{"notes" => %{"qb_invoice_key" => "different-invoice"}})

      assert {:error, "Razorpay refused the request: Reference ID already exists."} =
               Payments.generate_payment_link(invoice)

      assert is_nil(Repo.reload!(invoice).razorpay_payment_link_id)
    end
  end

  defp stub_duplicate_link(overrides \\ %{}) do
    Req.Test.stub(__MODULE__, fn conn ->
      case conn.method do
        "POST" ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          Process.put({__MODULE__, :posted_link}, Jason.decode!(body))

          conn
          |> Plug.Conn.put_status(400)
          |> Req.Test.json(%{
            "error" => %{
              "code" => "BAD_REQUEST_ERROR",
              "description" => "Reference ID already exists."
            }
          })

        "GET" ->
          request = Process.get({__MODULE__, :posted_link})

          assert URI.decode_query(conn.query_string) == %{
                   "reference_id" => request["reference_id"]
                 }

          link =
            Map.merge(request, %{
              "id" => "plink_123",
              "short_url" => "https://rzp.io/i/x",
              "status" => "created"
            })

          Req.Test.json(conn, %{"payment_links" => [Map.merge(link, overrides)]})
      end
    end)
  end

  describe "cancel_payment_link/1" do
    setup do
      System.put_env("RAZORPAY_KEY_ID", "rzp_test_key")
      System.put_env("RAZORPAY_KEY_SECRET", "rzp_test_secret")
      on_exit(fn -> System.delete_env("RAZORPAY_KEY_ID") end)
      on_exit(fn -> System.delete_env("RAZORPAY_KEY_SECRET") end)

      previous = Req.default_options()
      Req.default_options(plug: {Req.Test, __MODULE__})
      on_exit(fn -> Req.default_options(previous) end)

      :ok
    end

    test "posts to the link's cancel endpoint with the API key" do
      test_pid = self()

      Req.Test.stub(__MODULE__, fn conn ->
        send(test_pid, {:request, conn.method, conn.request_path, conn.req_headers})
        Req.Test.json(conn, %{"id" => "plink_123", "status" => "cancelled"})
      end)

      assert :ok = RazorpayClient.cancel_payment_link("plink_123")

      assert_receive {:request, "POST", "/v1/payment_links/plink_123/cancel", headers}

      assert {"authorization", "Basic " <> _credentials} =
               List.keyfind(headers, "authorization", 0)
    end

    test "a link Razorpay will not cancel is reported as refused" do
      Req.Test.stub(__MODULE__, fn conn ->
        conn
        |> Plug.Conn.put_status(400)
        |> Req.Test.json(%{"error" => %{"description" => "Payment link is already paid"}})
      end)

      assert {:error, {:refused, "Payment link is already paid"}} =
               RazorpayClient.cancel_payment_link("plink_paid")
    end

    test "a server error may pass, so it is not a refusal" do
      Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 503, ""))

      assert {:error, message} = RazorpayClient.cancel_payment_link("plink_123")
      assert message =~ "503"
    end

    test "a simulated link is cancelled without calling Razorpay" do
      Req.Test.stub(__MODULE__, fn _conn -> flunk("no request expected") end)

      assert :ok = RazorpayClient.cancel_payment_link("plink_sandbox_abc")
    end
  end

  describe "credentials/0" do
    test "prefers the encrypted settings over the environment" do
      System.put_env("RAZORPAY_KEY_ID", "rzp_from_env")
      System.put_env("RAZORPAY_KEY_SECRET", "secret_from_env")
      on_exit(fn -> System.delete_env("RAZORPAY_KEY_ID") end)
      on_exit(fn -> System.delete_env("RAZORPAY_KEY_SECRET") end)

      assert {"rzp_from_env", "secret_from_env"} = RazorpayClient.credentials()

      {:ok, _organization} =
        Settings.update_section(
          Settings.get_organization(),
          %{
            "razorpay_key_id" => "rzp_from_settings",
            "razorpay_key_secret" => "secret_from_settings"
          },
          :integrations
        )

      assert {"rzp_from_settings", "secret_from_settings"} = RazorpayClient.credentials()
    end
  end

  describe "verify_webhook_signature/3" do
    test "accepts only an exact match over the raw body" do
      body = ~s({"event":"payment.captured"})
      signature = :hmac |> :crypto.mac(:sha256, "shhh", body) |> Base.encode16(case: :lower)

      assert RazorpayClient.verify_webhook_signature(body, signature, "shhh")
      refute RazorpayClient.verify_webhook_signature(body <> " ", signature, "shhh")
      refute RazorpayClient.verify_webhook_signature(body, signature, "other")
      refute RazorpayClient.verify_webhook_signature(body, nil, "shhh")
    end
  end
end
