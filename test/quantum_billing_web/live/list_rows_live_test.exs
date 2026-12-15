defmodule QuantumBillingWeb.ListRowsLiveTest do
  @moduledoc """
  The list tables' Twenty details: an S.No serial header, a visible Actions
  header, a `+ Add New` row under the entries, and a highlighted draft row
  right above it while a new record is open in the side panel.
  """
  use QuantumBillingWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import QuantumBilling.ApiFixtures, only: [client_fixture: 1]
  import QuantumBilling.QuotationsFixtures

  alias QuantumBilling.Invoices
  alias QuantumBilling.Settings

  setup :register_and_log_in_user

  setup do
    {:ok, _} =
      Settings.update_section(
        Settings.get_organization(),
        %{
          "company_name" => "ABC Solutions Private Limited",
          "gstin" => "27AABCA1234A1Z5",
          "pan" => "AABCA1234A",
          "state" => "Maharashtra (27)"
        },
        :general
      )

    :ok
  end

  defp invoice! do
    {:ok, invoice} =
      Invoices.create_invoice(%{
        "invoice_type" => "Tax Invoice",
        "invoice_date" => "2024-05-28",
        "due_date" => "2024-06-12",
        "place_of_supply" => "Maharashtra (27)",
        "client_name" => "V2V Technologies",
        "client_gstin" => "27AAACP8542D1ZS",
        "items" => %{
          "0" => %{
            "description" => "Web Development Services",
            "hsn_sac" => "998313",
            "quantity" => "1",
            "unit" => "Nos",
            "rate" => "50000",
            "tax_rate" => "18",
            "position" => "0"
          }
        }
      })

    invoice
  end

  defp headers(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("thead th")
    |> Enum.map(&String.trim(LazyHTML.text(&1)))
  end

  describe "invoices" do
    test "S.No and Actions are named, and Add New is the last row", %{conn: conn} do
      invoice = invoice!()
      {:ok, view, _html} = live(conn, ~p"/invoices")

      assert ["S.No", "Invoice" | _] = headers(view)
      assert List.last(headers(view)) == "Actions"
      assert has_element?(view, "#invoice-#{invoice.id} + tr #invoices-add-new")
      assert has_element?(view, "tbody tr:last-child #invoices-add-new")
      refute has_element?(view, "#invoices-draft")
    end

    test "a new invoice shows a draft row above Add New until the panel closes",
         %{conn: conn} do
      invoice!()
      {:ok, view, _html} = live(conn, ~p"/invoices")

      view |> element("#invoices-add-new") |> render_click()
      assert_patch(view, ~p"/invoices/new")

      assert has_element?(view, "#invoices-draft", "Untitled invoice")
      assert has_element?(view, "#invoices-draft + tr #invoices-add-new")

      render_patch(view, ~p"/invoices")
      refute has_element?(view, "#invoices-draft")
    end

    test "the draft row shows even when there are no invoices yet", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/invoices/new")

      assert has_element?(view, "#invoices-draft")
      assert has_element?(view, "#invoices-add-new")
    end
  end

  describe "quotations" do
    test "S.No leads, Actions is named, and the draft row sits above Add New", %{
      conn: conn,
      scope: scope
    } do
      quotation = quotation_fixture(scope)
      {:ok, view, _html} = live(conn, ~p"/quotations")

      assert ["S.No", "Quotation" | _] = headers(view)
      assert List.last(headers(view)) == "Actions"
      assert has_element?(view, "#quotations #quotation-#{quotation.id}")
      assert has_element?(view, "#quotations-tail tr:last-child #quotations-add-new")
      refute has_element?(view, "#quotations-draft")

      {:ok, view, _html} = live(conn, ~p"/quotations/new")
      assert has_element?(view, "#quotations-tail #quotations-draft", "Untitled quotation")
      assert has_element?(view, "#quotations-draft + tr #quotations-add-new")
    end
  end

  describe "clients" do
    test "the draft row moved under the entries, above Add New", %{conn: conn} do
      client = client_fixture(%{})
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      assert ["S.No" | _] = headers(view)
      assert List.last(headers(view)) == "Actions"
      assert has_element?(view, "#client-#{client.id} + #clients-draft")
      assert has_element?(view, "#clients-draft + tr #clients-add-new")
    end
  end
end
