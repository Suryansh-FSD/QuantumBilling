defmodule QuantumBillingWeb.BusinessLocalDatesTest do
  use QuantumBillingWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias QuantumBilling.Compliance
  alias QuantumBilling.Compliance.Task
  alias QuantumBilling.Invoices
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Repo
  alias QuantumBilling.Reports
  alias QuantumBilling.Settings

  @now ~U[2026-11-30 19:30:00Z]
  @today ~D[2026-12-01]

  setup :register_and_log_in_user

  setup do
    previous_clock = Application.fetch_env(:quantum_billing, :compliance_clock)
    Application.put_env(:quantum_billing, :compliance_clock, fn -> @now end)

    on_exit(fn ->
      case previous_clock do
        {:ok, clock} -> Application.put_env(:quantum_billing, :compliance_clock, clock)
        :error -> Application.delete_env(:quantum_billing, :compliance_clock)
      end
    end)
  end

  test "the new invoice uses the local day for its invoice and due dates", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/invoices/new")

    assert has_element?(view, ~s(input[name="invoice[invoice_date]"][value="2026-12-01"]))
    assert has_element?(view, ~s(input[name="invoice[due_date]"][value="2026-12-31"]))
  end

  test "a London business's new invoice is dated by British Summer Time", %{conn: conn} do
    {:ok, _org} =
      Settings.update_section(
        Settings.get_organization(),
        %{"company_name" => "Thames Ltd", "timezone" => "Europe/London"},
        :general
      )

    # 23:30 UTC on 15 July is 00:30 BST on the 16th.
    Application.put_env(:quantum_billing, :compliance_clock, fn -> ~U[2026-07-15 23:30:00Z] end)
    {:ok, view, _html} = live(conn, ~p"/invoices/new")

    assert has_element?(view, ~s(input[name="invoice[invoice_date]"][value="2026-07-16"]))
  end

  test "the dashboard and invoice queries use December while UTC is still in November",
       %{conn: conn} do
    insert_invoice("INV-NOV-A", ~D[2026-11-16])
    insert_invoice("INV-NOV-B", ~D[2026-11-30])
    insert_invoice("INV-DEC-A", @today)

    {:ok, view, html} = live(conn, ~p"/dashboard")

    assert html =~ "1 this month"
    assert has_element?(view, "#dashboard-tax-trend-sweep")
    assert html =~ ~r/>\s*Dec\s*<\/span>/
    assert %{count: 1} = Invoices.month_totals()
    assert %{count: 2} = Invoices.month_totals(~D[2026-11-30])
    assert [%{label: "Dec", cgst_sgst: 1_800}] = Invoices.monthly_tax_split(1)
  end

  test "reports use the local year at midnight in January" do
    Application.put_env(:quantum_billing, :compliance_clock, fn -> ~U[2026-12-31 19:30:00Z] end)

    insert_invoice("INV-OLD-YEAR", ~D[2026-12-31])
    insert_invoice("INV-NEW-YEAR", ~D[2027-01-01])

    assert Reports.range_bounds("This Year") == {~D[2027-01-01], ~D[2027-12-31]}
    assert [%{value: 11_800}] = Reports.top_client_totals(Reports.default_filters(true))
  end

  test "reports use the local financial year at midnight on 1 April" do
    Application.put_env(:quantum_billing, :compliance_clock, fn -> ~U[2027-03-31 19:30:00Z] end)

    insert_invoice("INV-OLD-FY", ~D[2027-03-31])
    insert_invoice("INV-NEW-FY", ~D[2027-04-01])

    assert Reports.range_bounds("This Financial Year") == {~D[2027-04-01], ~D[2028-03-31]}
    assert [%{value: 11_800}] = Reports.top_client_totals(Reports.default_filters())
  end

  test "a GST business's dashboard and export cover the financial year", %{conn: conn} do
    # 1 December 2026 in India: the financial year began on 1 April 2026.
    insert_invoice("INV-LAST-FY", ~D[2026-03-31], client_name: "Last Year Ltd", status: "Sent")
    insert_invoice("INV-THIS-FY", ~D[2026-04-01], client_name: "This Year Ltd", status: "Sent")

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    clients = view |> element("#dashboard-top-clients") |> render()
    assert clients =~ "This Year Ltd"
    refute clients =~ "Last Year Ltd"
    assert clients =~ Reports.range_label("This Financial Year", @today)
    assert view |> element("#export-tax-summary") |> render() =~ "this financial year"
    assert has_element?(view, ~s(#export-tax-summary[href*="This+Financial+Year"]))
    assert has_element?(view, ~s(#export-sales-register[href*="This+Financial+Year"]))

    conn = get(conn, ~p"/reports/export?#{[report_type: "Sales Register"]}")

    assert [disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ "gst-sales-register-this-financial-year.csv"

    body = response(conn, 200)
    assert body =~ "INV-THIS-FY"
    refute body =~ "INV-LAST-FY"
  end

  test "an empty dashboard names the financial year", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/dashboard")

    assert view |> element("#dashboard-top-clients") |> render() =~
             "highest-billed clients this financial year"
  end

  test "the dashboard leaves cancelled invoices out of the tax summary and top clients",
       %{conn: conn} do
    insert_invoice("INV-LIVE", @today,
      client_name: "Live Co",
      status: "Draft",
      taxable_value: 1_000_000,
      cgst_amount: 90_000,
      sgst_amount: 90_000,
      grand_total: 1_180_000
    )

    insert_invoice("INV-CANCELLED", @today,
      client_name: "Cancelled Co",
      status: "Cancelled",
      taxable_value: 5_000_000,
      cgst_amount: 90_000,
      sgst_amount: 90_000,
      grand_total: 5_180_000
    )

    {:ok, view, _html} = live(conn, ~p"/dashboard")

    tax = view |> element("#dashboard-tax-summary") |> render()
    assert tax =~ "10,000"
    refute tax =~ "60,000"

    clients = view |> element("#dashboard-top-clients") |> render()
    assert clients =~ "Live Co"
    refute clients =~ "Cancelled Co"

    # The headline card already left it out.
    tax_liability = view |> element("#stat-tax-liability") |> render()
    assert tax_liability =~ "1,800"
    refute tax_liability =~ "3,600"
  end

  test "the tax summary export leaves cancelled invoices out", %{conn: conn} do
    for {status, taxable, half_tax} <- [{"Sent", 100_000, 9_000}, {"Cancelled", 200_000, 15_000}] do
      QuantumBilling.ApiFixtures.invoice_fixture(%{
        invoice_date: @today,
        place_of_supply: "Maharashtra (27)",
        company_state: "Maharashtra (27)",
        taxable_value: taxable,
        cgst_amount: half_tax,
        sgst_amount: half_tax,
        status: status
      })
    end

    total_line = fn params ->
      conn
      |> get(~p"/reports/export?#{params}")
      |> response(200)
      |> String.split("\r\n")
      |> Enum.find(&String.starts_with?(&1, "Total,"))
    end

    assert total_line.(date_range: "This Month") == "Total,1000.00,90.00,90.00,,180.00"

    assert total_line.(date_range: "This Month", status: "Cancelled") ==
             "Total,2000.00,150.00,150.00,,300.00"
  end

  test "the Filed on picker allows the same local day as filing validation", %{conn: conn} do
    {:ok, org} =
      Settings.update_section(
        Settings.get_organization(),
        %{"gstin" => "27AABCA1234A1Z5", "company_name" => "Northwind Supply Co"},
        :general
      )

    obligation = @today |> Compliance.tracked_obligations(org) |> Enum.min_by(& &1.due_date, Date)
    {:ok, view, _html} = live(conn, ~p"/compliance")

    view
    |> element("#view-obligation-#{obligation.type}-#{obligation.due_date}")
    |> render_click()

    view |> element("#mark-filed-button") |> render_click()

    assert has_element?(
             view,
             ~s(#filing-form input[type="date"][max="2026-12-01"][value="2026-12-01"])
           )

    view
    |> form("#filing-form", filing: %{filed_on: "2026-12-01"})
    |> render_submit()

    assert has_element?(view, "#obligation-detail-status", "Filed")
  end

  test "compliance marks a task due on the previous local day as overdue", %{conn: conn} do
    task = Repo.insert!(%Task{title: "Renew trade licence", due_date: ~D[2026-11-30]})
    {:ok, view, _html} = live(conn, ~p"/compliance")

    assert has_element?(view, "#task-#{task.id}", "Overdue")
    assert [%{days_until: -1}] = Compliance.upcoming([Compliance.task_row(task, @today)])
  end

  test "recurring billing bills on the local day, not the UTC day or a later one" do
    client = Repo.insert!(%QuantumBilling.Clients.Client{name: "Example Buyer"})

    profile = fn title, next_run_date ->
      {:ok, profile} =
        QuantumBilling.Recurring.create_profile(%{
          title: title,
          client_id: client.id,
          next_run_date: next_run_date
        })

      profile
    end

    # UTC is still on 30 November, so only the local day makes this one due.
    due_today = profile.("Local day billing", @today)
    # Billing it would mean reading a date later than the local day.
    due_tomorrow = profile.("Next day billing", Date.add(@today, 1))

    due_ids = Enum.map(QuantumBilling.Recurring.due_profiles(), & &1.id)

    assert due_today.id in due_ids
    refute due_tomorrow.id in due_ids
  end

  test "the default GST period is the month before the local month" do
    # 31 March 19:30 UTC is 1 April 01:00 IST: the UTC day would give February.
    Application.put_env(:quantum_billing, :compliance_clock, fn -> ~U[2026-03-31 19:30:00Z] end)

    assert QuantumBilling.Compliance.GSTNExporter.default_period() == "032026"
  end

  test "a new recurring profile starts on the local day", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/recurring")
    render_click(view, "toggle_modal")

    assert has_element?(view, ~s(#recurring-profile-form input[type="date"][value="2026-12-01"]))
  end

  test "the Bin compares deletion timestamps on the business's calendar", %{conn: conn} do
    today = insert_invoice("INV-TODAY", ~D[2026-11-30], deleted_at: ~U[2026-11-30 19:00:00Z])
    yesterday = insert_invoice("INV-YEST", ~D[2026-11-30], deleted_at: ~U[2026-11-30 17:00:00Z])

    {:ok, view, _html} = live(conn, ~p"/bin")

    assert has_element?(view, "#bin-invoice-#{today.id}", "Deleted today")
    assert has_element?(view, "#bin-invoice-#{yesterday.id}", "Deleted yesterday")
  end

  defp insert_invoice(number, invoice_date, overrides \\ []) do
    Repo.insert!(
      struct(
        %Invoice{
          invoice_number: number,
          invoice_date: invoice_date,
          client_name: "Acme Corp",
          place_of_supply: "Maharashtra",
          company_state: "Maharashtra",
          taxable_value: 10_000,
          cgst_amount: 900,
          sgst_amount: 900,
          grand_total: 11_800
        },
        overrides
      )
    )
  end
end
