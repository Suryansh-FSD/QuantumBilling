defmodule QuantumBillingWeb.InlineCellLiveTest do
  @moduledoc """
  Editing a list cell in place: every client column, and a draft invoice's due
  date or a draft quotation's valid-until. Issued documents stay read-only,
  and the server refuses a forged save for them or for any other field.
  """
  use QuantumBillingWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import QuantumBilling.ApiFixtures, only: [client_fixture: 1]
  import QuantumBilling.QuotationsFixtures

  alias QuantumBilling.Clients
  alias QuantumBilling.Invoices
  alias QuantumBilling.Quotations
  alias QuantumBilling.Repo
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

  defp open_cell(view, id), do: view |> element("##{id}-open") |> render_click()

  defp save_cell(view, id, record_id, field, cell) do
    view
    |> element("##{id}-form")
    |> render_submit(%{"record_id" => to_string(record_id), "field" => field, "cell" => cell})
  end

  defp draft_invoice(over \\ %{}) do
    {:ok, invoice} =
      Invoices.create_invoice(
        Map.merge(
          %{
            "invoice_type" => "Tax Invoice",
            "invoice_date" => "2024-05-28",
            "due_date" => "2024-06-12",
            "payment_terms" => "Net 15 Days",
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
          },
          over
        )
      )

    invoice
  end

  describe "clients" do
    test "a client's email is edited in place", %{conn: conn} do
      client = client_fixture(%{})
      cell = "client-#{client.id}-cell-email"
      {:ok, view, _html} = live(conn, ~p"/clients")

      refute has_element?(view, "##{cell}-form")
      open_cell(view, cell)
      assert has_element?(view, "##{cell}-form input[name='cell[email]']")

      save_cell(view, cell, client.id, "email", %{"email" => "accounts@v2v.in"})

      refute has_element?(view, "##{cell}-form")
      assert has_element?(view, "##{cell}-open", "accounts@v2v.in")
      assert Clients.get_client(client.id).email == "accounts@v2v.in"
    end

    test "a bad GSTIN shows an error and keeps the old value", %{conn: conn} do
      client = client_fixture(%{})
      cell = "client-#{client.id}-cell-tax"
      {:ok, view, _html} = live(conn, ~p"/clients")

      open_cell(view, cell)
      save_cell(view, cell, client.id, "tax", %{"gstin" => "NOT-A-GSTIN", "pan" => ""})

      assert has_element?(view, "##{cell}-form")
      assert has_element?(view, "##{cell}-form .qb-field-error")
      assert Clients.get_client(client.id).gstin == client.gstin
    end

    test "the address popover saves all of its fields", %{conn: conn} do
      client = client_fixture(%{})
      cell = "client-#{client.id}-cell-address"
      {:ok, view, _html} = live(conn, ~p"/clients")

      open_cell(view, cell)

      save_cell(view, cell, client.id, "address", %{
        "billing_line1" => "4 Residency Road",
        "billing_line2" => "Floor 2",
        "billing_city" => "Bengaluru",
        "billing_state" => "Karnataka (29)",
        "billing_pin" => "560025"
      })

      refute has_element?(view, "##{cell}-form")
      saved = Clients.get_client(client.id)
      assert saved.billing_line1 == "4 Residency Road"
      assert saved.billing_line2 == "Floor 2"
      assert saved.billing_city == "Bengaluru"
      assert saved.billing_state == "Karnataka (29)"
      assert saved.billing_pin == "560025"
      assert has_element?(view, "##{cell}-open", "Bengaluru, Karnataka")
    end

    test "a cleared name keeps the cell open with its error", %{conn: conn} do
      client = client_fixture(%{})
      cell = "client-#{client.id}-cell-name"
      {:ok, view, _html} = live(conn, ~p"/clients")

      open_cell(view, cell)
      save_cell(view, cell, client.id, "name", %{"name" => ""})

      assert has_element?(view, "##{cell}-form .qb-field-error")
      assert Clients.get_client(client.id).name == client.name
    end

    test "Escape closes the cell without saving", %{conn: conn} do
      client = client_fixture(%{})
      cell = "client-#{client.id}-cell-name"
      {:ok, view, _html} = live(conn, ~p"/clients")

      open_cell(view, cell)
      view |> element("##{cell}-form") |> render_hook("cancel_cell", %{})

      refute has_element?(view, "##{cell}-form")
      assert Clients.get_client(client.id).name == client.name
    end

    test "a field outside the allowlist is refused", %{conn: conn} do
      client = client_fixture(%{})
      {:ok, view, _html} = live(conn, ~p"/clients")

      render_click(view, "save_cell", %{
        "record_id" => to_string(client.id),
        "field" => "status",
        "cell" => %{"status" => "Inactive", "name" => "Hijacked"}
      })

      saved = Clients.get_client(client.id)
      assert saved.status == client.status
      assert saved.name == client.name
    end
  end

  describe "invoices" do
    test "a draft's due date is edited in place", %{conn: conn} do
      invoice = draft_invoice()
      cell = "invoice-#{invoice.id}-cell-due"
      {:ok, view, _html} = live(conn, ~p"/invoices")

      open_cell(view, cell)

      save_cell(view, cell, invoice.id, "due", %{
        "payment_terms" => "Net 15 Days",
        "due_date" => "2024-07-01"
      })

      refute has_element?(view, "##{cell}-form")
      saved = Invoices.get_invoice(invoice.id)
      assert saved.due_date == ~D[2024-07-01]
      assert saved.template_id == invoice.template_id
      assert saved.grand_total == invoice.grand_total
    end

    test "new payment terms move the due date with them", %{conn: conn} do
      invoice = draft_invoice()
      cell = "invoice-#{invoice.id}-cell-due"
      {:ok, view, _html} = live(conn, ~p"/invoices")

      open_cell(view, cell)

      save_cell(view, cell, invoice.id, "due", %{
        "payment_terms" => "Net 30 Days",
        "due_date" => "2024-06-12"
      })

      saved = Invoices.get_invoice(invoice.id)
      assert saved.payment_terms == "Net 30 Days"
      assert saved.due_date == ~D[2024-06-27]
    end

    test "an issued invoice's due date is read-only, and a forged save is refused",
         %{conn: conn} do
      invoice =
        draft_invoice()
        |> Ecto.Changeset.change(status: "Sent")
        |> Repo.update!()

      cell = "invoice-#{invoice.id}-cell-due"
      {:ok, view, _html} = live(conn, ~p"/invoices")

      assert has_element?(view, "##{cell}")
      refute has_element?(view, "##{cell}-open")

      render_click(view, "edit_cell", %{"id" => to_string(invoice.id), "field" => "due"})
      refute has_element?(view, "##{cell}-form")

      render_click(view, "save_cell", %{
        "record_id" => to_string(invoice.id),
        "field" => "due",
        "cell" => %{"due_date" => "2030-01-01"}
      })

      assert Invoices.get_invoice(invoice.id).due_date == ~D[2024-06-12]
    end

    test "a due date edit is refused once the invoice is issued elsewhere", %{conn: conn} do
      invoice = draft_invoice()
      cell = "invoice-#{invoice.id}-cell-due"
      {:ok, view, _html} = live(conn, ~p"/invoices")

      open_cell(view, cell)

      invoice
      |> Ecto.Changeset.change(status: "Sent")
      |> Repo.update!()

      save_cell(view, cell, invoice.id, "due", %{
        "payment_terms" => "Net 15 Days",
        "due_date" => "2024-07-01"
      })

      refute has_element?(view, "##{cell}-form")
      refute has_element?(view, "##{cell}-open")
      assert render(view) =~ "Not saved. This invoice is no longer a draft."
      assert Invoices.get_invoice(invoice.id).due_date == ~D[2024-06-12]
    end

    test "a term change does not write over a due date changed elsewhere", %{conn: conn} do
      invoice = draft_invoice()
      cell = "invoice-#{invoice.id}-cell-due"
      {:ok, view, _html} = live(conn, ~p"/invoices")

      open_cell(view, cell)

      invoice
      |> Ecto.Changeset.change(due_date: ~D[2024-06-20])
      |> Repo.update!()

      save_cell(view, cell, invoice.id, "due", %{
        "payment_terms" => "Net 30 Days",
        "due_date" => "2024-06-12"
      })

      assert render(view) =~ "This invoice changed while you were editing it."
      saved = Invoices.get_invoice(invoice.id)
      assert saved.due_date == ~D[2024-06-20]
      assert saved.payment_terms == "Net 15 Days"
    end

    test "a draft field outside the allowlist is refused", %{conn: conn} do
      invoice = draft_invoice()
      {:ok, view, _html} = live(conn, ~p"/invoices")

      render_click(view, "save_cell", %{
        "record_id" => to_string(invoice.id),
        "field" => "status",
        "cell" => %{"status" => "Paid", "due_date" => "2030-01-01"}
      })

      saved = Invoices.get_invoice(invoice.id)
      assert saved.status == "Draft"
      assert saved.due_date == ~D[2024-06-12]
    end
  end

  describe "quotations" do
    test "a draft's valid-until is edited in place", %{conn: conn, scope: scope} do
      quotation = quotation_fixture(scope)
      cell = "quotation-#{quotation.id}-cell-valid_until"
      new_date = quotation.valid_until |> Date.add(15) |> Date.to_iso8601()
      {:ok, view, _html} = live(conn, ~p"/quotations")

      open_cell(view, cell)
      save_cell(view, cell, quotation.id, "valid_until", %{"valid_until" => new_date})

      refute has_element?(view, "##{cell}-form")
      saved = Quotations.get_quotation(quotation.id)
      assert Date.to_iso8601(saved.valid_until) == new_date
      assert saved.template_id == quotation.template_id
    end

    test "a valid-until edit is refused once the quotation is sent elsewhere",
         %{conn: conn, scope: scope} do
      quotation = quotation_fixture(scope)
      cell = "quotation-#{quotation.id}-cell-valid_until"
      new_date = quotation.valid_until |> Date.add(15) |> Date.to_iso8601()
      {:ok, view, _html} = live(conn, ~p"/quotations")

      open_cell(view, cell)
      {:ok, _sent} = Quotations.mark_sent(scope, quotation)
      save_cell(view, cell, quotation.id, "valid_until", %{"valid_until" => new_date})

      stored = Quotations.get_quotation(quotation.id)
      assert stored.valid_until == quotation.valid_until
      assert stored.revision == quotation.revision
    end

    test "an accepted quotation's valid-until is read-only", %{conn: conn, scope: scope} do
      quotation = accepted_quotation_fixture(scope)
      cell = "quotation-#{quotation.id}-cell-valid_until"
      {:ok, view, _html} = live(conn, ~p"/quotations")

      refute has_element?(view, "##{cell}-open")

      render_click(view, "save_cell", %{
        "record_id" => to_string(quotation.id),
        "field" => "valid_until",
        "cell" => %{"valid_until" => "2099-01-01"}
      })

      assert Quotations.get_quotation(quotation.id).valid_until == quotation.valid_until
    end
  end
end
