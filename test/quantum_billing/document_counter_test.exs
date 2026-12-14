defmodule QuantumBilling.DocumentCounterTest do
  use QuantumBilling.DataCase, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias QuantumBilling.Backup
  alias QuantumBilling.Clients.Client
  alias QuantumBilling.Compliance.GSTNExporter
  alias QuantumBilling.CreditNotes
  alias QuantumBilling.Invoices
  alias QuantumBilling.Quotations
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.DocumentCounter

  test "allocates separate series from the document date and resumes for a backdate" do
    march = ~D[2026-03-31]
    april = ~D[2026-04-01]

    assert {:ok, "INV/25-26/0001", "2025-26"} = issue("invoice", "INV/{FY}/", march)
    assert {:ok, "INV/26-27/0001", "2026-27"} = issue("invoice", "INV/{FY}/", april)
    assert {:ok, "INV/25-26/0002", "2025-26"} = issue("invoice", "INV/{FY}/", march)
    assert {:ok, "CN/25-26/0001", "2025-26"} = issue("credit", "CN/{FY}/", march)
    assert {:ok, "DN/25-26/0001", "2025-26"} = issue("debit", "DN/{FY}/", march)
    assert {:ok, "Q/25-26/0001", "2025-26"} = issue("quotation", "Q/{FY}/", march)
  end

  test "substitutes dates and preserves the separator and period for fixed prefixes" do
    march = ~D[2026-03-31]

    assert {:ok, "I/2025-26-0001"} = DocumentCounter.render("I/{FYYY}", march, 1, 4)
    assert {:ok, "I/2603/0001"} = DocumentCounter.render("I/{YY}{MM}/", march, 1, 4)
    assert {:ok, "INV-0001"} = DocumentCounter.render("INV", march, 1, 4)
    assert DocumentCounter.period_key("I/{YY}{MM}/", march) == "all"
    assert {:error, :invalid_document_number} = DocumentCounter.render("I/{UNKNOWN}", march, 1, 4)
    assert {:error, :legacy_series} = issue("invoice", "INV", march)
  end

  test "exhaustion and failed issuance leave the next number intact" do
    date = ~D[2026-04-01]
    prefix = "I1234567/{FY}/"

    Repo.insert!(%DocumentCounter{series: "quotation", period_key: "2026-27", next_number: 9})
    assert {:ok, "I1234567/26-27/9", "2026-27"} = issue("quotation", prefix, date, 0)
    assert {:error, :invalid_document_number} = issue("quotation", prefix, date, 0)
    assert Repo.get_by!(DocumentCounter, series: "quotation").next_number == 10

    assert {:error, :failed_insert} =
             Repo.transaction(fn ->
               assert {:ok, "I/26-27/0001", "2026-27"} =
                        DocumentCounter.allocate("invoice", "I/{FY}/", date, 4)

               Repo.rollback(:failed_insert)
             end)

    assert {:ok, "I/26-27/0001", "2026-27"} = issue("invoice", "I/{FY}/", date)
  end

  test "concurrent transactions allocate gap-free numbers for a new period" do
    business = Repo.business()
    date = ~D[2099-04-01]
    period = "2099-00"

    try do
      transactions =
        1..4
        |> Enum.map(fn _ ->
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              Repo.with_business(business, fn -> issue("invoice", "INV/{FY}/", date) end)
            end)
          end)
        end)
        |> Task.await_many()

      assert Enum.sort(transactions) ==
               for(n <- 1..4, do: {:ok, "INV/99-00/000#{n}", period})
    after
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from counter in DocumentCounter, where: counter.period_key == ^period)
      end)
    end
  end

  test "keeps period counters across a backup restore" do
    date = ~D[2026-04-01]
    assert {:ok, "INV/26-27/0001", "2026-27"} = issue("invoice", "INV/{FY}/", date)
    backup = Backup.export_json()
    assert {:ok, %{document_counters: 1}} = Backup.restore_json(backup)
    assert {:ok, "INV/26-27/0002", "2026-27"} = issue("invoice", "INV/{FY}/", date)
  end

  test "issues and restores real invoices across the financial-year boundary" do
    assert {:ok, _organization} =
             Settings.update_section(
               Settings.ensure_organization(),
               %{
                 "company_name" => "Example Supplies",
                 "state" => "Maharashtra (27)",
                 "gstin" => "27AABCA1234A1Z5"
               },
               :general
             )

    assert {:ok, _organization} =
             Settings.update_section(
               Settings.get_organization(),
               %{"invoice_prefix" => "INV/{FY}/"},
               :invoice
             )

    assert {:ok, last} = Invoices.create_invoice(invoice_attrs("2026-03-31"))
    assert {:ok, first} = Invoices.create_invoice(invoice_attrs("2026-04-01"))
    assert {:ok, backdated} = Invoices.create_invoice(invoice_attrs("2026-03-31"))
    assert {last.invoice_number, last.numbering_period} == {"INV/25-26/0001", "2025-26"}
    assert {first.invoice_number, first.numbering_period} == {"INV/26-27/0001", "2026-27"}
    assert backdated.invoice_number == "INV/25-26/0002"

    assert {:error, changeset} = Invoices.update_invoice(last, %{"invoice_date" => "2026-04-01"})
    assert {_, _} = changeset.errors[:invoice_date]

    for invoice <- [last, first, backdated] do
      invoice |> Ecto.Changeset.change(status: "Sent") |> Repo.update!()
    end

    assert {:ok, march} = GSTNExporter.generate_gstr1_json("032026")
    assert {:ok, april} = GSTNExporter.generate_gstr1_json("042026")

    assert %{
             "doc_det" => [%{"docs" => [%{"from" => "INV/25-26/0001", "to" => "INV/25-26/0002"}]}]
           } = march["doc_issue"]

    assert %{
             "doc_det" => [%{"docs" => [%{"from" => "INV/26-27/0001", "to" => "INV/26-27/0001"}]}]
           } = april["doc_issue"]

    backup = Backup.export_json() |> Jason.decode!() |> Map.delete("document_counters")
    assert {:ok, %{document_counters: 2}} = Backup.restore_json(Jason.encode!(backup))
    assert {:ok, next} = Invoices.create_invoice(invoice_attrs("2026-03-31"))
    assert next.invoice_number == "INV/25-26/0003"
  end

  test "renders month and calendar year tokens while keeping the existing legacy counter" do
    org = Settings.ensure_organization()

    assert {:ok, _} =
             Settings.update_section(
               org,
               %{"invoice_prefix" => "I/{YY}{MM}/", "invoice_next_number" => "42"},
               :invoice
             )

    assert {:ok, march} = Invoices.create_invoice(invoice_attrs("2026-03-31"))
    assert {:ok, april} = Invoices.create_invoice(invoice_attrs("2026-04-01"))
    assert {march.invoice_number, march.numbering_period} == {"I/2603/0042", "all"}
    assert {april.invoice_number, april.numbering_period} == {"I/2604/0043", "all"}
  end

  test "issues notes and quotations with their own financial-year series" do
    org = Settings.ensure_organization()

    assert {:ok, _} =
             Settings.update_section(
               org,
               %{
                 "credit_note_prefix" => "CN/{FY}/",
                 "debit_note_prefix" => "DN/{FY}/",
                 "quotation_prefix" => "QT/{FY}/"
               },
               :invoice
             )

    client = Repo.insert!(%Client{name: "Example Buyer"})

    assert {:ok, invoice} =
             Invoices.create_invoice(Map.put(invoice_attrs("2026-04-01"), "client_id", client.id))

    assert {:ok, credit} =
             CreditNotes.create_credit_note_for_invoice(invoice, %{
               "note_type" => "Credit",
               "grand_total" => "10"
             })

    assert {:ok, debit} =
             CreditNotes.create_credit_note_for_invoice(invoice, %{
               "note_type" => "Debit",
               "grand_total" => "10"
             })

    assert {:ok, credit.note_number} == DocumentCounter.render("CN/{FY}/", credit.note_date, 1, 4)
    assert {:ok, debit.note_number} == DocumentCounter.render("DN/{FY}/", debit.note_date, 1, 4)
    assert credit.numbering_period == debit.numbering_period

    quotation_attrs =
      Map.merge(invoice_attrs("2026-04-01"), %{
        "quotation_date" => "2026-04-01",
        "valid_until" => "2026-04-30"
      })

    assert {:ok, quote} = Quotations.create_quotation(nil, quotation_attrs)
    assert {quote.number, quote.numbering_period} == {"QT/26-27/0001", "2026-27"}

    assert {:error, changeset} =
             Quotations.update_quotation(nil, quote, %{"quotation_date" => "2026-03-31"})

    assert {_, _} = changeset.errors[:quotation_date]
  end

  defp invoice_attrs(date) do
    %{
      "invoice_date" => date,
      "client_name" => "Example Buyer",
      "place_of_supply" => "Maharashtra (27)",
      "items" => %{
        "0" => %{
          "description" => "Consulting",
          "hsn_sac" => "998313",
          "quantity" => "1",
          "unit" => "Nos",
          "rate" => "1000",
          "tax_rate" => "18"
        }
      }
    }
  end

  defp issue(series, prefix, date, padding \\ 4) do
    {:ok, result} =
      Repo.transaction(fn -> DocumentCounter.allocate(series, prefix, date, padding) end)

    result
  end
end
