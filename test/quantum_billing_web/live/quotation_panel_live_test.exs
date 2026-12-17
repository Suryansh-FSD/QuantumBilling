defmodule QuantumBillingWeb.QuotationPanelLiveTest do
  @moduledoc """
  The quotation editor in a side panel over the Quotations list: a draft is
  created only once it is valid, then saves as you leave each field. A Sent
  quotation saves only when asked, since each save is a new revision.
  """
  use QuantumBillingWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import QuantumBilling.QuotationsFixtures

  alias QuantumBilling.Quotations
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

  defp change(view, params),
    do: view |> element("#quotation-form") |> render_change(%{"quotation" => params})

  # What the form's hook sends when focus leaves a field.
  defp leave_field(view), do: view |> element("#quotation-form") |> render_hook("autosave", %{})

  defp rows, do: Quotations.page().rows

  test "Create opens the editor in a panel over the list", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/quotations")
    refute has_element?(view, "#quotation-panel")

    view |> element("#new-quotation") |> render_click()

    assert_patch(view, ~p"/quotations/new")
    assert has_element?(view, "#quotation-panel #quotation-form")

    assert has_element?(
             view,
             ~s(#quotation-panel-name[form="quotation-form"][placeholder="Client name"])
           )

    refute has_element?(view, ~s(#quotation-form input[name="quotation[client_name]"]))
    assert has_element?(view, ~s(#quotation-save-status[data-status="draft"]))
  end

  test "the panel opens narrow, in sections, with the lines as cards", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/quotations/new")

    refute has_element?(view, "#quotation-panel[data-expanded]")
    assert has_element?(view, "#quotation-panel-expand")

    for section <- ~w(details client items notes) do
      assert has_element?(view, "#quotation-section-#{section}")
    end

    assert has_element?(view, "#quotation-section-items #quotation-item-0[data-item-row]")
  end

  test "opening and closing the panel creates nothing", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/quotations/new")

    change(view, quotation_params(%{"client_name" => ""}))
    leave_field(view)

    assert has_element?(view, ~s(#quotation-save-status[data-status="invalid"]))
    assert rows() == []

    render_patch(view, ~p"/quotations")
    refute has_element?(view, "#quotation-panel")
    assert rows() == []
  end

  test "the first valid blur creates the draft, later ones update it", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/quotations/new")

    change(view, quotation_params())
    leave_field(view)

    assert [quotation] = rows()
    assert quotation.status == "Draft"
    assert_patch(view, ~p"/quotations/#{quotation.id}/edit")
    assert has_element?(view, "#quotation-panel-number", quotation.number)
    assert has_element?(view, ~s(#quotation-save-status[data-status="saved"]))
    assert has_element?(view, "#quotation-#{quotation.id}")

    change(view, quotation_params(%{"remarks" => "Delivery in two weeks"}))
    leave_field(view)

    assert [updated] = rows()
    assert updated.id == quotation.id
    assert updated.number == quotation.number
    assert Quotations.get_quotation(quotation.id).remarks == "Delivery in two weeks"
  end

  test "a sent quotation saves only when asked", %{conn: conn, scope: scope} do
    {:ok, sent} = Quotations.mark_sent(scope, quotation_fixture(scope))

    {:ok, view, _html} = live(conn, ~p"/quotations/#{sent}/edit")
    assert has_element?(view, "#quotation-revision-warning")

    change(view, quotation_params(%{"remarks" => "Not yet"}))
    leave_field(view)

    assert Quotations.get_quotation(sent.id).remarks in [nil, ""]

    assert {:error, {:live_redirect, %{to: path}}} =
             view
             |> form("#quotation-form", %{"quotation" => %{"remarks" => "Now"}})
             |> render_submit()

    assert path == "/quotations/#{sent.id}"
    assert Quotations.get_quotation(sent.id).remarks == "Now"
  end

  test "autosave stops once the quotation is sent elsewhere", %{conn: conn, scope: scope} do
    quotation = quotation_fixture(scope)
    {:ok, view, _html} = live(conn, ~p"/quotations/#{quotation}/edit")

    {:ok, _sent} = Quotations.mark_sent(scope, quotation)

    change(view, quotation_params(%{"remarks" => "Typed after sending"}))
    leave_field(view)

    assert has_element?(view, ~s(#quotation-save-status[data-status="not_draft"]))
    stored = Quotations.get_quotation(quotation.id)
    assert stored.revision == quotation.revision
    assert stored.remarks in [nil, ""]
  end

  test "Done right after an autosave makes no second revision", %{conn: conn, scope: scope} do
    quotation = quotation_fixture(scope)
    {:ok, view, _html} = live(conn, ~p"/quotations/#{quotation}/edit")
    params = quotation_params(%{"remarks" => "Delivery in two weeks"})

    change(view, params)
    leave_field(view)
    assert Quotations.get_quotation(quotation.id).revision == quotation.revision + 1

    view
    |> element("#quotation-form")
    |> render_submit(%{"quotation" => params, "after" => "close"})

    assert_patch(view, ~p"/quotations")
    assert Quotations.get_quotation(quotation.id).revision == quotation.revision + 1
  end

  test "Done saves and closes the panel", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/quotations/new")

    view
    |> element("#quotation-form")
    |> render_submit(%{"quotation" => quotation_params(), "after" => "close"})

    assert_patch(view, ~p"/quotations")
    refute has_element?(view, "#quotation-panel")
    assert [quotation] = rows()
    assert render(view) =~ "Quotation #{quotation.number} saved."
    assert has_element?(view, "#quotation-#{quotation.id}")
  end

  test "an editable row opens in the panel; an accepted one has no edit link",
       %{conn: conn, scope: scope} do
    draft = quotation_fixture(scope)
    accepted = accepted_quotation_fixture(scope)

    {:ok, view, _html} = live(conn, ~p"/quotations")
    refute has_element?(view, "#edit-quotation-#{accepted.id}")

    view |> element("#edit-quotation-#{draft.id}") |> render_click()

    assert_patch(view, ~p"/quotations/#{draft.id}/edit")
    assert has_element?(view, "#quotation-panel-number", draft.number)
  end

  test "a quotation that does not exist goes back to the list", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/quotations", flash: flash}}} =
             live(conn, ~p"/quotations/0/edit")

    assert flash["error"] == "That quotation does not exist."
  end
end
