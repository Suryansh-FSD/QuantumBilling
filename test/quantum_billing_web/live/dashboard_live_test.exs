defmodule QuantumBillingWeb.DashboardLiveTest do
  @moduledoc """
  The dashboard, now the only overview page: the Reports page it duplicated is
  gone, and its tax summary, top clients and export moved here.
  """
  use QuantumBillingWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias QuantumBilling.Compliance
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Repo
  alias QuantumBilling.Reports
  alias QuantumBilling.Settings

  setup :register_and_log_in_user

  defp insert_invoice(attrs) do
    Repo.insert!(
      struct(
        %Invoice{
          invoice_number: "INV-#{System.unique_integer([:positive])}",
          invoice_date: Date.utc_today(),
          place_of_supply: "Maharashtra",
          company_state: "Maharashtra",
          client_name: "Acme Corp",
          taxable_value: 1_000_000,
          cgst_amount: 90_000,
          sgst_amount: 90_000,
          grand_total: 1_180_000,
          status: "Draft"
        },
        attrs
      )
    )
  end

  test "carries the tax summary, top clients, compliance and export", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/dashboard")

    assert has_element?(view, "#dashboard-tax-summary")
    assert has_element?(view, "#dashboard-top-clients")
    assert has_element?(view, "#dashboard-export")
    assert has_element?(view, ~s(#export-tax-summary[href^="/reports/export"]))
    assert has_element?(view, ~s(#export-sales-register[href*="Sales+Register"]))
    assert html =~ "Compliance Calendar"
    refute html =~ "Recent Tax Invoices"
  end

  test "shows empty states before anything is billed", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/dashboard")

    assert view |> element("#dashboard-tax-summary") |> render() =~ "No tax to summarise yet"
    assert view |> element("#dashboard-top-clients") |> render() =~ "No clients billed yet"
  end

  test "the status donut counts every invoice, Pending and Failed included", %{conn: conn} do
    insert_invoice(%{status: "Draft"})
    insert_invoice(%{status: "Pending E-Invoice"})
    insert_invoice(%{status: "E-Invoice Failed", grand_total: 500_000})

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    donut = "#dashboard-status-donut"
    ring = view |> element("#{donut} svg") |> render()
    assert ring =~ "Pending E-Invoice: 1"
    assert ring =~ "E-Invoice Failed: 1"

    # Three segments, and the centre says three: the ring and the number agree.
    assert view |> element("#{donut} [data-centre=''] span", "3") |> has_element?()

    # Each legend row filters the invoice list to its status.
    assert has_element?(view, ~s(#{donut} a[href="/invoices?status=Pending+E-Invoice"]))
    assert has_element?(view, ~s(#{donut} a[href="/invoices?status=E-Invoice+Failed"]))
    assert has_element?(view, ~s(#{donut} a[href="/invoices?status=Draft"]), "Draft")
  end

  test "the Paid legend row opens the invoice list filtered to paid invoices", %{conn: conn} do
    paid = insert_invoice(%{status: "Paid"})
    draft = insert_invoice(%{status: "Draft"})

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    {:ok, list, _html} =
      view
      |> element(~s(#dashboard-status-donut a[href="/invoices?status=Paid"]))
      |> render_click()
      |> follow_redirect(conn, ~p"/invoices?status=Paid")

    assert has_element?(list, "#invoice-#{paid.id}")
    refute has_element?(list, "#invoice-#{draft.id}")
  end

  test "status amounts show in the one currency every invoice bills in", %{conn: conn} do
    insert_invoice(%{status: "Draft", currency: "USD", grand_total: 50_000})
    insert_invoice(%{status: "Paid", currency: "USD", grand_total: 20_000})

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    donut = view |> element("#dashboard-status-donut") |> render()
    assert donut =~ QuantumBillingWeb.Format.money(70_000, "USD")
    assert donut =~ QuantumBillingWeb.Format.money(20_000, "USD")
  end

  test "status amounts are left out rather than added across currencies", %{conn: conn} do
    insert_invoice(%{status: "Draft", currency: "INR", grand_total: 1_180_000})
    insert_invoice(%{status: "Draft", currency: "USD", grand_total: 50_000})

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    donut = view |> element("#dashboard-status-donut") |> render()
    # Both invoices are still counted.
    assert view |> element("#dashboard-status-donut [data-centre=''] span", "2") |> has_element?()
    refute donut =~ QuantumBillingWeb.Format.money(1_230_000, "INR")
    refute donut =~ QuantumBillingWeb.Format.money(1_180_000, "INR")
    refute donut =~ QuantumBillingWeb.Format.money(50_000, "USD")
  end

  test "summarises this year's tax and ranks its clients", %{conn: conn} do
    insert_invoice(%{client_name: "Acme Corp"})
    insert_invoice(%{client_name: "Beta Ltd", taxable_value: 5_000_000})

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    tax = view |> element("#dashboard-tax-summary") |> render()
    assert tax =~ "CGST + SGST"

    # The Total sits in the footer, at the bottom of the card, not among the types.
    assert has_element?(view, "#dashboard-tax-summary tfoot#dashboard-tax-total tr", "Total")
    refute has_element?(view, "#dashboard-tax-summary tbody tr", "Total")

    clients = view |> element("#dashboard-top-clients") |> render()
    assert clients =~ "Beta Ltd"
    assert clients =~ "Acme Corp"
    # Highest value first.
    assert :binary.match(clients, "Beta Ltd") < :binary.match(clients, "Acme Corp")
  end

  test "a VAT business keeps the calendar year", %{conn: conn} do
    {:ok, _organization} =
      Settings.update_section(
        Settings.get_organization(),
        %{"tax_regime" => "vat", "vat_country" => "AE", "vat_number" => "100123456700003"},
        :tax
      )

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    assert view |> element("#dashboard-top-clients") |> render() =~
             Reports.range_label("This Year", Compliance.local_date())

    assert view |> element("#export-tax-summary") |> render() =~ "this year"
    assert has_element?(view, ~s(#export-tax-summary[href*="This+Year"]))
  end

  test "is the home page", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/")

    assert html =~ "Overview of your GST invoicing and compliance"
  end

  test "shows empty states instead of invented figures", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/dashboard")

    # Nothing has been billed, so the chart and the invoice list say so rather
    # than drawing six months of zeros.
    assert html =~ "No invoice data yet"
    assert html =~ "No invoices yet"

    refute html =~ "V2V Technologies"
    refute html =~ "INV-2024-"
    refute html =~ "15,489"
  end

  test "headlines the figures and the statutory deadlines", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/dashboard")

    assert html =~ "Current Month Tax Liability"
    assert html =~ "Outstanding Receivables"
    assert html =~ "Pending GST Returns"

    for {id, label} <- [
          {"#stat-invoices-issued", "Invoices Issued"},
          {"#stat-tax-liability", "Current Month Tax Liability"},
          {"#stat-outstanding-receivables", "Outstanding Receivables"},
          {"#stat-pending-returns", "Pending GST Returns"}
        ] do
      assert has_element?(view, id, label)
    end

    # GST return dates are statutory, so they exist on day one.
    assert html =~ "GSTR-3B" or html =~ "GSTR-1" or html =~ "GSTR-9"
    assert html =~ "Due in" or html =~ "Due today" or html =~ "Overdue by"
  end

  test "the Reports page is gone from the sidebar and the router", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/dashboard")

    refute html =~ ~s(href="/reports")
    assert conn |> get("/reports") |> response(404)
  end
end
