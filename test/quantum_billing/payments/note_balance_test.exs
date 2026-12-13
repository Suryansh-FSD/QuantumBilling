defmodule QuantumBilling.Payments.NoteBalanceTest do
  use QuantumBilling.DataCase, async: false

  alias QuantumBilling.Clients.Client
  alias QuantumBilling.CreditNotes
  alias QuantumBilling.Invoices
  alias QuantumBilling.Payments
  alias QuantumBilling.Payments.QRCode
  alias QuantumBilling.Settings

  setup do
    {:ok, _} =
      Settings.update_section(
        Settings.ensure_organization(),
        %{"state" => "Maharashtra (27)", "company_name" => "Example Supplies"},
        :general
      )

    :ok
  end

  defp invoice(items, attrs) do
    params = %{
      "invoice_date" => "2026-11-12",
      "client_name" => "Example Buyer",
      "place_of_supply" => "Maharashtra (27)",
      "items" => items
    }

    {:ok, invoice} = Invoices.create_invoice(Map.merge(params, attrs))
    invoice
  end

  defp bolts(unit, quantity, rate) do
    %{
      "description" => "Bolts",
      "hsn_sac" => "731815",
      "unit" => unit,
      "quantity" => quantity,
      "rate" => rate,
      "tax_rate" => "18"
    }
  end

  test "payment requests use the amount owed after a partial credit note" do
    {:ok, _} =
      Settings.update_section(
        Settings.get_organization(),
        %{
          "upi_vpa" => "example@bank",
          "razorpay_key_id" => "rzp_test_local_only",
          "razorpay_key_secret" => "local-stub-only"
        },
        :integrations,
        scope: QuantumBilling.AccountsFixtures.owner_scope_fixture()
      )

    client = Repo.insert!(%Client{name: "Example Buyer"})

    invoice =
      invoice(%{"0" => bolts("Pcs", "1", "1000")}, %{"client_id" => client.id})

    assert invoice.grand_total == 118_000

    assert {:ok, _} =
             CreditNotes.create_credit_note_for_invoice(invoice, %{"grand_total" => "236"})

    assert QuantumBilling.Clients.outstanding(client) == 94_400

    original_options = Req.default_options()
    Req.default_options(Keyword.put(original_options, :plug, {Req.Test, __MODULE__}))
    on_exit(fn -> Req.default_options(original_options) end)
    receiver = self()

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(receiver, {:gateway_request, Jason.decode!(body)})
      Req.Test.json(conn, %{"id" => "plink_local", "short_url" => "https://rzp.io/i/local"})
    end)

    assert {:ok, _updated} = Payments.generate_payment_link(invoice)
    assert_received {:gateway_request, gateway_request}

    assert {:ok, upi} = QRCode.upi_uri(invoice)

    upi_amount =
      upi |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("am")

    assert gateway_request["amount"] == 94_400
    assert upi_amount == "944.00"

    second = invoice(%{"0" => bolts("Pcs", "1", "1000")}, %{"client_id" => client.id})

    assert {:error, :partial_payment} =
             Payments.record_payment(invoice, "local-settlement", 94_399)

    assert {:ok, %{status: "Paid", settled_amount: 94_400, grand_total: 118_000}} =
             Payments.record_payment(invoice, "local-settlement", 94_400)

    assert QuantumBilling.Clients.outstanding(client) == second.grand_total

    assert {:ok, _note} =
             CreditNotes.create_credit_note_for_invoice(invoice, %{"grand_total" => "118"})

    assert QuantumBilling.Clients.outstanding(client) == second.grand_total - 11_800
  end

  test "reconciles a gateway payment for the balance after a debit note" do
    client = Repo.insert!(%Client{name: "Example Buyer"})
    sale = invoice(%{"0" => bolts("Pcs", "1", "1000")}, %{"client_id" => client.id})

    assert {:ok, _note} =
             CreditNotes.create_credit_note_for_invoice(sale, %{
               "note_type" => "Debit",
               "grand_total" => "236"
             })

    assert {:ok, linked} = Payments.generate_payment_link(sale)
    assert linked.razorpay_payment_link_amount == 141_600
    assert {:ok, %{razorpay_payment_link_id: link_id}} = Payments.generate_payment_link(sale)
    assert link_id == linked.razorpay_payment_link_id

    assert {:error, :amount_mismatch} =
             Payments.process_razorpay_webhook(payment_event(linked, 118_000))

    assert {:ok, %{status: "Paid", settled_amount: 141_600, grand_total: 118_000} = paid} =
             Payments.process_razorpay_webhook(payment_event(linked, 141_600))

    assert {:ok, %{settled_amount: 141_600}} =
             Payments.process_razorpay_webhook(payment_event(linked, 141_600))

    assert paid.razorpay_payment_id == "pay_local"
    assert QuantumBilling.Clients.outstanding(client) == 0
  end

  describe "a payment link for an amount no longer due" do
    setup do
      {:ok, _} =
        Settings.update_section(
          Settings.get_organization(),
          %{
            "razorpay_key_id" => "rzp_test_local_only",
            "razorpay_key_secret" => "local-stub-only"
          },
          :integrations,
          scope: QuantumBilling.AccountsFixtures.owner_scope_fixture()
        )

      original_options = Req.default_options()
      Req.default_options(Keyword.put(original_options, :plug, {Req.Test, __MODULE__}))
      on_exit(fn -> Req.default_options(original_options) end)
      receiver = self()

      # Creates answer with a link named after its amount; cancels are reported.
      Req.Test.stub(__MODULE__, fn conn ->
        case String.split(conn.request_path, "/", trim: true) do
          ["v1", "payment_links", link_id, "cancel"] ->
            send(receiver, {:cancelled, link_id})
            Req.Test.json(conn, %{"id" => link_id, "status" => "cancelled"})

          ["v1", "payment_links"] ->
            {:ok, body, conn} = Plug.Conn.read_body(conn)
            request = Jason.decode!(body)
            send(receiver, {:created, request})
            link_id = "plink_#{request["amount"]}"
            Req.Test.json(conn, %{"id" => link_id, "short_url" => "https://rzp.io/i/#{link_id}"})
        end
      end)

      :ok
    end

    test "a note withdraws the link and cancels it, and the next one asks for the balance" do
      client = Repo.insert!(%Client{name: "Example Buyer"})
      sale = invoice(%{"0" => bolts("Pcs", "1", "1000")}, %{"client_id" => client.id})

      assert {:ok, old} = Payments.generate_payment_link(sale)
      assert_received {:created, %{"amount" => 118_000, "reference_id" => reference}}
      assert reference == sale.invoice_number

      assert {:ok, _note} =
               CreditNotes.create_credit_note_for_invoice(sale, %{"grand_total" => "236"})

      assert_received {:cancelled, "plink_118000"}

      # The id stays, so a payment on the old link is still matched and refused.
      withdrawn = Repo.reload!(sale)
      assert withdrawn.razorpay_payment_link_id == "plink_118000"
      assert withdrawn.razorpay_payment_url == nil

      assert {:error, :stale_payment_link} =
               Payments.process_razorpay_webhook(payment_event(old, 118_000))

      assert {:ok, new} = Payments.generate_payment_link(withdrawn)
      assert_received {:created, %{"amount" => 94_400, "reference_id" => new_reference} = request}
      assert request["notes"]["invoice_number"] == sale.invoice_number
      assert String.starts_with?(new_reference, sale.invoice_number <> "-")
      assert String.length(new_reference) <= 40
      # Already cancelled when the note withdrew it.
      refute_received {:cancelled, _link_id}

      assert new.razorpay_payment_link_id == "plink_94400"
      assert new.razorpay_payment_link_amount == 94_400
      assert {:ok, ^new} = Payments.generate_payment_link(new)
      refute_received {:created, _request}

      assert {:error, :amount_mismatch} =
               Payments.process_razorpay_webhook(
                 payment_event(old, 118_000, payment_id: "pay_after_replacement")
               )

      assert Repo.reload!(sale).status == "Draft"

      assert {:ok, %{status: "Paid", settled_amount: 94_400}} =
               Payments.process_razorpay_webhook(
                 payment_event(new, 94_400, reference: new_reference, payment_id: "pay_new")
               )
    end

    test "a link left stale before notes withdrew links is replaced and cancelled" do
      client = Repo.insert!(%Client{name: "Example Buyer"})
      sale = invoice(%{"0" => bolts("Pcs", "1", "1000")}, %{"client_id" => client.id})

      assert {:ok, _note} =
               CreditNotes.create_credit_note_for_invoice(sale, %{"grand_total" => "10"})

      legacy =
        sale
        |> Repo.reload!()
        |> Ecto.Changeset.change(
          razorpay_payment_link_id: "plink_legacy",
          razorpay_payment_url: "https://rzp.io/i/legacy"
        )
        |> Repo.update!()

      assert {:ok, new} = Payments.generate_payment_link(legacy)
      assert_received {:created, %{"amount" => 117_000}}
      assert_received {:cancelled, "plink_legacy"}
      assert new.razorpay_payment_link_id == "plink_117000"

      assert {:error, :unknown_payment_link} =
               Payments.process_razorpay_webhook(payment_event(legacy, 118_000))

      assert Repo.reload!(sale).status == "Draft"
    end

    test "a note that credits the whole invoice cancels its link" do
      client = Repo.insert!(%Client{name: "Example Buyer"})
      sale = invoice(%{"0" => bolts("Pcs", "1", "1000")}, %{"client_id" => client.id})
      assert {:ok, _linked} = Payments.generate_payment_link(sale)

      assert {:ok, _note} =
               CreditNotes.create_credit_note_for_invoice(sale, %{"grand_total" => "1180"})

      assert_received {:cancelled, "plink_118000"}
      assert %{status: "Credited", razorpay_payment_url: nil} = Repo.reload!(sale)
    end

    test "a paid invoice keeps its link when a note follows" do
      client = Repo.insert!(%Client{name: "Example Buyer"})
      sale = invoice(%{"0" => bolts("Pcs", "1", "1000")}, %{"client_id" => client.id})
      assert {:ok, linked} = Payments.generate_payment_link(sale)

      assert {:ok, %{status: "Paid"}} =
               Payments.process_razorpay_webhook(payment_event(linked, 118_000))

      assert {:ok, _note} =
               CreditNotes.create_credit_note_for_invoice(sale, %{"grand_total" => "236"})

      refute_received {:cancelled, _link_id}
      assert Repo.reload!(sale).razorpay_payment_url == linked.razorpay_payment_url
    end
  end

  defp payment_event(invoice, amount, opts \\ []) do
    %{
      "event" => "payment_link.paid",
      "payload" => %{
        "payment_link" => %{
          "entity" => %{
            "id" => invoice.razorpay_payment_link_id,
            "reference_id" => Keyword.get(opts, :reference, invoice.invoice_number),
            "notes" => %{"invoice_number" => invoice.invoice_number},
            "amount_paid" => amount,
            "currency" => "INR"
          }
        },
        "payment" => %{"entity" => %{"id" => Keyword.get(opts, :payment_id, "pay_local")}}
      }
    }
  end
end
