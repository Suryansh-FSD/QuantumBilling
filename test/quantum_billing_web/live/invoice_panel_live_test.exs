defmodule QuantumBillingWeb.InvoicePanelLiveTest do
  @moduledoc """
  The invoice editor in a side panel over the Invoices list: a draft is
  created only once it is valid, then saves as you leave each field. An issued
  invoice saves only when asked.
  """
  use QuantumBillingWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias QuantumBilling.Invoices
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

  defp valid_params(over \\ %{}) do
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
  end

  defp change(view, params),
    do: view |> element("#invoice-form") |> render_change(%{"invoice" => params})

  # What the form's hook sends when focus leaves a field.
  defp leave_field(view), do: view |> element("#invoice-form") |> render_hook("autosave", %{})

  defp next_number, do: Settings.next_invoice_number(Settings.get_organization(), ~D[2024-05-28])

  test "Create opens the editor in a panel over the list", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/invoices")
    refute has_element?(view, "#invoice-panel")

    view |> element("#invoices-create") |> render_click()

    assert_patch(view, ~p"/invoices/new")
    assert has_element?(view, "#invoice-panel #invoice-form")
    assert has_element?(view, ~s(#invoice-panel-name[placeholder="Client name"]))
    refute has_element?(view, "#invoice-panel-number")
    assert has_element?(view, ~s(#invoice-save-status[data-status="draft"]))
  end

  test "the client name is typed in the panel heading", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/invoices/new")

    # Outside the form element, joined to it by the form attribute, and the
    # only client name input: the Client section has none of its own.
    assert has_element?(
             view,
             ~s(#invoice-panel-name[form="invoice-form"][name="invoice[client_name]"])
           )

    refute has_element?(view, ~s(#invoice-form input[name="invoice[client_name]"]))

    view
    |> form("#invoice-form", invoice: %{client_name: "Kaveri Traders"})
    |> render_change()

    assert has_element?(view, ~s(#invoice-panel-name[value="Kaveri Traders"]))

    change(view, valid_params(%{"client_name" => "Kaveri Traders"}))
    leave_field(view)

    assert [%{client: "Kaveri Traders"} = invoice] = Invoices.list_invoices()
    assert has_element?(view, "#invoice-panel-number", invoice.number)
  end

  test "opening and closing the panel creates nothing and uses no number", %{conn: conn} do
    number = next_number()
    {:ok, view, _html} = live(conn, ~p"/invoices/new")

    change(view, valid_params(%{"client_name" => ""}))
    leave_field(view)

    assert has_element?(view, ~s(#invoice-save-status[data-status="invalid"]))
    assert Invoices.list_invoices() == []

    render_patch(view, ~p"/invoices")
    refute has_element?(view, "#invoice-panel")
    assert Invoices.list_invoices() == []
    assert next_number() == number
  end

  test "the first valid blur creates the draft, later ones update it", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/invoices/new")

    change(view, valid_params())
    leave_field(view)

    assert [invoice] = Invoices.list_invoices()
    assert invoice.status == "Draft"
    assert_patch(view, ~p"/invoices/#{invoice.id}/edit")
    assert has_element?(view, "#invoice-panel-number", invoice.number)
    assert has_element?(view, ~s(#invoice-save-status[data-status="saved"]))
    assert has_element?(view, "#invoice-#{invoice.id}")

    change(view, valid_params(%{"remarks" => "Deliver by Friday"}))
    leave_field(view)

    assert [updated] = Invoices.list_invoices()
    assert updated.id == invoice.id
    assert updated.number == invoice.number
    assert Invoices.get_invoice(invoice.id).remarks == "Deliver by Friday"
  end

  test "an issued invoice saves only when asked", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/invoices/new")
    change(view, valid_params())
    leave_field(view)
    [invoice] = Invoices.list_invoices()

    invoice.id
    |> Invoices.get_invoice()
    |> Ecto.Changeset.change(status: "Sent")
    |> Repo.update!()

    {:ok, view, _html} = live(conn, ~p"/invoices/#{invoice.id}/edit")
    change(view, valid_params(%{"remarks" => "Not yet"}))
    leave_field(view)

    assert Invoices.get_invoice(invoice.id).remarks in [nil, ""]
  end

  test "Done saves and closes the panel", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/invoices/new")

    # Done sits in the footer, outside the form, and submits it by its id.
    assert has_element?(
             view,
             ~s(button#invoice-form-done[type="submit"][form="invoice-form"][name="after"][value="close"])
           )

    view
    |> element("#invoice-form")
    |> render_submit(%{"invoice" => valid_params(), "after" => "close"})

    assert_patch(view, ~p"/invoices")
    refute has_element?(view, "#invoice-panel")
    assert [invoice] = Invoices.list_invoices()
    assert render(view) =~ "#{invoice.number} saved as a draft."
    assert has_element?(view, "#invoice-#{invoice.id}")
  end

  test "autosave stops once the invoice is issued elsewhere", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/invoices/new")
    change(view, valid_params())
    leave_field(view)
    [%{id: id}] = Invoices.list_invoices()

    id
    |> Invoices.get_invoice()
    |> Ecto.Changeset.change(status: "Sent")
    |> Repo.update!()

    change(view, valid_params(%{"remarks" => "Typed after issue"}))
    leave_field(view)

    assert has_element?(view, ~s(#invoice-save-status[data-status="not_draft"]))

    assert has_element?(
             view,
             ~s(#invoice-form textarea[name="invoice[remarks]"]),
             "Typed after issue"
           )

    assert Invoices.get_invoice(id).remarks in [nil, ""]
  end

  test "autosave stops once the invoice is moved to the Bin", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/invoices/new")
    change(view, valid_params())
    leave_field(view)
    [%{id: id}] = Invoices.list_invoices()
    {:ok, _} = id |> Invoices.get_invoice() |> Invoices.delete_invoice()

    change(view, valid_params(%{"remarks" => "Typed after binning"}))
    leave_field(view)

    assert has_element?(view, ~s(#invoice-save-status[data-status="binned"]))
  end

  test "a new invoice opened over a conversion no longer converts the quotation",
       %{conn: conn, scope: scope} do
    quotation = QuantumBilling.QuotationsFixtures.accepted_quotation_fixture(scope)

    {:ok, view, _html} = live(conn, ~p"/invoices/new?quotation=#{quotation.id}")
    assert has_element?(view, "#from-quotation-banner")

    render_patch(view, ~p"/invoices/new")
    refute has_element?(view, "#from-quotation-banner")

    view
    |> element("#invoice-form")
    |> render_submit(%{"invoice" => valid_params(), "after" => "close"})

    assert [%{id: id}] = Invoices.list_invoices()
    assert is_nil(Invoices.get_invoice(id).quotation_id)
  end

  test "an invoice that does not exist goes back to the list", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/invoices", flash: flash}}} =
             live(conn, ~p"/invoices/0/edit")

    assert flash["error"] == "That invoice does not exist."
  end
end
