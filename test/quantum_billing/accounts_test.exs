defmodule QuantumBilling.AccountsTest do
  use QuantumBilling.DataCase

  alias QuantumBilling.Accounts
  alias QuantumBilling.Businesses

  import QuantumBilling.AccountsFixtures
  alias QuantumBilling.Accounts.{User, UserToken}

  describe "get_user_by_email/1" do
    test "does not return the user if the email does not exist" do
      refute Accounts.get_user_by_email("unknown@example.com")
    end

    test "returns the user if the email exists" do
      %{id: id} = user = user_fixture()
      assert %User{id: ^id} = Accounts.get_user_by_email(user.email)
    end
  end

  describe "get_user_by_email_and_password/2" do
    test "does not return the user if the email does not exist" do
      refute Accounts.get_user_by_email_and_password("unknown@example.com", "hello world!")
    end

    test "does not return the user if the password is not valid" do
      user = user_fixture() |> set_password()
      refute Accounts.get_user_by_email_and_password(user.email, "invalid")
    end

    test "returns the user if the email and password are valid" do
      %{id: id} = user = user_fixture() |> set_password()

      assert %User{id: ^id} =
               Accounts.get_user_by_email_and_password(user.email, valid_user_password())
    end
  end

  describe "get_user!/1" do
    test "raises if id is invalid" do
      assert_raise Ecto.NoResultsError, fn ->
        Accounts.get_user!(-1)
      end
    end

    test "returns the user with the given id" do
      %{id: id} = user = user_fixture()
      assert %User{id: ^id} = Accounts.get_user!(user.id)
    end
  end

  describe "register_user/1" do
    test "requires email to be set" do
      {:error, changeset} = Accounts.register_user(%{})

      assert %{email: ["can't be blank"]} = errors_on(changeset)
    end

    test "validates email when given" do
      {:error, changeset} = Accounts.register_user(%{email: "not valid"})

      assert %{email: ["must have the @ sign and no spaces"]} = errors_on(changeset)
    end

    test "validates maximum values for email for security" do
      too_long = String.duplicate("db", 100)
      {:error, changeset} = Accounts.register_user(%{email: too_long})
      assert "should be at most 160 character(s)" in errors_on(changeset).email
    end

    test "validates email uniqueness" do
      %{email: email} = user_fixture()
      {:error, changeset} = Accounts.register_user(%{email: email})
      assert "has already been taken" in errors_on(changeset).email

      # Now try with the uppercased email too, to check that email case is ignored.
      {:error, changeset} = Accounts.register_user(%{email: String.upcase(email)})
      assert "has already been taken" in errors_on(changeset).email
    end

    test "registers users without password" do
      email = unique_user_email()
      {:ok, user} = Accounts.register_user(valid_user_attributes(email: email))
      assert user.email == email
      assert is_nil(user.hashed_password)
      assert is_nil(user.confirmed_at)
      assert is_nil(user.password)
    end
  end

  describe "register_user_with_password/1" do
    test "registers an unconfirmed user with a hashed password" do
      email = unique_user_email()
      username = unique_username()

      {:ok, user} =
        Accounts.register_user_with_password(
          valid_registration_attributes(email: email, username: username)
        )

      assert user.email == email
      assert user.username == username
      # the emailed confirmation link is what activates the account
      assert is_nil(user.confirmed_at)
      assert is_nil(user.password)
      assert User.valid_password?(user, valid_user_password())
    end

    test "requires the password confirmation to match" do
      {:error, changeset} =
        Accounts.register_user_with_password(
          valid_registration_attributes(password_confirmation: "not the same")
        )

      assert %{password_confirmation: ["does not match password"]} = errors_on(changeset)
    end

    test "validates password length" do
      {:error, changeset} =
        Accounts.register_user_with_password(
          valid_registration_attributes(password: "short", password_confirmation: "short")
        )

      assert "should be at least 8 character(s)" in errors_on(changeset).password
    end

    test "requires a username" do
      {:error, changeset} =
        Accounts.register_user_with_password(%{
          email: unique_user_email(),
          password: valid_user_password()
        })

      assert %{username: ["can't be blank"]} = errors_on(changeset)
    end

    test "validates the username format and length" do
      {:error, changeset} =
        Accounts.register_user_with_password(
          valid_registration_attributes(username: "no spaces!")
        )

      assert "may only contain letters, numbers, dots, dashes and underscores" in errors_on(
               changeset
             ).username

      {:error, changeset} =
        Accounts.register_user_with_password(valid_registration_attributes(username: "ab"))

      assert "should be at least 3 character(s)" in errors_on(changeset).username
    end

    test "validates username uniqueness" do
      # The first account takes the bootstrap slot, so the second needs an
      # invitation before its username is even looked at.
      user = registered_user_fixture()
      token = invitation_token_fixture("invited@example.com")

      {:error, changeset} =
        Accounts.register_user_with_password(
          valid_registration_attributes(username: user.username, email: "invited@example.com"),
          token
        )

      assert "has already been taken" in errors_on(changeset).username
    end

    test "the first account is the owner, and registration then closes" do
      assert Accounts.bootstrap?()

      first = registered_user_fixture()
      assert role(first) == "owner"

      refute Accounts.bootstrap?()

      # Accounts share all the books, so a second one is invited, never claimed.
      assert {:error, changeset} =
               Accounts.register_user_with_password(valid_registration_attributes())

      assert ["Registration on this installation is by invitation." <> _] =
               errors_on(changeset).email
    end

    test "an invitation admits exactly one account, for the invited address" do
      _first = registered_user_fixture()
      token = invitation_token_fixture("invited@example.com")

      assert Accounts.invited_email(token) == "invited@example.com"

      assert {:ok, user} =
               Accounts.register_user_with_password(
                 valid_registration_attributes(email: "invited@example.com"),
                 token
               )

      assert role(user) == "staff"

      # Spent, not reusable.
      refute Accounts.invited_email(token)

      assert {:error, _changeset} =
               Accounts.register_user_with_password(
                 valid_registration_attributes(email: "someone@example.com"),
                 token
               )
    end

    test "an invited account starts confirmed, with no confirmation token" do
      _first = registered_user_fixture()
      token = invitation_token_fixture("invited@example.com")

      assert {:ok, user} =
               Accounts.register_user_with_password(
                 valid_registration_attributes(email: "invited@example.com"),
                 token
               )

      assert user.confirmed_at
      assert Accounts.get_user!(user.id).confirmed_at
      refute Repo.get_by(UserToken, user_id: user.id, context: "confirm")
    end

    test "an invitation registers only the address it was sent to" do
      _first = registered_user_fixture()
      token = invitation_token_fixture("invited@example.com")

      assert {:error, changeset} =
               Accounts.register_user_with_password(
                 valid_registration_attributes(email: "someone@example.com"),
                 token
               )

      assert "must be the address the invitation was sent to" in errors_on(changeset).email
      refute Accounts.get_user_by_email("someone@example.com")
      refute Accounts.get_user_by_email("invited@example.com")

      # Rolled back with the insert: the invitation still works for its address.
      assert Accounts.invited_email(token) == "invited@example.com"
    end

    test "an invitation ignores the case of its address" do
      _first = registered_user_fixture()
      token = invitation_token_fixture("invited@example.com")

      assert {:ok, user} =
               Accounts.register_user_with_password(
                 valid_registration_attributes(email: "Invited@Example.com"),
                 token
               )

      assert user.confirmed_at
    end

    test "an invitation whose email is refused is not left pending, and is logged" do
      owner = owner_fixture()

      # A private relay: refused before connecting, without the network.
      QuantumBilling.Settings.ensure_organization()

      Repo.update_all(QuantumBilling.Settings.Organization,
        set: [smtp_host: "127.0.0.1", smtp_port: 1, smtp_username: nil, smtp_password: nil]
      )

      assert {:error, {:delivery_failed, message}} =
               Accounts.invite(
                 Businesses.default!(),
                 "invited@example.com",
                 "staff",
                 owner,
                 &"http://localhost/#{&1}"
               )

      assert message =~ "not allowed"
      assert Accounts.list_invitations(Businesses.default!()) == []

      assert [%{kind: "account", status: "failed"}] = deliveries_to("invited@example.com")
    end

    test "a sent invitation is logged as delivered" do
      _token = invitation_token_fixture("invited@example.com")

      assert [%{kind: "account", status: "sent", subject: subject}] =
               deliveries_to("invited@example.com")

      assert subject =~ "invited"
    end

    test "an expired invitation is refused" do
      _first = registered_user_fixture()
      token = invitation_token_fixture("invited@example.com")

      QuantumBilling.Repo.update_all(QuantumBilling.Accounts.Invitation,
        set: [
          expires_at: DateTime.utc_now() |> DateTime.add(-1, :day) |> DateTime.truncate(:second)
        ]
      )

      refute Accounts.invited_email(token)

      assert {:error, changeset} =
               Accounts.register_user_with_password(
                 valid_registration_attributes(email: "invited@example.com"),
                 token
               )

      assert ["That invitation link is invalid or has expired."] = errors_on(changeset).email
    end

    test "a submitted role is ignored — it is granted, not claimed" do
      _first = registered_user_fixture()
      token = invitation_token_fixture("invited@example.com")

      assert {:ok, user} =
               Accounts.register_user_with_password(
                 valid_registration_attributes(email: "invited@example.com", role: "owner"),
                 token
               )

      # `role` is never cast; the invitation decides it.
      assert role(user) == "staff"
    end

    test "the last owner cannot be demoted" do
      business = Businesses.default!()
      owner = registered_user_fixture()
      assert role(owner) == "owner"

      assert {:error, :last_owner} = Accounts.set_role(business, owner, "staff")
      assert {:error, :last_owner} = Accounts.remove_member(business, owner)
      assert Accounts.count_owners(business) == 1

      # With a second owner in place it is allowed.
      second = user_fixture()
      {:ok, _} = Accounts.set_role(business, second, "owner")

      assert {:ok, demoted} = Accounts.set_role(business, owner, "staff")
      assert demoted.role == "staff"
      assert Accounts.count_owners(business) == 1
    end

    test "concurrent owner removals leave at least one owner" do
      business = Businesses.default!()
      owner1 = owner_fixture()
      owner2 = user_fixture()
      {:ok, _} = Accounts.set_role(business, owner2, "owner")
      assert Accounts.count_owners(business) == 2

      test_pid = self()

      task1 =
        Task.async(fn ->
          Ecto.Adapters.SQL.Sandbox.allow(QuantumBilling.Repo, test_pid, self())
          Accounts.remove_member(business, owner1)
        end)

      task2 =
        Task.async(fn ->
          Ecto.Adapters.SQL.Sandbox.allow(QuantumBilling.Repo, test_pid, self())
          Accounts.remove_member(business, owner2)
        end)

      res1 = Task.await(task1)
      res2 = Task.await(task2)

      results = [res1, res2]
      assert Enum.count(results, &match?({:ok, _}, &1)) == 1
      assert Enum.count(results, &match?({:error, :last_owner}, &1)) == 1
      assert Accounts.count_owners(business) == 1
    end

    test "an invitation to an existing account adds the membership at once" do
      business = Businesses.default!()
      owner = owner_fixture()
      user = user_fixture()
      {:ok, _} = Accounts.remove_member(business, user)

      assert {:ok, {:added, membership}} =
               Accounts.invite(business, user.email, "staff", owner, fn _ ->
                 flunk("no invitation email for an existing account")
               end)

      assert membership.user_id == user.id

      assert {:error, :already_member} =
               Accounts.invite(business, user.email, "staff", owner, & &1)

      assert Accounts.list_invitations(business) == []
    end

    test "a token that is not a token is refused without reaching the database" do
      _first = registered_user_fixture()

      for bogus <- ["", "not-base64!!", "YWJj", nil] do
        assert Accounts.invited_email(bogus) == nil
      end
    end

    test "validates the email alongside the password" do
      {:error, changeset} =
        Accounts.register_user_with_password(
          valid_registration_attributes(email: "not valid", password: "short")
        )

      assert %{email: ["must have the @ sign and no spaces"]} = errors_on(changeset)
      assert %{password: ["should be at least 8 character(s)"]} = errors_on(changeset)
    end
  end

  describe "confirm_user_by_token/1" do
    setup do
      user = registered_user_fixture()

      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_confirmation_instructions(user, url)
        end)

      %{user: user, token: token}
    end

    test "confirms the account and expires every outstanding token", %{user: user, token: token} do
      assert {:ok, confirmed} = Accounts.confirm_user_by_token(token)
      assert confirmed.id == user.id
      assert confirmed.confirmed_at
      refute Repo.get_by(Accounts.UserToken, user_id: user.id)
    end

    test "cannot be spent twice", %{token: token} do
      assert {:ok, _user} = Accounts.confirm_user_by_token(token)
      assert {:error, :not_found} = Accounts.confirm_user_by_token(token)
    end

    test "rejects an unknown token" do
      assert {:error, :not_found} = Accounts.confirm_user_by_token("oops")
    end

    test "rejects an expired token", %{token: token, user: user} do
      {1, nil} =
        Repo.update_all(Accounts.UserToken,
          set: [inserted_at: ~U[2020-01-01 00:00:00Z]]
        )

      assert {:error, :not_found} = Accounts.confirm_user_by_token(token)
      refute Repo.get!(Accounts.User, user.id).confirmed_at
    end
  end

  describe "sudo_mode?/2" do
    test "validates the authenticated_at time" do
      now = DateTime.utc_now()

      assert Accounts.sudo_mode?(%User{authenticated_at: DateTime.utc_now()})
      assert Accounts.sudo_mode?(%User{authenticated_at: DateTime.add(now, -19, :minute)})
      refute Accounts.sudo_mode?(%User{authenticated_at: DateTime.add(now, -21, :minute)})

      # minute override
      refute Accounts.sudo_mode?(
               %User{authenticated_at: DateTime.add(now, -11, :minute)},
               -10
             )

      # not authenticated
      refute Accounts.sudo_mode?(%User{})
    end
  end

  describe "change_user_email/3" do
    test "returns a user changeset" do
      assert %Ecto.Changeset{} = changeset = Accounts.change_user_email(%User{})
      assert changeset.required == [:email]
    end
  end

  describe "deliver_user_update_email_instructions/3" do
    setup do
      %{user: user_fixture()}
    end

    test "sends token through notification", %{user: user} do
      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_update_email_instructions(user, "current@example.com", url)
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)
      assert user_token = Repo.get_by(UserToken, token: :crypto.hash(:sha256, token))
      assert user_token.user_id == user.id
      assert user_token.sent_to == user.email
      assert user_token.context == "change:current@example.com"
    end

    test "is written to the delivery ledger", %{user: user} do
      {:ok, _email} =
        Accounts.deliver_user_update_email_instructions(user, "current@example.com", & &1)

      assert %{kind: "account", status: "sent"} =
               Enum.find(deliveries_to(user.email), &(&1.subject == "Update email instructions"))
    end
  end

  describe "update_user_email/2" do
    setup do
      user = unconfirmed_user_fixture()
      email = unique_user_email()

      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_update_email_instructions(%{user | email: email}, user.email, url)
        end)

      %{user: user, token: token, email: email}
    end

    test "updates the email with a valid token", %{user: user, token: token, email: email} do
      assert {:ok, %{email: ^email}} = Accounts.update_user_email(user, token)
      changed_user = Repo.get!(User, user.id)
      assert changed_user.email != user.email
      assert changed_user.email == email
      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email with invalid token", %{user: user} do
      assert Accounts.update_user_email(user, "oops") ==
               {:error, :transaction_aborted}

      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email if user email changed", %{user: user, token: token} do
      assert Accounts.update_user_email(%{user | email: "current@example.com"}, token) ==
               {:error, :transaction_aborted}

      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email if token expired", %{user: user, token: token} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])

      assert Accounts.update_user_email(user, token) ==
               {:error, :transaction_aborted}

      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end
  end

  describe "change_user_password/3" do
    test "returns a user changeset" do
      assert %Ecto.Changeset{} = changeset = Accounts.change_user_password(%User{})
      assert changeset.required == [:password]
    end

    test "allows fields to be set" do
      changeset =
        Accounts.change_user_password(
          %User{},
          %{
            "password" => "new valid password"
          },
          hash_password: false
        )

      assert changeset.valid?
      assert get_change(changeset, :password) == "new valid password"
      assert is_nil(get_change(changeset, :hashed_password))
    end
  end

  describe "update_user_password/2" do
    setup do
      %{user: user_fixture()}
    end

    test "validates password", %{user: user} do
      {:error, changeset} =
        Accounts.update_user_password(user, %{
          password: "short",
          password_confirmation: "another"
        })

      assert %{
               password: ["should be at least 8 character(s)"],
               password_confirmation: ["does not match password"]
             } = errors_on(changeset)
    end

    test "validates maximum values for password for security", %{user: user} do
      too_long = String.duplicate("db", 100)

      {:error, changeset} =
        Accounts.update_user_password(user, %{password: too_long})

      assert "should be at most 72 character(s)" in errors_on(changeset).password
    end

    test "updates the password", %{user: user} do
      {:ok, {user, expired_tokens}} =
        Accounts.update_user_password(user, %{
          password: "new valid password"
        })

      assert expired_tokens == []
      assert is_nil(user.password)
      assert Accounts.get_user_by_email_and_password(user.email, "new valid password")
    end

    test "deletes all tokens for the given user", %{user: user} do
      _ = Accounts.generate_user_session_token(user)

      {:ok, {_, _}} =
        Accounts.update_user_password(user, %{
          password: "new valid password"
        })

      refute Repo.get_by(UserToken, user_id: user.id)
    end
  end

  describe "generate_user_session_token/1" do
    setup do
      %{user: user_fixture()}
    end

    test "generates a token", %{user: user} do
      token = Accounts.generate_user_session_token(user)
      assert user_token = Repo.get_by(UserToken, token: token)
      assert user_token.context == "session"
      assert user_token.authenticated_at != nil

      # Creating the same token for another user should fail
      assert_raise Ecto.ConstraintError, fn ->
        Repo.insert!(%UserToken{
          token: user_token.token,
          user_id: user_fixture().id,
          context: "session"
        })
      end
    end

    test "duplicates the authenticated_at of given user in new token", %{user: user} do
      user = %{user | authenticated_at: DateTime.add(DateTime.utc_now(:second), -3600)}
      token = Accounts.generate_user_session_token(user)
      assert user_token = Repo.get_by(UserToken, token: token)
      assert user_token.authenticated_at == user.authenticated_at
      assert DateTime.compare(user_token.inserted_at, user.authenticated_at) == :gt
    end
  end

  describe "get_user_by_session_token/1" do
    setup do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      %{user: user, token: token}
    end

    test "returns user by token", %{user: user, token: token} do
      assert {session_user, token_inserted_at} = Accounts.get_user_by_session_token(token)
      assert session_user.id == user.id
      assert session_user.authenticated_at != nil
      assert token_inserted_at != nil
    end

    test "does not return user for invalid token" do
      refute Accounts.get_user_by_session_token("oops")
    end

    test "does not return user for expired token", %{token: token} do
      dt = ~N[2020-01-01 00:00:00]
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: dt, authenticated_at: dt])
      refute Accounts.get_user_by_session_token(token)
    end
  end

  describe "get_user_by_magic_link_token/1" do
    setup do
      user = user_fixture()
      {encoded_token, _hashed_token} = generate_user_magic_link_token(user)
      %{user: user, token: encoded_token}
    end

    test "returns user by token", %{user: user, token: token} do
      assert session_user = Accounts.get_user_by_magic_link_token(token)
      assert session_user.id == user.id
    end

    test "does not return user for invalid token" do
      refute Accounts.get_user_by_magic_link_token("oops")
    end

    test "does not return user for expired token", %{token: token} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])
      refute Accounts.get_user_by_magic_link_token(token)
    end
  end

  describe "login_user_by_magic_link/1" do
    test "confirms user and expires tokens" do
      user = unconfirmed_user_fixture()
      refute user.confirmed_at
      {encoded_token, hashed_token} = generate_user_magic_link_token(user)

      assert {:ok, {user, [%{token: ^hashed_token}]}} =
               Accounts.login_user_by_magic_link(encoded_token)

      assert user.confirmed_at
    end

    test "returns user and (deleted) token for confirmed user" do
      user = user_fixture()
      assert user.confirmed_at
      {encoded_token, _hashed_token} = generate_user_magic_link_token(user)
      assert {:ok, {^user, []}} = Accounts.login_user_by_magic_link(encoded_token)
      # one time use only
      assert {:error, :not_found} = Accounts.login_user_by_magic_link(encoded_token)
    end

    test "raises when unconfirmed user has password set" do
      user = unconfirmed_user_fixture()
      {1, nil} = Repo.update_all(User, set: [hashed_password: "hashed"])
      {encoded_token, _hashed_token} = generate_user_magic_link_token(user)

      assert_raise RuntimeError, ~r/magic link log in is not allowed/, fn ->
        Accounts.login_user_by_magic_link(encoded_token)
      end
    end
  end

  describe "delete_user_session_token/1" do
    test "deletes the token" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      assert Accounts.delete_user_session_token(token) == :ok
      refute Accounts.get_user_by_session_token(token)
    end
  end

  describe "deliver_login_instructions/2" do
    setup do
      %{user: unconfirmed_user_fixture()}
    end

    test "sends token through notification", %{user: user} do
      token =
        extract_user_token(fn url ->
          Accounts.deliver_login_instructions(user, url)
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)
      assert user_token = Repo.get_by(UserToken, token: :crypto.hash(:sha256, token))
      assert user_token.user_id == user.id
      assert user_token.sent_to == user.email
      assert user_token.context == "login"
    end
  end

  describe "inspect/2 for the User module" do
    test "does not include password" do
      refute inspect(%User{password: "123456"}) =~ "password: \"123456\""
    end
  end

  defp deliveries_to(email) do
    Enum.filter(QuantumBilling.Mail.list_recent_deliveries(100), &(&1.to_email == email))
  end
end
