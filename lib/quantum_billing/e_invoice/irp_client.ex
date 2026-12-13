defmodule QuantumBilling.EInvoice.IRPClient do
  @moduledoc """
  `Req` client for the NIC Invoice Registration Portal: auth, IRN generation and cancellation.

  Without `IRP_CLIENT_ID`/`IRP_CLIENT_SECRET`, or with `IRP_SANDBOX=true`, it
  returns NIC-shaped mock responses for local testing. A live request is made
  only under the GSTIN saved on the invoice; see `EInvoice.registration_gstin/2`.
  """

  alias QuantumBilling.EInvoice
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Money
  alias QuantumBilling.Settings

  @default_endpoint "https://einv-apisandbox.nic.in"

  @doc """
  Generates an IRN for the given invoice by posting to the IRP API or sandbox emulator.
  """
  def generate_irn(%Invoice{} = invoice, opts \\ []) do
    if not live?() or Keyword.get(opts, :force_sandbox, false) do
      simulate_irp_response(invoice)
    else
      do_live_generate_irn(invoice)
    end
  end

  @doc """
  Cancels an IRN on the IRP API or sandbox emulator.
  Reason code must be statutory code "1" (Duplicate), "2" (Data Entry Mistake), "3" (Order Cancelled), or "4" (Others).
  """
  def cancel_irn(irn, reason_code, remarks, opts \\ []) when is_binary(irn) do
    mode = Keyword.get(opts, :mode, "live")
    force_sandbox = Keyword.get(opts, :force_sandbox, false)

    cond do
      mode == "demo" or force_sandbox ->
        simulate_irp_cancellation(irn, reason_code, remarks)

      not live?() ->
        {:error, :live_cancellation_unavailable}

      true ->
        do_live_cancel_irn(irn, reason_code, remarks, opts)
    end
  end

  defp simulate_irp_cancellation(irn, _reason_code, _remarks) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    {:ok, %{irn: irn, cancel_date: now}}
  end

  defp do_live_cancel_irn(irn, reason_code, remarks, opts) do
    endpoint = System.get_env("IRP_API_URL", @default_endpoint)
    client_id = System.get_env("IRP_CLIENT_ID")
    client_secret = System.get_env("IRP_CLIENT_SECRET")
    user_gstin = Keyword.get(opts, :gstin) || System.get_env("IRP_GSTIN", "27AABCU9603R1ZM")

    json_payload = %{
      "Irn" => irn,
      "CnlRsn" => to_string(reason_code),
      "CnlRem" => remarks || "Cancelled"
    }

    req =
      Req.new(
        base_url: endpoint,
        headers: [
          {"content-type", "application/json"},
          {"client-id", client_id},
          {"client-secret", client_secret},
          {"gstin", user_gstin}
        ]
      )

    case Req.post(req, url: "/einv/api/invoice/cancel", json: json_payload) do
      {:ok, %{status: 200, body: %{"status" => "1", "data" => data}}} ->
        {:ok,
         %{
           irn: data["Irn"] || irn,
           cancel_date: parse_ack_date(data["CancelDate"])
         }}

      {:ok, %{status: 200, body: %{"error" => errors}}} ->
        {:error, format_errors(errors)}

      {:ok, %{status: status, body: body}} ->
        {:error, "IRP API returned HTTP #{status}: #{inspect(body)}"}

      {:error, exception} ->
        {:error, "HTTP connection error: #{Exception.message(exception)}"}
    end
  end

  # Only under the invoice's own GSTIN; a refusal returns before any request is built.
  defp do_live_generate_irn(%Invoice{} = invoice) do
    case EInvoice.registration_gstin(invoice, Settings.get_organization()) do
      {:ok, gstin} -> post_irn(invoice, gstin)
      {:error, message} -> {:error, message}
    end
  end

  defp post_irn(%Invoice{} = invoice, gstin) do
    req =
      Req.new(
        [
          base_url: System.get_env("IRP_API_URL", @default_endpoint),
          headers: [
            {"content-type", "application/json"},
            {"client-id", System.get_env("IRP_CLIENT_ID")},
            {"client-secret", System.get_env("IRP_CLIENT_SECRET")},
            {"gstin", gstin}
          ]
        ] ++ Application.get_env(:quantum_billing, :irp_req_options, [])
      )

    case Req.post(req, url: "/einv/api/invoice/generate", json: EInvoice.to_json(invoice)) do
      {:ok, %{status: 200, body: %{"status" => "1", "data" => data}}} ->
        {:ok,
         %{
           irn: data["Irn"],
           ack_no: to_string(data["AckNo"]),
           ack_date: parse_ack_date(data["AckDt"]),
           signed_qr_code: data["SignedQRCode"],
           signed_invoice: data["SignedInvoice"],
           mode: "live"
         }}

      {:ok, %{status: 200, body: %{"error" => errors}}} ->
        {:error, format_errors(errors)}

      {:ok, %{status: status, body: body}} ->
        {:error, "IRP API returned HTTP #{status}: #{inspect(body)}"}

      {:error, exception} ->
        {:error, "HTTP connection error: #{Exception.message(exception)}"}
    end
  end

  defp simulate_irp_response(%Invoice{} = invoice) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    # Deterministic 64-char hex IRN from GSTIN and invoice number.
    raw_key = "#{invoice.company_gstin}:#{invoice.invoice_number}:#{invoice.grand_total}"
    irn = :crypto.hash(:sha256, raw_key) |> Base.encode16(case: :lower)
    ack_no = "1" <> to_string(:erlang.phash2(raw_key, 900_000_000) + 100_000_000)

    # Signed QR payload structure per NIC specification
    qr_data =
      Jason.encode!(%{
        "SellerGstin" => invoice.company_gstin,
        "BuyerGstin" => invoice.client_gstin,
        "DocNo" => invoice.invoice_number,
        "DocTyp" => "INV",
        "DocDt" => to_string(invoice.invoice_date),
        "TotVal" => Money.to_rupees_decimal(invoice.grand_total),
        "ItemCnt" => invoice.total_items,
        "MainHsnCode" => main_hsn_code(invoice),
        "Irn" => irn,
        "AckNo" => ack_no,
        "AckDt" => DateTime.to_iso8601(now)
      })

    {:ok,
     %{
       irn: irn,
       ack_no: ack_no,
       ack_date: now,
       signed_qr_code: qr_data,
       signed_invoice: "MOCK_SIGNED_JWT_#{irn}",
       mode: "demo"
     }}
  end

  # The HSN of the first line. No fallback code: a made-up HSN in a signed QR is worse.
  defp main_hsn_code(%Invoice{items: [%{hsn_sac: hsn} | _rest]}) when is_binary(hsn), do: hsn
  defp main_hsn_code(_invoice), do: nil

  @doc """
  True when IRN requests go to the IRP: credentials are set and `IRP_SANDBOX`
  is off. Otherwise IRNs are simulated and recorded as `"demo"`.
  """
  def live? do
    client_id = System.get_env("IRP_CLIENT_ID")
    client_secret = System.get_env("IRP_CLIENT_SECRET")
    force_sandbox = System.get_env("IRP_SANDBOX", "true") in ["true", "1"]

    not (force_sandbox or is_nil(client_id) or is_nil(client_secret))
  end

  defp parse_ack_date(nil), do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp parse_ack_date(date_str) when is_binary(date_str) do
    cleaned = String.trim(date_str) |> String.replace(" ", "T")

    case DateTime.from_iso8601(cleaned) do
      {:ok, dt, _offset} ->
        DateTime.shift_zone!(dt, "Etc/UTC")

      _ ->
        case NaiveDateTime.from_iso8601(cleaned) do
          {:ok, ndt} ->
            ndt
            |> DateTime.from_naive!("Etc/UTC")
            |> DateTime.add(-19800, :second)

          _ ->
            DateTime.utc_now() |> DateTime.truncate(:second)
        end
    end
  end

  defp format_errors(errors) when is_list(errors) do
    Enum.map_join(errors, ", ", fn
      %{"errorMessage" => msg} -> msg
      other -> inspect(other)
    end)
  end

  defp format_errors(errors), do: inspect(errors)
end
