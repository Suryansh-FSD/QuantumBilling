defmodule QuantumBilling.Payments do
  @moduledoc "Payment links, UPI QR payloads and Razorpay reconciliation."

  alias QuantumBilling.CreditNotes
  alias QuantumBilling.Invoices
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Payments.RazorpayClient
  alias QuantumBilling.InvoiceNotifier
  alias QuantumBilling.Audit
  alias QuantumBilling.Notifications
  alias QuantumBilling.Repo
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.Organization
  alias QuantumBilling.Webhooks
  alias QuantumBillingWeb.Format

  import Ecto.Query, only: [from: 2]

  # A customer who bears the gateway fee pays a little over the total (about
  # 2-3.5% with GST). Anything beyond this is not that, so it is not applied.
  @overpayment_tolerance_percent 5

  @doc """
  The secret that verifies Razorpay webhooks delivered to `business`'s URL:
  `{:ok, secret}`, or `{:error, :not_configured}`.

  Each business's own, so knowing one firm's secret signs nothing for another.
  Only business 1, the one the legacy unslugged URL reaches, falls back to the
  server-wide `RAZORPAY_WEBHOOK_SECRET` while it has none of its own.
  """
  def webhook_secret(%{id: business_id} = business) do
    organization = Repo.with_business(business, &Settings.get_organization/0)

    cond do
      Organization.razorpay_webhook_secret_set?(organization) ->
        {:ok, organization.razorpay_webhook_secret}

      business_id == 1 and present?(System.get_env("RAZORPAY_WEBHOOK_SECRET")) ->
        {:ok, System.get_env("RAZORPAY_WEBHOOK_SECRET")}

      true ->
        {:error, :not_configured}
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  @doc """
  `url` if it is safe to link a customer to (`https://`, a host, no credentials), else `nil`.

  Checked where it is used, since it lands in a redirect and an `href`.
  """
  def safe_payment_url(url) when is_binary(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: "https", host: host, userinfo: nil}}
      when is_binary(host) and host != "" ->
        url

      _other ->
        nil
    end
  end

  def safe_payment_url(_url), do: nil

  @doc "Whether the invoice can still be paid at all: not once it is paid, credited or cancelled."
  def open_for_payment?(%Invoice{status: status}),
    do: status not in ["Paid", "Credited", "Cancelled"]

  @doc "The amount required to settle an unpaid invoice, in its currency's minor units."
  def payable_amount(%Invoice{id: nil, grand_total: total}), do: total || 0
  def payable_amount(%Invoice{} = invoice), do: CreditNotes.creditable(invoice)

  @doc "The settled balance, including the original total for legacy payment records."
  def settled_amount(%Invoice{} = invoice), do: invoice.settled_amount || invoice.grand_total || 0

  @doc "Whether a saved Razorpay link still represents the balance."
  def current_payment_link?(%Invoice{} = invoice, payable_amount) do
    (invoice.razorpay_payment_link_amount || invoice.grand_total || 0) == payable_amount
  end

  @doc "Whether Razorpay and UPI can collect this invoice: they take INR only."
  def online_payable?(%Invoice{currency: currency}), do: currency in [nil, "INR"]

  @doc "What to show instead of a payment option for another currency."
  def unavailable_message(%Invoice{currency: currency}),
    do: "Online payment not available for #{currency}"

  @doc """
  Generates a dynamic payment link and UPI QR payload for an invoice.

  A link for an amount that is no longer due is replaced by a new one, and the
  old one is cancelled in Razorpay. Refused with `:already_paid`, `:credited`,
  `:cancelled` or `:unsupported_currency`.
  """
  def generate_payment_link(%Invoice{id: nil}), do: {:error, :not_found}

  def generate_payment_link(%Invoice{id: id}) do
    Repo.transact(fn ->
      from(i in Invoice.kept(), where: i.id == ^id, lock: "FOR UPDATE")
      |> Repo.one()
      |> generate_locked_payment_link()
    end)
  end

  defp generate_locked_payment_link(nil), do: {:error, :not_found}

  defp generate_locked_payment_link(invoice) do
    cond do
      invoice.status == "Paid" ->
        {:error, :already_paid}

      invoice.status == "Credited" ->
        {:error, :credited}

      invoice.status == "Cancelled" ->
        {:error, :cancelled}

      not online_payable?(invoice) ->
        {:error, :unsupported_currency}

      true ->
        amount = payable_amount(invoice)

        cond do
          present?(invoice.razorpay_payment_url) and current_payment_link?(invoice, amount) ->
            {:ok, invoice}

          present?(invoice.razorpay_payment_link_id) or present?(invoice.razorpay_payment_url) ->
            replace_payment_link(invoice, amount)

          true ->
            create_payment_link(invoice, amount, invoice.invoice_number, %{})
        end
    end
  end

  defp create_payment_link(invoice, amount, reference, audit_details) do
    with {:ok, %{link_id: link_id, short_url: url}} <-
           RazorpayClient.create_payment_link(invoice, amount, reference),
         {:ok, updated} <-
           Repo.update(
             Ecto.Changeset.change(invoice,
               razorpay_payment_link_id: link_id,
               razorpay_payment_url: url,
               razorpay_payment_link_amount: amount
             )
           ) do
      Audit.log_event(:generate_payment_link, "Invoice", updated.id,
        details: Map.put(audit_details, :payment_link, url)
      )

      {:ok, updated}
    end
  end

  # The old link is cancelled once the new one is saved. Until Razorpay has
  # cancelled it, a payment on it is refused as an unknown link.
  defp replace_payment_link(invoice, amount) do
    old_link_id = invoice.razorpay_payment_link_id

    with {:ok, updated} <-
           create_payment_link(invoice, amount, replacement_reference(invoice), %{
             replaced_payment_link: old_link_id
           }),
         {:ok, _job} <- cancel_old_link(invoice) do
      {:ok, updated}
    end
  end

  # Razorpay refuses a reference it has seen, even on a cancelled link, so a
  # replacement takes one made from the link it replaces: new for every
  # replacement, and the same when a lost response is retried, so the link
  # Razorpay already made is found instead of a second one.
  defp replacement_reference(invoice) do
    old = invoice.razorpay_payment_link_id || invoice.razorpay_payment_url
    suffix = :sha256 |> :crypto.hash(old) |> Base.encode16(case: :lower) |> binary_part(0, 8)
    # Razorpay takes at most 40 characters.
    String.slice(invoice.invoice_number, 0, 31) <> "-" <> suffix
  end

  # A link without a URL was already withdrawn by retire_stale_payment_link/2.
  defp cancel_old_link(
         %Invoice{razorpay_payment_link_id: link_id, razorpay_payment_url: url} = invoice
       ) do
    if present?(link_id) and present?(url),
      do: queue_link_cancel(invoice, link_id),
      else: {:ok, :nothing_to_cancel}
  end

  defp queue_link_cancel(invoice, link_id) do
    %{"invoice_id" => invoice.id, "link_id" => link_id}
    |> QuantumBilling.Workers.PaymentLinkCancelWorker.new()
    |> Oban.insert()
  end

  @doc """
  Withdraws an unpaid invoice's payment link once `balance` is no longer its
  amount, as after a credit or debit note, and cancels it in Razorpay. A fully
  credited invoice loses its link too: nothing is owed on it.

  Call it inside the transaction that changes the balance, with the invoice
  locked. The link id is kept, so a payment that still arrives on the old link
  is matched and refused; the next payment link is a new one. Returns
  `{:ok, updated_invoice}`, or `{:ok, nil}` when there is nothing to withdraw.
  """
  def retire_stale_payment_link(%Invoice{} = invoice, balance) when is_integer(balance) do
    link_id = invoice.razorpay_payment_link_id

    if invoice.status not in ["Paid", "Cancelled"] and present?(link_id) and
         present?(invoice.razorpay_payment_url) and not current_payment_link?(invoice, balance) do
      with {:ok, updated} <-
             invoice |> Ecto.Changeset.change(razorpay_payment_url: nil) |> Repo.update(),
           {:ok, _job} <- queue_link_cancel(updated, link_id) do
        {:ok, updated}
      end
    else
      {:ok, nil}
    end
  end

  @doc """
  Processes a Razorpay payment webhook and reconciles the invoice.

  A valid signature doesn't prove the payment is for this invoice, so the full
  amount, currency and payment link are checked first. A mismatch is rejected,
  audited and raised with the owner.
  """
  def process_razorpay_webhook(%{"event" => "payment_link.paid", "payload" => payload}) do
    payment_link = get_in(payload, ["payment_link", "entity"]) || %{}
    payment = get_in(payload, ["payment", "entity"]) || %{}

    ref_id = link_invoice_number(payment_link)
    payment_id = payment["id"] || payment_link["id"]

    received = %{
      amount: payment_link["amount_paid"] || payment["amount"],
      currency: payment_link["currency"] || payment["currency"],
      link_id: payment_link["id"]
    }

    case ref_id && invoice_for_payment(ref_id) do
      %Invoice{} = invoice ->
        settle_payment(invoice, payment_id, [], &verify_payment(&1, received, payment_id))

      nil ->
        {:error, :invoice_not_found}
    end
  end

  def process_razorpay_webhook(%{"event" => "payment.captured", "payload" => payload}) do
    payment = get_in(payload, ["payment", "entity"]) || %{}
    received = %{amount: payment["amount"], currency: payment["currency"]}

    with number when is_binary(number) <- captured_invoice_number(payment),
         %Invoice{} = invoice <- invoice_for_payment(number) do
      payment_id = payment["id"]
      settle_payment(invoice, payment_id, [], &verify_payment(&1, received, payment_id))
    else
      _not_found -> {:error, :invoice_not_found}
    end
  end

  def process_razorpay_webhook(_other), do: {:ok, :ignored}

  # A replacement link's reference is not the invoice number, so the number in
  # the link's notes comes first. Razorpay sends empty notes as a list.
  defp link_invoice_number(payment_link) do
    case payment_link["notes"] do
      %{"invoice_number" => number} when is_binary(number) and number != "" -> number
      _no_notes -> payment_link["reference_id"]
    end
  end

  # The notes set on the payment link name the invoice exactly; the description
  # is free text, so it is only a fallback, and the amount check still applies.
  defp captured_invoice_number(payment) do
    case payment["notes"] do
      %{"invoice_number" => number} when is_binary(number) and number != "" ->
        number

      _no_notes ->
        case Regex.run(~r/INV-\d+/, payment["description"] || "") do
          [number] -> number
          _ -> nil
        end
    end
  end

  # Its link may still be paid; the money has to go back, not into the books.
  defp verify_payment(%Invoice{status: "Cancelled"} = invoice, received, payment_id),
    do: reject_payment(invoice, :invoice_cancelled, received, payment_id)

  # Credit notes already cover it; a payment now is owed back to the client.
  defp verify_payment(%Invoice{status: "Credited"} = invoice, received, payment_id),
    do: reject_payment(invoice, :invoice_credited, received, payment_id)

  # An already-paid invoice is left to reconcile_payment/2, which ignores repeats.
  defp verify_payment(%Invoice{status: "Paid"}, _received, _payment_id), do: :ok

  defp verify_payment(%Invoice{} = invoice, received, payment_id) do
    expected_amount = payable_amount(invoice)
    expected_currency = invoice.currency || "INR"
    ceiling = expected_amount + div(expected_amount * @overpayment_tolerance_percent, 100)

    cond do
      present?(invoice.razorpay_payment_link_id) and
          not current_payment_link?(invoice, expected_amount) ->
        reject_payment(invoice, :stale_payment_link, received, payment_id)

      not is_integer(received.amount) or received.amount < expected_amount or
          received.amount > ceiling ->
        reject_payment(invoice, :amount_mismatch, received, payment_id)

      received.currency != expected_currency ->
        reject_payment(invoice, :currency_mismatch, received, payment_id)

      invoice.razorpay_payment_link_id not in [nil, ""] and
        Map.has_key?(received, :link_id) and
          received.link_id != invoice.razorpay_payment_link_id ->
        reject_payment(invoice, :unknown_payment_link, received, payment_id)

      true ->
        :ok
    end
  end

  defp reject_payment(%Invoice{} = invoice, reason, received, payment_id) do
    Audit.log_event(:payment_rejected, "Invoice", invoice.id,
      details: %{
        reason: reason,
        payment_id: payment_id,
        expected_amount: payable_amount(invoice),
        expected_currency: invoice.currency || "INR",
        received_amount: received.amount,
        received_currency: received.currency,
        payment_link_id: received[:link_id]
      }
    )

    {title, body} = rejection_message(invoice, reason, payment_id || "unknown")

    Notifications.notify(%{
      kind: "payment",
      severity: "error",
      title: title,
      body: body,
      path: "/invoices/#{invoice.id}",
      dedupe_key: "payment_rejected:#{payment_id || "invoice-#{invoice.id}"}"
    })

    {:error, reason}
  end

  defp rejection_message(invoice, :invoice_cancelled, payment_id) do
    {"Payment received for cancelled #{invoice.invoice_number}",
     "Not applied, as the invoice is cancelled. Refund payment #{payment_id} in Razorpay."}
  end

  defp rejection_message(invoice, :invoice_credited, payment_id) do
    {"Payment received for credited #{invoice.invoice_number}",
     "Not applied, as credit notes already cover the invoice. Refund payment #{payment_id} in Razorpay."}
  end

  defp rejection_message(invoice, reason, payment_id) do
    {"Payment for #{invoice.invoice_number} did not match the invoice",
     "Not marked paid (#{reason}). Review payment #{payment_id} in Razorpay."}
  end

  @doc """
  The part of a Razorpay webhook kept in the ledger. Payer details (email, phone, UPI, card, bank) are dropped.
  """
  def webhook_record(params) when is_map(params) do
    payload = if is_map(params["payload"]), do: params["payload"], else: %{}

    %{
      "event" => params["event"],
      "payment_link" =>
        payload
        |> entity("payment_link")
        |> Map.take(~w(id reference_id amount amount_paid currency status)),
      "payment" =>
        payload
        |> entity("payment")
        |> Map.take(~w(id order_id amount currency status method captured))
        |> put_invoice_note(entity(payload, "payment"))
    }
    |> Map.reject(fn {_key, value} -> value in [nil, %{}] end)
  end

  def webhook_record(_params), do: %{}

  defp entity(payload, name) do
    case get_in(payload, [name, "entity"]) do
      %{} = entity -> entity
      _missing -> %{}
    end
  end

  # Notes are free-form and may carry anything; only the invoice reference is ours.
  defp put_invoice_note(kept, %{"notes" => %{"invoice_number" => number}})
       when is_binary(number),
       do: Map.put(kept, "notes", %{"invoice_number" => number})

  defp put_invoice_note(kept, _payment), do: kept

  # Binned invoices included: a payment link may be paid after the invoice was binned.
  defp invoice_for_payment(invoice_number) do
    Invoices.get_invoice_by_number(invoice_number, include_binned: true)
  end

  @doc """
  Records a payment made outside the gateway against `invoice`.

  `amount` is paise and must cover the invoice (no partial payments). `reference`
  is stored with an `ext:` prefix. Refused for paid, credited or cancelled invoices.
  """
  def record_payment(%Invoice{} = invoice, reference, amount, audit_opts \\ [])
      when is_binary(reference) and is_integer(amount) do
    settle_payment(invoice, "ext:" <> reference, audit_opts, &verify_offline(&1, amount))
  end

  defp verify_offline(invoice, amount) do
    cond do
      invoice.status == "Paid" -> {:error, :already_paid}
      invoice.status == "Credited" -> {:error, :credited}
      invoice.status == "Cancelled" -> {:error, :cancelled}
      amount < payable_amount(invoice) -> {:error, :partial_payment}
      true -> :ok
    end
  end

  @doc """
  Marks an invoice paid and sends the receipt, notification and webhook.

  Already-paid invoices return `{:ok, invoice}` untouched; cancelled ones are
  refused with `:invoice_cancelled`.
  """
  def reconcile_payment(invoice, payment_id, audit_opts \\ [])

  def reconcile_payment(%Invoice{status: "Paid"} = invoice, _payment_id, _audit_opts),
    do: {:ok, invoice}

  def reconcile_payment(%Invoice{status: "Cancelled"}, _payment_id, _audit_opts),
    do: {:error, :invoice_cancelled}

  def reconcile_payment(%Invoice{status: "Credited"}, _payment_id, _audit_opts),
    do: {:error, :invoice_credited}

  def reconcile_payment(%Invoice{} = invoice, payment_id, audit_opts) do
    settle_payment(invoice, payment_id, audit_opts, fn _current -> :ok end)
  end

  defp settle_payment(invoice, payment_id, audit_opts, verify) do
    case mark_paid(invoice, payment_id, verify) do
      {:ok, {:rejected, reason}} ->
        {:error, reason}

      {:ok, {:already_paid, current}} ->
        {:ok, current}

      {:ok, updated} ->
        amount = settled_amount(updated)

        Audit.log_event(
          :payment_received,
          "Invoice",
          updated.id,
          Keyword.take(audit_opts, [:user_id, :api_key_id, :ip_address]) ++
            [
              details: %{
                payment_id: payment_id,
                # Whole units, as older entries in the log hold.
                amount: div(amount, QuantumBilling.Currency.unit(updated.currency))
              }
            ]
        )

        # Queued: this runs inside a timed webhook request.
        if updated.client_email && updated.client_email != "" do
          InvoiceNotifier.deliver_invoice_pdf_async(updated.client_email, updated,
            kind: "payment_receipt"
          )
        end

        Invoices.broadcast_change(updated)

        # Not gated. Keyed on the payment id so a redelivered webhook adds nothing.
        Notifications.notify(%{
          kind: "payment",
          severity: "success",
          title: "Payment received for #{updated.invoice_number}",
          body: "#{updated.client_name} · #{Format.money(amount, updated.currency)}",
          path: "/invoices/#{updated.id}",
          dedupe_key: "payment:#{payment_id || "invoice-#{updated.id}"}"
        })

        Webhooks.publish("invoice.paid", updated.id, %{
          invoice_number: updated.invoice_number,
          invoice_id: updated.id,
          # Whole units (rupees, dinars), as integrations have always received it.
          amount: div(amount, QuantumBilling.Currency.unit(updated.currency)),
          payment_id: payment_id,
          client_name: updated.client_name
        })

        {:ok, updated}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # CreditNotes takes the same invoice lock before it inserts a note, so
  # verification and settlement use one balance. A rejected gateway payment
  # still commits its audit entry and notification.
  defp mark_paid(%Invoice{id: id}, payment_id, verify) do
    Repo.transaction(fn ->
      case Repo.one(from(i in Invoice, where: i.id == ^id, lock: "FOR UPDATE")) do
        nil ->
          Repo.rollback(:invoice_not_found)

        invoice ->
          case verify.(invoice) do
            :ok -> settle_locked(invoice, payment_id)
            {:error, reason} -> {:rejected, reason}
          end
      end
    end)
  end

  defp settle_locked(%Invoice{status: "Paid"} = invoice, _payment_id),
    do: {:already_paid, invoice}

  defp settle_locked(%Invoice{status: "Cancelled"}, _payment_id),
    do: Repo.rollback(:invoice_cancelled)

  defp settle_locked(%Invoice{status: "Credited"}, _payment_id),
    do: Repo.rollback(:invoice_credited)

  defp settle_locked(invoice, payment_id) do
    invoice
    |> Ecto.Changeset.change(
      status: "Paid",
      razorpay_payment_id: payment_id,
      settled_amount: payable_amount(invoice)
    )
    |> Repo.update()
    |> case do
      {:ok, updated} -> updated
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end
end
