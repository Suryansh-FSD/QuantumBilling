defmodule QuantumBillingWeb.ClientPanelLiveTest do
  @moduledoc "The client editor in the Clients list's side panel."
  use QuantumBillingWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias QuantumBilling.Clients

  setup :register_and_log_in_user

  defp valid_params(overrides \\ %{}) do
    Map.merge(
      %{
        "client_type" => "Registered Business",
        "name" => "Acme Traders Private Limited",
        "gstin" => "27AABCA1234A1Z5",
        "phone" => "9876543210",
        "email" => "billing@acme.in",
        "billing_line1" => "123 Business Park",
        "billing_city" => "Mumbai",
        "billing_state" => "Maharashtra (27)",
        "billing_pin" => "400093"
      },
      overrides
    )
  end

  defp change_form(view, params) do
    view |> form("#client-form", %{"client" => params}) |> render_change()
  end

  defp done_form(view, params) do
    view |> form("#client-form", %{"client" => params}) |> render_submit()
  end

  describe "opening the panel" do
    test "/clients/new opens it over the list, with a draft row", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      assert has_element?(view, "#client-panel #client-form")
      assert has_element?(view, "#clients-draft", "Untitled")
      assert has_element?(view, ~s{#client-form #client-panel-name[name="client[name]"]})
      assert has_element?(view, "#client-panel-name[placeholder=Untitled]")
      assert has_element?(view, "#client-save-status[data-status=draft]")

      for section <- ~w(general tax contact address terms) do
        assert has_element?(view, "#client-section-#{section}")
      end
    end

    # Each section's toggle tells assistive tech whether it is open and what it
    # opens, including the one that starts closed.
    test "section toggles carry aria-expanded and aria-controls", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      assert has_element?(
               view,
               ~s(#client-section-general-toggle[aria-expanded="true"][aria-controls="client-section-general-body"])
             )

      assert has_element?(view, "#client-section-general-body")

      assert has_element?(
               view,
               ~s(#client-section-terms-toggle[aria-expanded="false"][aria-controls="client-section-terms-body"])
             )
    end

    test "a name of only spaces shows the draft row as Untitled", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      change_form(view, valid_params(%{"name" => "   "}))

      assert has_element?(view, "#clients-draft", "Untitled")
    end

    test "Create on the list opens it without leaving the page", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients")
      refute has_element?(view, "#client-panel")

      view |> element("#clients-create") |> render_click()

      assert_patch(view, ~p"/clients/new")
      assert has_element?(view, "#client-panel")
      assert has_element?(view, "#clients-draft")
    end

    test "the draft row shows the name as it is typed", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      change_form(view, %{"name" => "Northwind"})

      assert has_element?(view, "#clients-draft", "Northwind")
      assert has_element?(view, "#client-panel-name[value=Northwind]")
    end

    test "the name is typed in the heading, and a cleared one is flagged there", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")
      refute has_element?(view, "#client-section-general input[name='client[name]']")

      change_form(view, %{"name" => "Northwind"})
      change_form(view, %{"name" => ""})

      assert has_element?(view, "#client-panel-name.border-error")
      assert has_element?(view, "#client-save-status[data-status=invalid]")
    end

    test "closing returns to the list and drops the draft", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      view |> element("#client-panel-close") |> render_click()

      assert_patch(view, ~p"/clients")
      refute has_element?(view, "#client-panel")
      refute has_element?(view, "#clients-draft")
    end

    test "requires authentication" do
      assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(build_conn(), ~p"/clients/new")
    end
  end

  describe "the GSTIN field follows the client type" do
    test "is enabled for a registered business", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      change_form(view, %{"client_type" => "Registered Business"})

      # The attribute, not the string "disabled": every input carries a
      # `disabled:` class, so a substring check proves nothing.
      refute has_element?(view, "input[name=\"client[gstin]\"][disabled]")
    end

    test "is disabled for a consumer", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      change_form(view, %{"client_type" => "Consumer"})

      assert has_element?(view, "input[name=\"client[gstin]\"][disabled]")
    end
  end

  describe "shipping address" do
    test "is hidden while it is the same as billing", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      refute has_element?(view, "#client-section-shipping")
    end

    test "appears when unticked", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      change_form(view, %{"shipping_same_as_billing" => "false"})

      assert has_element?(view, "#client-section-shipping")
    end
  end

  describe "a new client saves as it is filled" do
    test "nothing is written while the form is incomplete", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      change_form(view, %{"name" => "Acme", "phone" => "9876543210"})

      assert Clients.list_clients() == []
      assert has_element?(view, "#clients-draft")
      assert has_element?(view, "#client-save-status[data-status=invalid]")
    end

    test "an invalid GSTIN shows inline and saves nothing", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      html = change_form(view, valid_params(%{"gstin" => "NOPE"}))

      assert html =~ "is not a valid GSTIN"
      assert Clients.list_clients() == []
    end

    test "the first valid change creates it and its row replaces the draft", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      change_form(view, valid_params())

      assert [client] = Clients.list_clients()
      assert client.name == "Acme Traders Private Limited"
      # Copied because "same as billing" is on by default.
      assert client.shipping_city == "Mumbai"

      assert_patch(view, ~p"/clients/#{client.id}/edit")
      refute has_element?(view, "#clients-draft")
      assert has_element?(view, "#client-#{client.id}")
      assert has_element?(view, "#client-save-status[data-status=saved]")
    end

    test "after the create, a change updates that client rather than adding one", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      change_form(view, valid_params())
      assert [client] = Clients.list_clients()
      assert_patch(view, ~p"/clients/#{client.id}/edit")

      change_form(view, valid_params(%{"billing_city" => "Nagpur"}))

      assert [only_one] = Clients.list_clients()
      assert only_one.id == client.id
      assert only_one.billing_city == "Nagpur"
    end
  end

  describe "Done" do
    test "creates the client and closes the panel", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      done_form(view, valid_params())

      assert_patch(view, ~p"/clients")
      assert [client] = Clients.list_clients()
      assert client.gstin == "27AABCA1234A1Z5"
      assert client.status == "Active"
      refute has_element?(view, "#client-panel")
      assert render(view) =~ "Acme Traders Private Limited added."
    end

    test "an unregistered client saves with no GSTIN", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      done_form(
        view,
        valid_params(%{"client_type" => "Unregistered", "gstin" => "", "name" => "Walk-in"})
      )

      assert_patch(view, ~p"/clients")
      assert [client] = Clients.list_clients()
      assert client.gstin == nil
    end

    test "trade terms are stored", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      done_form(
        view,
        valid_params(%{
          "credit_limit" => "50000",
          "payment_terms_days" => "45",
          "notes" => "Pays on time."
        })
      )

      assert [client] = Clients.list_clients()
      assert client.credit_limit == 5_000_000
      assert client.payment_terms_days == 45
      assert client.notes == "Pays on time."
    end

    test "a separate shipping address is kept", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      # The shipping inputs do not exist until the box is unticked.
      change_form(view, %{"shipping_same_as_billing" => "false"})

      done_form(
        view,
        valid_params(%{
          "shipping_same_as_billing" => "false",
          "shipping_line1" => "Warehouse 4",
          "shipping_city" => "Pune",
          "shipping_state" => "Maharashtra (27)",
          "shipping_pin" => "411001"
        })
      )

      assert [client] = Clients.list_clients()
      assert client.shipping_city == "Pune"
      assert client.billing_city == "Mumbai"
    end

    test "a GSTIN whose state code contradicts the address is refused", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      html = done_form(view, valid_params(%{"gstin" => "29AABCU9603R1ZM"}))

      assert html =~ "does not match the GSTIN&#39;s state code"
      assert Clients.list_clients() == []
      assert has_element?(view, "#client-panel")
    end

    test "a registered business without a GSTIN is refused", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/clients/new")

      html = done_form(view, valid_params(%{"gstin" => ""}))

      assert html =~ "is required for a Registered Business"
      assert Clients.list_clients() == []
    end
  end

  describe "editing an existing client" do
    setup do
      {:ok, client} = Clients.create_client(valid_params())
      %{client: client}
    end

    test "opens the panel on the stored record, with no draft row", %{
      conn: conn,
      client: client
    } do
      {:ok, view, _html} = live(conn, ~p"/clients/#{client.id}/edit")

      assert has_element?(
               view,
               ~s{#client-form input[name="client[name]"][value="#{client.name}"]}
             )

      assert has_element?(view, ~s{#client-panel-name[value="#{client.name}"]})
      assert has_element?(view, "#client-panel-open[href='/clients/#{client.id}']")
      refute has_element?(view, "#clients-draft")
    end

    test "the row menu opens it in place", %{conn: conn, client: client} do
      {:ok, view, _html} = live(conn, ~p"/clients")

      view |> element("#edit-client-#{client.id}") |> render_click()

      assert_patch(view, ~p"/clients/#{client.id}/edit")
      assert has_element?(view, "#client-panel")
    end

    test "a changed field saves when left", %{conn: conn, client: client} do
      {:ok, view, _html} = live(conn, ~p"/clients/#{client.id}/edit")

      change_form(view, valid_params(%{"email" => "accounts@acme.in"}))

      assert Clients.get_client(client.id).email == "accounts@acme.in"
      assert has_element?(view, "#client-save-status[data-status=saved]")
    end

    test "leaving a field unchanged writes nothing", %{conn: conn, client: client} do
      Clients.subscribe()
      {:ok, view, _html} = live(conn, ~p"/clients/#{client.id}/edit")

      change_form(view, valid_params())

      refute_received {:client_updated, _client}
      assert Clients.get_client(client.id).updated_at == client.updated_at
    end

    test "an invalid change keeps the stored value", %{conn: conn, client: client} do
      {:ok, view, _html} = live(conn, ~p"/clients/#{client.id}/edit")

      html = change_form(view, valid_params(%{"gstin" => ""}))

      assert html =~ "is required for a Registered Business"
      assert Clients.get_client(client.id).gstin == "27AABCA1234A1Z5"
      assert has_element?(view, "#client-save-status[data-status=invalid]")
    end

    test "Done saves and closes", %{conn: conn, client: client} do
      {:ok, view, _html} = live(conn, ~p"/clients/#{client.id}/edit")

      done_form(view, valid_params(%{"billing_city" => "Nagpur"}))

      assert_patch(view, ~p"/clients")
      assert [only_one] = Clients.list_clients()
      assert only_one.billing_city == "Nagpur"
    end

    # A row menu can be rendered before another window deletes the client, and a
    # 500 is the wrong answer to a stale link.
    test "navigates rather than raising on a client that has gone", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/clients"}}} = live(conn, ~p"/clients/0/edit")
    end
  end
end
