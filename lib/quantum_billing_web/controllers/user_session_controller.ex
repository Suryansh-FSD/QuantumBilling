defmodule QuantumBillingWeb.UserSessionController do
  use QuantumBillingWeb, :controller

  alias QuantumBilling.Accounts
  alias QuantumBilling.Accounts.TwoFactor
  alias QuantumBilling.RateLimiter
  alias QuantumBillingWeb.UserAuth

  def create(conn, %{"_action" => "confirmed"} = params) do
    create(conn, params, "User confirmed successfully.")
  end

  def create(conn, params) do
    create(conn, params, "Welcome back!")
  end

  # magic link login
  defp create(conn, %{"user" => %{"token" => token} = user_params}, info) do
    case Accounts.login_user_by_magic_link(token) do
      {:ok, {user, tokens_to_disconnect}} ->
        UserAuth.disconnect_sessions(tokens_to_disconnect)
        finish_login(conn, user, user_params, info)

      _ ->
        conn
        |> put_flash(:error, "The link is invalid or it has expired.")
        |> redirect(to: ~p"/users/log-in")
    end
  end

  # email + password login
  defp create(conn, %{"user" => user_params}, info) do
    %{"email" => email, "password" => password} = user_params
    # Key on the client address: behind the proxy every socket is the proxy's.
    ip = QuantumBillingWeb.ClientIP.client_ip_tuple(conn)
    ip_key = {:login_ip, ip}
    email_key = {:login_email, String.downcase(String.trim(email || ""))}

    cond do
      RateLimiter.limited?(ip_key, 10) ->
        conn
        |> put_flash(
          :error,
          "Too many login attempts from this network. Please wait a minute and try again."
        )
        |> redirect(to: ~p"/users/log-in")

      RateLimiter.limited?(email_key, 5) ->
        conn
        |> put_flash(
          :error,
          "Too many failed attempts for this account. Please wait a minute and try again."
        )
        |> redirect(to: ~p"/users/log-in")

      true ->
        case Accounts.get_user_by_email_and_password(email, password) do
          %{confirmed_at: nil} ->
            conn
            |> put_flash(
              :error,
              "Please confirm your email first — check your inbox for the link."
            )
            |> put_flash(:email, String.slice(email, 0, 160))
            |> redirect(to: ~p"/users/log-in")

          nil ->
            RateLimiter.hit(ip_key, 10, 60)

            # The attempt that locks the account tells its holder.
            with {:ok, 0} <- RateLimiter.hit(email_key, 5, 60) do
              QuantumBilling.SecurityAlerts.failed_passwords(
                email,
                QuantumBillingWeb.ClientIP.to_string_ip(ip)
              )
            end

            conn
            |> put_flash(:error, "Invalid email or password")
            |> put_flash(:email, String.slice(email, 0, 160))
            |> redirect(to: ~p"/users/log-in")

          user ->
            RateLimiter.reset(ip_key)
            RateLimiter.reset(email_key)
            finish_login(conn, user, user_params, info)
        end
    end
  end

  # Both password and magic-link login end here, so 2FA guards both.
  # Skipped for a caller already signed in as this user.
  defp finish_login(conn, user, user_params, info) do
    cond do
      already_signed_in_as?(conn, user) ->
        conn
        |> put_flash(:info, info)
        |> UserAuth.log_in_user(user, user_params)

      TwoFactor.enabled?(user) ->
        conn
        |> UserAuth.stash_pending_two_factor(user, user_params)
        |> redirect(to: ~p"/users/two-factor")

      true ->
        conn
        |> put_flash(:info, info)
        |> UserAuth.log_in_or_hold(user, user_params)
    end
  end

  defp already_signed_in_as?(conn, user) do
    case conn.assigns[:current_scope] do
      %{user: %{id: id}} -> id == user.id
      _ -> false
    end
  end

  @doc """
  Verifies the second factor for a sign-in stashed by `UserAuth.stash_pending_two_factor/3`.
  The only place it is checked, so a recovery code is used once.
  """
  def verify_two_factor(conn, %{"user" => %{"code" => code}}) do
    case UserAuth.pending_two_factor(conn) do
      nil ->
        conn
        |> put_flash(:error, "That sign-in attempt has expired. Please start again.")
        |> redirect(to: ~p"/users/log-in")

      {user, pending} ->
        rate_key = {:two_factor, user.id}

        case RateLimiter.hit(rate_key, 5, 300) do
          {:error, :rate_limited, retry_after} ->
            minutes = max(1, div(retry_after + 59, 60))

            conn
            |> put_flash(
              :error,
              "Too many invalid 2FA attempts. Please wait #{minutes} minute(s) before trying again."
            )
            |> redirect(to: ~p"/users/two-factor")

          {:ok, remaining} ->
            case TwoFactor.verify(user, code) do
              {:ok, user} ->
                RateLimiter.reset(rate_key)

                conn
                |> put_flash(:info, "Welcome back!")
                |> UserAuth.complete_two_factor_login(user, pending)

              {:error, _reason} ->
                # The last allowed attempt failing, after a correct password,
                # means someone else may have the password.
                if remaining == 0 do
                  QuantumBilling.SecurityAlerts.failed_two_factor(
                    user,
                    conn
                    |> QuantumBillingWeb.ClientIP.client_ip_tuple()
                    |> QuantumBillingWeb.ClientIP.to_string_ip()
                  )
                end

                conn
                |> put_flash(:error, "That code is not valid. Please try again.")
                |> redirect(to: ~p"/users/two-factor")
            end
        end
    end
  end

  def update_password(conn, %{"user" => user_params} = params) do
    user = conn.assigns.current_scope.user
    true = Accounts.sudo_mode?(user)
    {:ok, {_user, expired_tokens}} = Accounts.update_user_password(user, user_params)

    # disconnect all existing LiveViews with old sessions
    UserAuth.disconnect_sessions(expired_tokens)

    conn
    |> put_session(:user_return_to, ~p"/users/settings")
    |> create(params, "Password updated successfully!")
  end

  @doc """
  Replaces the temporary password of an account an owner created, then signs
  in again with the new one. Posted by `UserLive.SetPassword`.
  """
  def set_initial_password(conn, %{"user" => user_params}) do
    user = conn.assigns.current_scope.user

    case Accounts.set_initial_password(user, user_params) do
      {:ok, {user, expired_tokens}} ->
        UserAuth.disconnect_sessions(expired_tokens)

        # The address comes from the account, never the form, so the new
        # session is always this account's.
        params = %{"user" => Map.put(user_params, "email", user.email)}

        conn
        |> put_session(:user_return_to, ~p"/")
        |> create(params, "Password set. Welcome aboard!")

      {:error, :not_required} ->
        redirect(conn, to: ~p"/")

      {:error, %Ecto.Changeset{}} ->
        conn
        |> put_flash(:error, "That password could not be saved. Please try again.")
        |> redirect(to: ~p"/users/set-password")
    end
  end

  @doc """
  Signs in a browser that waited at /users/session-conflict, once the device
  already signed in allowed it. Posted by that page on its own.
  """
  def finish_conflict(conn, _params) do
    with %{"token" => token} = pending <- UserAuth.pending_sign_in(conn),
         {:ok, user} <- Accounts.consume_approved_sign_in_request(token) do
      conn
      |> put_flash(:info, "Welcome back!")
      |> UserAuth.complete_held_sign_in(user, pending)
    else
      # Not allowed (yet): the waiting page shows why, or sends it to log in.
      _not_approved -> redirect(conn, to: ~p"/users/session-conflict")
    end
  end

  @doc "Gives up a held sign-in: withdraws the request and goes back to log in."
  def cancel_conflict(conn, _params) do
    if pending = UserAuth.pending_sign_in(conn) do
      Accounts.cancel_sign_in_request(pending["token"])
    end

    conn
    |> UserAuth.clear_pending_sign_in()
    |> redirect(to: ~p"/users/log-in")
  end

  def delete(conn, _params) do
    conn
    |> put_flash(:info, "Logged out successfully.")
    |> UserAuth.log_out_user()
  end
end
