defmodule QuantumBillingWeb.ReportsControllerTest do
  use QuantumBillingWeb.ConnCase, async: true

  alias QuantumBilling.Reports

  setup :register_and_log_in_user

  @rc_columns [
    "Total Tax",
    "Grand Total",
    "Reverse Charge",
    "RC CGST",
    "RC SGST",
    "RC IGST",
    "RC Cess"
  ]

  describe "GET /reports/export" do
    test "downloads a CSV attachment", %{conn: conn} do
      conn = get(conn, ~p"/reports/export")

      assert conn.status == 200
      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "attachment"
      assert disposition =~ ".csv"
    end

    test "starts with a header row", %{conn: conn} do
      body = conn |> get(~p"/reports/export") |> response(200)

      assert [header | _rest] = String.split(body, "\r\n")
      assert header == "Tax Type,Taxable Value,CGST,SGST,IGST,Total Tax"
    end

    test "totals match what the page shows", %{conn: conn} do
      body = conn |> get(~p"/reports/export?#{[date_range: "This Year"]}") |> response(200)

      expected =
        Reports.default_filters()
        |> Map.put(:date_range, "This Year")
        |> Reports.tax_rows()
        |> Enum.find(& &1.total?)

      total_line = body |> String.split("\r\n") |> Enum.find(&String.starts_with?(&1, "Total,"))

      assert total_line =~ :erlang.float_to_binary(expected.total_tax * 1.0, decimals: 2)
    end

    # Every filter parameter is accepted rather than crashing the download.
    test "accepts every filter parameter", %{conn: conn} do
      params = [
        date_range: "Last Month",
        report_type: "Tax Liability",
        client: "All Clients",
        status: "Cancelled",
        gstin: "27AAACP8542D1ZS"
      ]

      assert conn |> get(~p"/reports/export?#{params}") |> response(200) =~ "Tax Type,"
    end

    test "ignores an unknown range rather than failing", %{conn: conn} do
      conn = get(conn, ~p"/reports/export?#{[date_range: "nonsense"]}")

      assert response(conn, 200) =~ "Tax Type,"
      # A GST business's own default, not the calendar year.
      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "gst-tax-summary-this-financial-year.csv"
    end

    test "defaults to the calendar year for a VAT business", %{conn: conn} do
      {:ok, _organization} =
        QuantumBilling.Settings.update_section(
          QuantumBilling.Settings.get_organization(),
          %{"tax_regime" => "vat", "vat_country" => "AE", "vat_number" => "100123456700003"},
          :tax
        )

      conn = get(conn, ~p"/reports/export")

      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "-this-year.csv"
    end

    test "names the file after the period", %{conn: conn} do
      conn = get(conn, ~p"/reports/export?#{[date_range: "Last Month"]}")

      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "gst-tax-summary-last-month.csv"
    end

    test "an empty result still returns a header row", %{conn: conn} do
      body = conn |> get(~p"/reports/export?#{[gstin: "NOSUCHGSTIN"]}") |> response(200)

      assert body =~ "Tax Type,Taxable Value,CGST,SGST,IGST,Total Tax"
    end

    test "exports sales register when report_type is Sales Register", %{conn: conn} do
      conn =
        get(
          conn,
          ~p"/reports/export?#{[report_type: "Sales Register", date_range: "This Month"]}"
        )

      assert conn.status == 200
      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "gst-sales-register-this-month.csv"

      body = response(conn, 200)

      assert body =~
               "Date,Invoice Number,Client,GSTIN,Status,Tax Type,Taxable Value,CGST,SGST,IGST,Cess,Total Tax,Grand Total,Reverse Charge,RC CGST,RC SGST,RC IGST,RC Cess"
    end

    test "the sales register adds a column per active invoice field", %{conn: conn} do
      owner = QuantumBilling.AccountsFixtures.owner_fixture()
      business = QuantumBilling.Businesses.default!()

      scope =
        QuantumBilling.Accounts.Scope.put_membership(
          QuantumBilling.Accounts.Scope.for_user(owner),
          QuantumBilling.Businesses.get_membership(owner, business.id)
        )

      {:ok, _} =
        QuantumBilling.CustomFields.create_definition(scope, "invoice", %{
          "label" => "Deposit",
          "type" => "money"
        })

      QuantumBilling.ApiFixtures.invoice_fixture(%{
        invoice_date: Date.utc_today(),
        status: "Sent",
        custom_fields: %{"deposit" => 125_050}
      })

      body =
        conn
        |> get(~p"/reports/export?#{[report_type: "Sales Register", date_range: "This Year"]}")
        |> response(200)

      [header | rows] = String.split(body, "\r\n", trim: true)

      assert String.ends_with?(
               header,
               "Grand Total,Reverse Charge,RC CGST,RC SGST,RC IGST,RC Cess,Deposit"
             )

      assert Enum.any?(rows, &String.ends_with?(&1, ",1250.50"))
    end

    test "exports GST reverse-charge amounts separately from charged tax", %{conn: conn} do
      QuantumBilling.ApiFixtures.invoice_fixture(%{
        invoice_number: "RCM-REPORT",
        invoice_date: Date.utc_today(),
        status: "Sent",
        # A comma in a cell must not shift the columns after it.
        client_name: "Acme, Legal Services",
        taxable_value: 1_000_000,
        cgst_amount: 0,
        sgst_amount: 0,
        igst_amount: 0,
        cess_amount: 0,
        reverse_charge: true,
        rc_cgst_amount: 90_000,
        rc_sgst_amount: 90_000,
        rc_igst_amount: 0,
        rc_cess_amount: 0,
        round_off: 0
      })

      QuantumBilling.ApiFixtures.invoice_fixture(%{
        invoice_number: "FORWARD-REPORT",
        invoice_date: Date.utc_today(),
        status: "Sent",
        taxable_value: 1_000_000,
        cgst_amount: 90_000,
        sgst_amount: 90_000,
        igst_amount: 0,
        cess_amount: 0,
        reverse_charge: false,
        rc_cgst_amount: 0,
        rc_sgst_amount: 0,
        rc_igst_amount: 0,
        rc_cess_amount: 0,
        round_off: 0
      })

      rows = sales_register(conn)
      reverse = Enum.find(rows, &(&1["Invoice Number"] == "RCM-REPORT"))
      forward = Enum.find(rows, &(&1["Invoice Number"] == "FORWARD-REPORT"))

      assert reverse["Client"] == "Acme, Legal Services"

      assert Map.take(reverse, @rc_columns) == %{
               "Total Tax" => "0.00",
               "Grand Total" => "10000.00",
               "Reverse Charge" => "Y",
               "RC CGST" => "900.00",
               "RC SGST" => "900.00",
               "RC IGST" => "0.00",
               "RC Cess" => "0.00"
             }

      assert Map.take(forward, @rc_columns) == %{
               "Total Tax" => "1800.00",
               "Grand Total" => "11800.00",
               "Reverse Charge" => "N",
               "RC CGST" => "0.00",
               "RC SGST" => "0.00",
               "RC IGST" => "0.00",
               "RC Cess" => "0.00"
             }
    end

    test "exports VAT reverse-charge flag", %{conn: conn} do
      QuantumBilling.ApiFixtures.invoice_fixture(%{
        invoice_number: "VAT-RCM-REPORT",
        invoice_date: Date.utc_today(),
        status: "Sent",
        tax_regime: "vat",
        taxable_value: 1_000_000,
        vat_amount: 0,
        reverse_charge: true,
        round_off: 0
      })

      body =
        conn
        |> get(~p"/reports/export?#{[report_type: "Sales Register", date_range: "This Year"]}")
        |> response(200)

      [header | _rows] = String.split(body, "\r\n", trim: true)

      assert header =~ "GSTIN / VAT No."
      assert header =~ "VAT,Total Tax,Grand Total,Reverse Charge,RC CGST,RC SGST,RC IGST,RC Cess"

      row = conn |> sales_register() |> Enum.find(&(&1["Invoice Number"] == "VAT-RCM-REPORT"))

      assert Map.take(row, ["Reverse Charge", "RC CGST", "RC SGST", "RC IGST", "RC Cess"]) ==
               %{
                 "Reverse Charge" => "Y",
                 "RC CGST" => "0.00",
                 "RC SGST" => "0.00",
                 "RC IGST" => "0.00",
                 "RC Cess" => "0.00"
               }
    end

    test "requires authentication" do
      conn = get(build_conn(), ~p"/reports/export")

      assert response(conn, 403)
    end
  end

  # The sales register as one map per row, keyed by column header. Parsed as
  # real CSV, so quoted cells with commas stay whole.
  defp sales_register(conn) do
    body =
      conn
      |> get(~p"/reports/export?#{[report_type: "Sales Register", date_range: "This Year"]}")
      |> response(200)

    {:ok, %{headers: headers, rows: rows}} =
      QuantumBilling.Spreadsheet.parse(body, "sales-register.csv")

    Enum.map(rows, &(headers |> Enum.zip(&1) |> Map.new()))
  end
end
