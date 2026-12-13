defmodule QuantumBilling.MemberAccountsTest do
  @moduledoc """
  Accounts an owner creates on the Team page: who may create them, which
  business they join, and the temporary password their holder must replace.
  """
  # Not async: the isolation cases create a second business, which runs DDL.
  use QuantumBilling.DataCase, async: false

  import QuantumBilling.AccountsFixtures

  alias QuantumBilling.Accounts
  alias QuantumBilling.Accounts.{Invitation, Scope, User, UserToken}
  alias QuantumBilling.Businesses

  @temporary "temporary pass 1"

  defp attrs(overrides \\ %{}) do
    Map.merge(
      %{
        "username" => unique_username(),
        "email" => unique_user_email(),
        "password" => @temporary,
        "password_confirmation" => @temporary,
        "role" => "staff"
      },
      overrides
    )
  end

  setup do
    %{scope: owner_scope_fixture()}
  end

  describe "create_member_account/2" do
    test "creates a confirmed staff account in the owner's business only", %{scope: scope} do
      assert {:ok, membership} = Accounts.create_member_account(scope, attrs())

      user = Repo.get!(User, membership.user.id)
      assert membership.business_id == scope.business.id
      assert membership.role == "staff"
      assert user.confirmed_at
      assert user.password_change_required
      assert User.valid_password?(user, @temporary)
      refute user.hashed_password == @temporary

      assert [%{business_id: business_id}] =
               Repo.all(
                 from m in QuantumBilling.Businesses.Membership, where: m.user_id == ^user.id
               )

      assert business_id == scope.business.id
    end

    test "creates an owner account", %{scope: scope} do
      assert {:ok, membership} =
               Accounts.create_member_account(scope, attrs(%{"role" => "owner"}))

      assert role(membership.user) == "owner"
    end

    test "refuses a role other than owner or staff", %{scope: scope} do
      email = unique_user_email()

      assert {:error, %Ecto.Changeset{}} =
               Accounts.create_member_account(
                 scope,
                 attrs(%{"email" => email, "role" => "admin"})
               )

      refute Accounts.get_user_by_email(email)
    end

    test "refuses an email that already has an account, whatever its case", %{scope: scope} do
      existing = user_fixture()
      shouted = "  " <> String.upcase(existing.email) <> " "

      assert {:error, :email_taken} =
               Accounts.create_member_account(scope, attrs(%{"email" => shouted}))

      assert Repo.get!(User, existing.id).hashed_password == existing.hashed_password
    end

    test "shows field errors for invalid details", %{scope: scope} do
      assert {:error, changeset} =
               Accounts.create_member_account(
                 scope,
                 attrs(%{"password" => "short", "password_confirmation" => "other"})
               )

      assert %{password: _, password_confirmation: _} = errors_on(changeset)
    end

    test "refuses a staff member", %{scope: scope} do
      staff = user_fixture()
      staff_scope = %{scope | user: staff, membership: Businesses.get_membership(staff, 1)}
      email = unique_user_email()

      assert {:error, :not_owner} =
               Accounts.create_member_account(staff_scope, attrs(%{"email" => email}))

      refute Accounts.get_user_by_email(email)
    end

    test "refuses an owner who was demoted after the page loaded", %{scope: scope} do
      # Another owner, so the demotion is not refused as the last one.
      owner_fixture()
      {:ok, _} = Accounts.set_role(scope.business, scope.user, "staff")

      assert {:error, :not_owner} = Accounts.create_member_account(scope, attrs())
    end

    test "refuses a scope with no business" do
      assert {:error, :not_owner} =
               Accounts.create_member_account(Scope.for_user(owner_fixture()), attrs())
    end
  end

  describe "isolation between businesses" do
    setup %{scope: scope} do
      outsider = owner_fixture()
      {:ok, other} = Businesses.create(outsider, %{"name" => "Other Firm"})
      %{other: other, outsider: outsider, scope: scope}
    end

    test "an owner of one business cannot create accounts in another", %{
      scope: scope,
      other: other
    } do
      forged = %Scope{user: scope.user, business: other}
      email = unique_user_email()

      assert {:error, :not_owner} =
               Accounts.create_member_account(forged, attrs(%{"email" => email}))

      refute Accounts.get_user_by_email(email)
    end

    test "an archived business accepts no new accounts", %{outsider: outsider, other: other} do
      scope =
        Scope.put_membership(
          Scope.for_user(outsider),
          Businesses.get_membership(outsider, other.id)
        )

      {:ok, _} = Businesses.archive(outsider, other)

      assert {:error, :not_owner} = Accounts.create_member_account(scope, attrs())
    end

    test "withdraws this business's pending invitation and leaves the other's", %{
      scope: scope,
      other: other,
      outsider: outsider
    } do
      email = unique_user_email()
      invitation_token_fixture(email)
      invitation_token_fixture(email, business: other, invited_by: outsider)

      assert {:ok, membership} = Accounts.create_member_account(scope, attrs(%{"email" => email}))

      assert [%Invitation{business_id: business_id}] =
               Repo.all(from i in Invitation, where: i.email == ^email)

      assert business_id == other.id
      assert role(membership.user, other) == nil
    end
  end

  describe "set_initial_password/2" do
    setup %{scope: scope} do
      {:ok, membership} = Accounts.create_member_account(scope, attrs())
      %{user: Repo.get!(User, membership.user.id)}
    end

    test "replaces the temporary password, clears the flag and expires tokens", %{user: user} do
      _token = Accounts.generate_user_session_token(user)

      assert {:ok, {updated, [_expired]}} =
               Accounts.set_initial_password(user, %{
                 "password" => "my own password",
                 "password_confirmation" => "my own password"
               })

      refute updated.password_change_required
      assert User.valid_password?(updated, "my own password")
      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "refuses the temporary password itself", %{user: user} do
      assert {:error, changeset} =
               Accounts.set_initial_password(user, %{
                 "password" => @temporary,
                 "password_confirmation" => @temporary
               })

      assert "must be different from the temporary password" in errors_on(changeset).password
      assert Repo.get!(User, user.id).password_change_required
    end

    test "refuses an account that already chose its password" do
      assert {:error, :not_required} =
               Accounts.set_initial_password(user_fixture(), %{"password" => "anything at all"})
    end

    test "a password reset also clears the flag", %{user: user} do
      assert {:ok, {updated, _}} =
               Accounts.reset_user_password(user, %{"password" => "reset password 1"})

      refute updated.password_change_required
    end
  end
end
