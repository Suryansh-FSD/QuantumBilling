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
  Cancels the invoice's IRN (Rule 48(4) of the CGST Rules allows it within
  24 hours of the acknowledgement; `Invoices.cancel_e_invoice/4` checks that).

  The invoice decides the mode, not the server: a demo IRN is cancelled
  locally, a live one only on the IRP, under the GSTIN saved on the invoice.
  A live IRN is never cancelled locally, so it cannot stay active on the
  portal while the app shows it cancelled.

  `reason_code` is the IRP's: "1" Duplicate, "2" Data entry mistake,
  "3" Order cancelled, "4" Others.
  """
  def cancel_irn(%Invoice{irn: irn} = invoice, reason_code, remarks) when is_binary(irn) do
    cond do
      invoice.irn_mode == "demo" -> {:ok, %{irn: irn, cancel_date: now()}}
      not live?() -> {:error, :live_cancellation_unavailable}
      true -> do_live_cancel_irn(invoice, reason_code, remarks)
    end
  end

  defp do_live_cancel_irn(%Invoice{} = invoice, reason_code, remarks) do
    with {:ok, gstin} <- EInvoice.registration_gstin(invoice, Settings.get_organization()) do
      payload = %{"Irn" => invoice.irn, "CnlRsn" => reason_code, "CnlRem" => remarks}

      case Req.post(irp_req(gstin), url: "/einv/api/invoice/cancel", json: payload) do
        {:ok, %{status: 200, body: %{"status" => "1", "data" => data}}} ->
          {:ok,
           %{irn: data["Irn"] || invoice.irn, cancel_date: parse_ack_date(data["CancelDate"])}}

        {:ok, %{status: 200, body: %{"error" => errors}}} ->
          {:error, format_errors(errors)}

        {:ok, %{status: status, body: body}} ->
          {:error, "IRP API returned HTTP #{status}: #{inspect(body)}"}

        {:error, exception} ->
          {:error, "HTTP connection error: #{Exception.message(exception)}"}
      end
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
    case Req.post(irp_req(gstin),
           url: "/einv/api/invoice/generate",
           json: EInvoice.to_json(invoice)
         ) do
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

  defp irp_req(gstin) do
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
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp parse_ack_date(nil), do: now()

  # NIC sends `AckDt` and `CancelDate` as "2026-12-14 10:00:00", without an
  # offset, in India time whatever the business's own time zone.
  defp parse_ack_date(date_str) when is_binary(date_str) do
    cleaned = date_str |> String.trim() |> String.replace(" ", "T")

    case DateTime.from_iso8601(cleaned) do
      {:ok, dt, _offset} ->
        DateTime.truncate(dt, :second)

      _ ->
        case NaiveDateTime.from_iso8601(cleaned) do
          {:ok, ndt} -> ndt |> DateTime.from_naive!("Asia/Kolkata") |> utc_second()
          _ -> now()
        end
    end
  end

  defp utc_second(dt), do: dt |> DateTime.shift_zone!("Etc/UTC") |> DateTime.truncate(:second)

  defp format_errors(errors) when is_list(errors) do
    Enum.map_join(errors, ", ", fn
      %{"errorMessage" => msg} -> msg
      other -> inspect(other)
    end)
  end

  defp format_errors(errors), do: inspect(errors)
end
