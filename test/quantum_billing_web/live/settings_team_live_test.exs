defmodule QuantumBillingWeb.SettingsLive.TeamTest do
  @moduledoc """
  The owner-only Team page. Membership is full access to the books, so this is
  the only place it is granted.
  """
  use QuantumBillingWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import QuantumBilling.AccountsFixtures

  alias QuantumBilling.Accounts
  alias QuantumBilling.Businesses

  setup :register_and_log_in_owner

  describe "the sidebar" do
    test "shows the settings sidebar with Team active", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      assert has_element?(view, "#settings-back")
      assert has_element?(view, ~s(#settings-link-team[aria-current="page"]))
    end
  end

  describe "inviting" do
    test "sends an invitation and lists it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html =
        view
        |> form("#invite-form", %{
          "invitation" => %{"email" => "new@example.com", "role" => "staff"}
        })
        |> render_submit()

      assert html =~ "Invitation sent to new@example.com"
      assert html =~ "new@example.com"
      assert html =~ "Pending"
    end

    test "refuses someone already on the team", %{conn: conn, user: owner} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html =
        view
        |> form("#invite-form", %{"invitation" => %{"email" => owner.email, "role" => "staff"}})
        |> render_submit()

      assert html =~ "already on the team"
    end

    test "adds an existing account straight away, with no invitation", %{conn: conn} do
      other = user_fixture(%{email: "other@example.com"})
      {:ok, _} = Accounts.remove_member(Businesses.default!(), other)

      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html =
        view
        |> form("#invite-form", %{
          "invitation" => %{"email" => "other@example.com", "role" => "staff"}
        })
        |> render_submit()

      assert html =~ "is now on the team"
      assert role(other) == "staff"
      assert Accounts.list_invitations(Businesses.default!()) == []
      assert has_element?(view, "#remove-member-#{other.id}")
    end

    test "an invited member shows as confirmed once they sign up", %{conn: conn, user: owner} do
      token = invitation_token_fixture("joined@example.com", invited_by: owner)

      {:ok, member} =
        Accounts.register_user_with_password(
          valid_registration_attributes(email: "joined@example.com"),
          token
        )

      {:ok, view, _html} = live(conn, ~p"/settings/team")

      assert has_element?(view, "#user-#{member.id}-confirmation", "Confirmed")
    end

    test "says so when the email could not be sent, and lists nothing", %{conn: conn} do
      # A relay on a closed local port: refused at once, without the network.
      QuantumBilling.Settings.ensure_organization()

      QuantumBilling.Repo.update_all(QuantumBilling.Settings.Organization,
        set: [smtp_host: "127.0.0.1", smtp_port: 1, smtp_username: nil, smtp_password: nil]
      )

      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html =
        view
        |> form("#invite-form", %{
          "invitation" => %{"email" => "new@example.com", "role" => "staff"}
        })
        |> render_submit()

      assert html =~ "could not be sent"
      refute html =~ "Invitation sent"
      assert Accounts.list_invitations(Businesses.default!()) == []
    end

    test "re-inviting replaces the pending invitation rather than adding a second" do
      owner = owner_fixture()

      _first = invitation_token_fixture("new@example.com", invited_by: owner)
      second = invitation_token_fixture("new@example.com", invited_by: owner)

      # One live token per mailbox: two would mean two accounts from one
      # decision.
      assert length(Accounts.list_invitations(Businesses.default!())) == 1
      assert Accounts.invited_email(second) == "new@example.com"
    end

    test "withdrawing an invitation kills the link", %{conn: conn, user: owner} do
      token = invitation_token_fixture("new@example.com", invited_by: owner)
      assert Accounts.invited_email(token) == "new@example.com"

      {:ok, view, _html} = live(conn, ~p"/settings/team")
      [invitation] = Accounts.list_invitations(Businesses.default!())

      html = render_click(view, "revoke", %{"id" => to_string(invitation.id)})

      assert html =~ "withdrawn"
      refute Accounts.invited_email(token)
    end
  end

  describe "a change of access takes effect in open windows" do
    # Membership is checked when a LiveView mounts, so the member's open pages
    # are disconnected; they reconnect at once and are held to the new role.
    defp watch_sessions(user) do
      token = QuantumBilling.Accounts.generate_user_session_token(user)

      Phoenix.PubSub.subscribe(
        QuantumBilling.PubSub,
        "users_sessions:#{Base.url_encode64(token)}"
      )
    end

    test "demoting an owner disconnects their sessions, and is audited", %{conn: conn, user: me} do
      other = owner_fixture()
      watch_sessions(other)
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      render_click(view, "set_role", %{"id" => to_string(other.id), "role" => "staff"})

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}

      assert QuantumBilling.Repo.exists?(
               from l in QuantumBilling.Audit.AuditLog,
                 where: l.action == "member_role_changed" and l.user_id == ^me.id
             )
    end

    test "removing a member disconnects their sessions, and is audited", %{conn: conn, user: me} do
      other = user_fixture()
      watch_sessions(other)
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      render_click(view, "remove", %{"id" => to_string(other.id)})

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}

      assert QuantumBilling.Repo.exists?(
               from l in QuantumBilling.Audit.AuditLog,
                 where: l.action == "member_removed" and l.user_id == ^me.id
             )
    end
  end

  describe "roles" do
    test "promoting and demoting", %{conn: conn} do
      staff = user_fixture(%{email: "staff@example.com"})

      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html = render_click(view, "set_role", %{"id" => to_string(staff.id), "role" => "owner"})
      assert html =~ "is now owner"
      assert role(staff) == "owner"

      html = render_click(view, "set_role", %{"id" => to_string(staff.id), "role" => "staff"})
      assert html =~ "is now staff"
      assert role(staff) == "staff"
    end

    test "the last owner cannot be demoted", %{conn: conn, user: owner} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html = render_click(view, "set_role", %{"id" => to_string(owner.id), "role" => "staff"})

      # A business with no owner has nobody who can invite, administer
      # credentials or export the data, and no way back short of a console.
      assert html =~ "only owner"
      assert role(owner) == "owner"

      html = render_click(view, "remove", %{"id" => to_string(owner.id)})
      assert html =~ "only owner"
      assert role(owner) == "owner"
    end

    test "removing takes someone out of this business only", %{conn: conn} do
      staff = user_fixture(%{email: "staff@example.com"})

      {:ok, view, _html} = live(conn, ~p"/settings/team")

      view |> element("#remove-member-#{staff.id}") |> render_click()

      assert role(staff) == nil
      refute has_element?(view, "#remove-member-#{staff.id}")
      # The account itself stays.
      assert Accounts.get_user_by_email("staff@example.com")
    end

    test "an unknown role is refused" do
      staff = user_fixture()

      assert {:error, changeset} = Accounts.set_role(Businesses.default!(), staff, "superuser")
      assert {"is invalid", _} = changeset.errors[:role]
    end
  end

  describe "a role cannot be granted to yourself" do
    test "the profile form ignores a submitted role", %{conn: conn, user: owner} do
      staff = user_fixture(%{email: "staff@example.com"})

      {:ok, _updated} =
        Accounts.update_user_profile(staff, %{
          "full_name" => "Staff Person",
          "role" => "owner"
        })

      assert role(staff) == "staff"
      assert role(owner) == "owner"
      assert conn
    end
  end

  test "a staff account cannot reach this page" do
    conn = log_in_user(build_conn(), user_fixture())

    assert {:error, {:redirect, %{to: "/dashboard"}}} = live(conn, ~p"/settings/team")
  end

  describe "creating an account" do
    defp account_params(overrides \\ %{}) do
      Map.merge(
        %{
          "username" => unique_username(),
          "email" => "made@example.com",
          "password" => "temporary pass 1",
          "password_confirmation" => "temporary pass 1",
          "role" => "staff"
        },
        overrides
      )
    end

    test "sits beside the invite form", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      assert has_element?(view, "#invite-form")
      assert has_element?(view, "#create-account-form")
      assert has_element?(view, "#create-account-submit")
    end

    test "adds the account to this business, waiting for its own password", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      view
      |> form("#create-account-form", %{"account" => account_params(%{"role" => "owner"})})
      |> render_submit()

      user = Accounts.get_user_by_email("made@example.com")
      assert user.password_change_required
      assert role(user) == "owner"
      assert has_element?(view, "#user-#{user.id}")
      assert has_element?(view, "#user-#{user.id}-confirmation", "Must set password")
      refute render(view) =~ "temporary pass 1"
    end

    test "refuses an email that already has an account", %{conn: conn} do
      existing = user_fixture(%{email: "taken@example.com"})
      {:ok, _} = Accounts.remove_member(Businesses.default!(), existing)
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html =
        view
        |> form("#create-account-form", %{
          "account" => account_params(%{"email" => "TAKEN@example.com"})
        })
        |> render_submit()

      assert html =~ "Use Invite someone to add it"
      assert role(existing) == nil
      refute Accounts.get_user_by_email("taken@example.com").password_change_required
    end

    @tag token_authenticated_at: DateTime.add(DateTime.utc_now(:second), -30, :minute)
    test "needs a recent sign-in", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings/team")

      html =
        view
        |> form("#create-account-form", %{"account" => account_params()})
        |> render_submit()

      assert html =~ "sign in again"
      refute Accounts.get_user_by_email("made@example.com")
    end
  end
end
