defmodule QuantumBillingWeb.UserLive.SetPasswordTest do
  @moduledoc """
  An account an owner created with a temporary password can open nothing but
  the page that replaces it.
  """
  use QuantumBillingWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import QuantumBilling.AccountsFixtures

  alias QuantumBilling.Accounts
  alias QuantumBilling.Accounts.User
  alias QuantumBilling.Repo

  @temporary "temporary pass 1"

  setup %{conn: conn} do
    {:ok, membership} =
      Accounts.create_member_account(owner_scope_fixture(), %{
        "username" => unique_username(),
        "email" => unique_user_email(),
        "password" => @temporary,
        "password_confirmation" => @temporary,
        "role" => "staff"
      })

    user = Repo.get!(User, membership.user.id)
    %{conn: log_in_user(conn, user), user: user}
  end

  describe "the gate" do
    test "sends LiveView pages to the set-password page", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/users/set-password"}}} = live(conn, ~p"/dashboard")
      assert {:error, {:redirect, %{to: "/users/set-password"}}} = live(conn, ~p"/users/settings")
    end

    test "sends controller routes and files there too", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/clients/export")) == "/users/set-password"
      assert redirected_to(get(conn, ~p"/dashboard")) == "/users/set-password"
    end

    test "opens no business", %{conn: conn} do
      conn = get(conn, ~p"/users/set-password")
      assert conn.assigns.current_scope.business == nil
    end
  end

  describe "choosing a password" do
    test "renders the form", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/users/set-password")

      assert has_element?(view, "#set_password_form")
      assert has_element?(view, "#set-password-log-out")
    end

    test "refuses the temporary password on the form", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, ~p"/users/set-password")

      html =
        view
        |> form("#set_password_form", %{
          "user" => %{"password" => @temporary, "password_confirmation" => @temporary}
        })
        |> render_submit()

      assert html =~ "must be different from the temporary password"
      assert Repo.get!(User, user.id).password_change_required
    end

    test "a valid password posts to the controller", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/users/set-password")

      form =
        form(view, "#set_password_form", %{
          "user" => %{
            "password" => "my own password",
            "password_confirmation" => "my own password"
          }
        })

      render_submit(form)
      assert follow_trigger_action(form, conn).method == "POST"
    end

    test "the post sets the password and signs in again", %{conn: conn, user: user} do
      conn =
        post(conn, ~p"/users/set-password", %{
          "user" => %{
            "email" => "someone-else@example.com",
            "password" => "my own password",
            "password_confirmation" => "my own password"
          }
        })

      # A new account goes on to the first-sign-in screens.
      assert redirected_to(conn) == "/onboarding"
      assert get_session(conn, :user_token)

      updated = Repo.get!(User, user.id)
      refute updated.password_change_required
      assert User.valid_password?(updated, "my own password")
    end

    test "an account without a temporary password is sent away" do
      conn = log_in_user(build_conn(), user_fixture())

      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/users/set-password")
    end
  end
end
