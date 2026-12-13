defmodule QuantumBilling.Invoices.PayeeSnapshotTest do
  @moduledoc """
  An invoice keeps the bank and UPI details it was issued with (#54): a later
  change in Settings applies to new invoices only, so it can't change where an
  invoice already sent asks the customer to pay.
  """
  # Not async: Settings and the default template are shared by the business.
  use QuantumBilling.DataCase, async: false

  @moduletag :capture_log

  import Phoenix.LiveViewTest

  alias QuantumBilling.AccountsFixtures
  alias QuantumBilling.Backup
  alias QuantumBilling.Invoices
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Payments.QRCode
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.Organization
  alias QuantumBillingWeb.InvoiceDoc.Catalog
  alias QuantumBillingWeb.InvoiceDoc.Document
  alias QuantumBillingWeb.InvoiceDoc.Extras
  alias QuantumBillingWeb.InvoiceDoc.Renderer

  setup do
    scope = AccountsFixtures.owner_scope_fixture()
    set_payee(scope, "1111 2222 3333", "old@okhdfcbank")
    %{scope: scope}
  end

  defp set_payee(scope, account, vpa) do
    {:ok, organization} =
      Settings.update_section(
        Settings.get_organization(),
        %{
          "bank_account_name" => "Acme Traders",
          "bank_name" => "HDFC Bank",
          "bank_account_number" => account,
          "bank_ifsc" => "HDFC0001234"
        },
        :invoice,
        scope: scope
      )

    {:ok, organization} =
      Settings.update_section(organization, %{"upi_vpa" => vpa}, :integrations, scope: scope)

    organization
  end

  defp invoice! do
    {:ok, invoice} =
      Invoices.create_invoice(%{
        "invoice_date" => "2026-12-01",
        "client_name" => "Walk-in customer",
        "place_of_supply" => "Maharashtra (27)",
        "items" => %{
          "0" => %{
            "description" => "Consulting",
            "hsn_sac" => "998313",
            "quantity" => "1",
            "rate" => "1000",
            "tax_rate" => "18"
          }
        }
      })

    invoice
  end

  defp printed(invoice) do
    block = Catalog.new(:payment, "pay")
    doc = %Document{blocks: [block]}
    extras = Extras.build(invoice, doc, organization: Settings.get_organization())
    render_component(&Renderer.document/1, doc: doc, invoice: invoice, extras: extras)
  end

  test "a new invoice copies the business's bank and UPI details" do
    invoice = invoice!()

    assert %{"bank_account_number" => "111122223333", "upi_vpa" => "old@okhdfcbank"} =
             Repo.reload!(invoice).payee_snapshot
  end

  test "an issued invoice keeps its details after the owner changes them", %{scope: scope} do
    issued = invoice!()
    set_payee(scope, "9999 8888 7777", "new@okicici")

    issued = Invoices.get_invoice(issued.id)
    html = printed(issued)
    assert html =~ "111122223333"
    assert html =~ "old@okhdfcbank"
    refute html =~ "999988887777"
    refute html =~ "new@okicici"

    assert {:ok, uri} = QRCode.upi_uri(issued)
    assert uri =~ "pa=old%40okhdfcbank"

    # Invoices issued from now on take the new details.
    fresh = invoice!() |> Map.get(:id) |> Invoices.get_invoice()
    html = printed(fresh)
    assert html =~ "999988887777"
    refute html =~ "111122223333"
    assert {:ok, uri} = QRCode.upi_uri(fresh)
    assert uri =~ "pa=new%40okicici"
  end

  test "a document without a snapshot, such as a quotation, shows the current details" do
    organization = Settings.get_organization()
    assert Organization.with_payee(organization, %Invoice{payee_snapshot: nil}) == organization
    assert Organization.with_payee(organization, %{}) == organization
  end

  describe "backup and restore" do
    test "keeps each invoice's details", %{scope: scope} do
      invoice = invoice!()
      set_payee(scope, "9999 8888 7777", "new@okicici")
      json = Backup.export_json()

      wipe_invoices()
      assert {:ok, _counts} = Backup.restore_json(json)

      assert %{"bank_account_number" => "111122223333", "upi_vpa" => "old@okhdfcbank"} =
               Repo.get!(Invoice, invoice.id).payee_snapshot
    end

    test "fills invoices from an older backup with the restored business's details" do
      invoice = invoice!()

      json =
        Backup.export_json()
        |> Jason.decode!()
        |> update_in(["invoices"], fn rows ->
          Enum.map(rows, &Map.delete(&1, "payee_snapshot"))
        end)
        |> Jason.encode!()

      wipe_invoices()
      assert {:ok, _counts} = Backup.restore_json(json)

      assert %{"bank_account_number" => "111122223333", "upi_vpa" => "old@okhdfcbank"} =
               Repo.get!(Invoice, invoice.id).payee_snapshot
    end
  end

  defp wipe_invoices do
    Repo.delete_all(QuantumBilling.Invoices.InvoiceItem)
    Repo.delete_all(Invoice)
  end
end
