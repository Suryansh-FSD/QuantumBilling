defmodule QuantumBillingWeb.SettingsLive.Team do
  @moduledoc """
  Owner-only: members of the current business and pending invitations.

  Inviting an existing account adds it at once. An owner can also create an
  account outright, with a temporary password its holder replaces at first
  sign-in. Removing someone removes only this business. The `on_mount` hook is
  the real guard; a plug alone isn't once the socket connects.
  """
  use QuantumBillingWeb, :live_view

  alias QuantumBilling.Accounts
  alias QuantumBilling.Audit
  alias QuantumBilling.Businesses.Membership
  alias QuantumBilling.RateLimiter

  @last_owner_message "This is the only owner. Make somebody else an owner first."
  @email_taken_message "An account already uses this email. Use Invite someone to add it."
  @account_limit 20
  @account_window_seconds 3600

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Team")
     |> assign(:active_nav, :settings)
     |> assign(:invite_email, "")
     |> assign(:invite_role, "staff")
     |> assign_account_form(Accounts.change_member_account(), "staff")
     |> load_team()}
  end

  defp assign_account_form(socket, changeset, role) do
    socket
    |> assign(:account_form, to_form(changeset, as: :account))
    |> assign(:account_role, role)
  end

  defp load_team(socket) do
    business = socket.assigns.current_scope.business

    socket
    |> assign(:members, Accounts.list_members(business))
    |> assign(:invitations, Accounts.list_invitations(business))
    |> assign(:owner_count, Accounts.count_owners(business))
  end

  def handle_event("invite", %{"invitation" => %{"email" => email, "role" => role}}, socket) do
    %{business: business, user: inviter} = socket.assigns.current_scope
    url_fun = fn token -> url(~p"/users/register?#{[token: token]}") end

    case Accounts.invite(business, email, role, inviter, url_fun) do
      {:ok, {:invited, invitation}} ->
        Audit.log_event(:member_invited, "Invitation", invitation.id,
          label: invitation.email,
          details: %{"email" => invitation.email, "role" => role}
        )

        QuantumBilling.SecurityAlerts.admin_event(
          business,
          inviter,
          "invited #{invitation.email} as #{role}"
        )

        {:noreply,
         socket
         |> put_flash(:info, "Invitation sent to #{invitation.email}.")
         |> assign(:invite_email, "")
         |> load_team()}

      {:ok, {:added, membership}} ->
        Audit.log_event(:member_invited, "User", membership.user.id,
          label: membership.user.email,
          details: %{"email" => membership.user.email, "role" => role, "existing_account" => true}
        )

        QuantumBilling.SecurityAlerts.admin_event(
          business,
          inviter,
          "gave the existing account #{email} access as #{role}"
        )

        {:noreply,
         socket
         |> put_flash(
           :info,
           "#{membership.user.email} already had an account and is now on the team."
         )
         |> assign(:invite_email, "")
         |> load_team()}

      {:error, :already_member} ->
        {:noreply, put_flash(socket, :error, "That person is already on the team.")}

      {:error, :invalid_email} ->
        {:noreply, put_flash(socket, :error, "Enter an email address to invite.")}

      {:error, {:delivery_failed, message}} ->
        {:noreply,
         socket
         |> put_flash(:error, "The invitation email could not be sent: #{message}")
         |> load_team()}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "That invitation could not be sent.")}
    end
  end

  def handle_event("validate_account", %{"account" => params}, socket) do
    changeset =
      params
      |> Accounts.change_member_account()
      |> Map.put(:action, :validate)

    {:noreply, assign_account_form(socket, changeset, Map.get(params, "role", "staff"))}
  end

  def handle_event("create_account", %{"account" => params}, socket) do
    %{business: business, user: owner} = scope = socket.assigns.current_scope
    role = Map.get(params, "role", "staff")

    cond do
      not Accounts.sudo_mode?(owner) ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "For your security, sign in again before creating an account."
         )}

      role not in Membership.roles() ->
        {:noreply, put_flash(socket, :error, "Choose Owner or Staff for the new account.")}

      not match?(
        {:ok, _remaining},
        RateLimiter.hit(
          {:member_accounts, business.id, owner.id},
          @account_limit,
          @account_window_seconds
        )
      ) ->
        {:noreply,
         put_flash(socket, :error, "Too many accounts created just now. Try again in an hour.")}

      true ->
        create_account(socket, scope, params, role)
    end
  end

  def handle_event("revoke", %{"id" => id}, socket) do
    case Accounts.get_invitation(socket.assigns.current_scope.business, id) do
      nil ->
        {:noreply, load_team(socket)}

      invitation ->
        case Accounts.revoke_invitation(invitation) do
          {:ok, _revoked} ->
            Audit.log_event(:invitation_revoked, "Invitation", invitation.id,
              label: invitation.email,
              details: %{"email" => invitation.email, "role" => invitation.role}
            )

            {:noreply,
             socket
             |> put_flash(:info, "Invitation to #{invitation.email} withdrawn.")
             |> load_team()}

          {:error, _reason} ->
            {:noreply,
             socket
             |> put_flash(:error, "That invitation could not be withdrawn. Please try again.")
             |> load_team()}
        end
    end
  end

  def handle_event("set_role", %{"id" => id, "role" => role}, socket) do
    with %Membership{user: user, role: old_role} <- find_member(socket, id) do
      case Accounts.set_role(socket.assigns.current_scope.business, user, role) do
        {:ok, _membership} ->
          if old_role != role do
            audit(socket, :member_role_changed, user,
              details: %{"role" => role},
              changes: %{"role" => %{"from" => old_role, "to" => role}}
            )
          end

          QuantumBillingWeb.UserAuth.disconnect_user(user)

          {:noreply,
           socket
           |> put_flash(:info, "#{user.email} is now #{role}.")
           |> load_team()}

        {:error, :last_owner} ->
          {:noreply, put_flash(socket, :error, @last_owner_message)}

        {:error, _reason} ->
          {:noreply,
           socket |> put_flash(:error, "That role could not be changed.") |> load_team()}
      end
    else
      nil -> {:noreply, load_team(socket)}
    end
  end

  def handle_event("remove", %{"id" => id}, socket) do
    with %Membership{user: user, role: old_role} <- find_member(socket, id) do
      case Accounts.remove_member(socket.assigns.current_scope.business, user) do
        {:ok, _membership} ->
          audit(socket, :member_removed, user, details: %{"role" => old_role})
          QuantumBillingWeb.UserAuth.disconnect_user(user)

          {:noreply,
           socket
           |> put_flash(:info, "#{user.email} no longer has access to this business.")
           |> load_team()}

        {:error, :last_owner} ->
          {:noreply, put_flash(socket, :error, @last_owner_message)}

        {:error, _reason} ->
          {:noreply, load_team(socket)}
      end
    else
      nil -> {:noreply, load_team(socket)}
    end
  end

  defp create_account(socket, %{business: business, user: owner}, params, role) do
    case Accounts.create_member_account(socket.assigns.current_scope, params) do
      {:ok, %Membership{user: user}} ->
        Audit.log_event(:member_account_created, "User", user.id,
          label: user.email,
          details: %{"email" => user.email, "username" => user.username, "role" => role}
        )

        QuantumBilling.SecurityAlerts.admin_event(
          business,
          owner,
          "created an account for #{user.email} as #{role}"
        )

        {:noreply,
         socket
         |> put_flash(
           :info,
           "Account created for #{user.email}. Give them the temporary password yourself; " <>
             "they choose their own the first time they sign in."
         )
         |> assign_account_form(Accounts.change_member_account(), "staff")
         |> load_team()}

      {:error, :email_taken} ->
        changeset =
          params
          |> Map.drop(["password", "password_confirmation"])
          |> Accounts.change_member_account()
          |> Ecto.Changeset.add_error(:email, @email_taken_message)
          |> Map.put(:action, :insert)

        {:noreply, assign_account_form(socket, changeset, role)}

      {:error, :not_owner} ->
        {:noreply,
         socket
         |> put_flash(:error, "Only an owner of this business can create accounts.")
         |> load_team()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_account_form(socket, Map.put(changeset, :action, :insert), role)}
    end
  end

  # Looked up among the members this page loaded, so an id from elsewhere does nothing.
  defp find_member(socket, user_id) do
    Enum.find(socket.assigns.members, &(to_string(&1.user_id) == user_id))
  end

  # Logged here rather than in `Accounts`: this page is the only place a
  # member's role or place on the team changes.
  defp audit(socket, action, user, opts) do
    %{business: business, user: actor} = socket.assigns.current_scope
    details = Keyword.fetch!(opts, :details)

    Audit.log_event(action, "User", user.id,
      user_id: actor.id,
      label: user.email,
      changes: Keyword.get(opts, :changes),
      details: Map.put(details, "email", user.email)
    )

    summary =
      case action do
        :member_role_changed -> "made #{user.email} #{details["role"]}"
        :member_removed -> "removed #{user.email} from the business"
      end

    QuantumBilling.SecurityAlerts.admin_event(business, actor, summary)
  end

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      sidebar={:settings}
      active_nav={@active_nav}
      active_sub={:team}
      notifications={@notifications}
      unread_count={@unread_count}
    >
      <.header>
        Team
        <:subtitle>
          Who can work in {@current_scope.business.name}. Everyone here shares its books,
          so a place on the team is full access to its invoices and clients.
        </:subtitle>
      </.header>

      <.card class="mb-3">
        <h3 class="mb-1 text-sm font-semibold">Invite someone</h3>
        <p class="mb-3 text-xs text-base-content/60">
          Someone who already has an account is added straight away. Anyone else gets a
          sign-up link that works once, expires in {QuantumBilling.Accounts.Invitation.validity_days()} days,
          and only works for the address you enter.
        </p>

        <form id="invite-form" phx-submit="invite" class="flex flex-col gap-2 sm:flex-row">
          <input
            type="email"
            name="invitation[email]"
            value={@invite_email}
            required
            placeholder="name@company.com"
            class={[filter_input_class(), "pl-3 sm:max-w-xs"]}
          />

          <select name="invitation[role]" class={form_select_class() <> " sm:w-40"}>
            <option value="staff">Staff</option>
            <option value="owner">Owner</option>
          </select>

          <button type="submit" phx-disable-with="Sending…" class={action_button_class()}>
            <.icon name="hero-paper-airplane" class="size-4" /> Send invitation
          </button>
        </form>
      </.card>

      <.card id="create-account-card" class="mb-3">
        <h3 class="mb-1 text-sm font-semibold">Create an account</h3>
        <p class="mb-3 text-xs text-base-content/60">
          For someone who can't receive an invitation email. The account joins {@current_scope.business.name} only. Give them the temporary password yourself; the first
          time they sign in they must choose their own, so you won't know it after that.
        </p>

        <.form
          for={@account_form}
          id="create-account-form"
          phx-change="validate_account"
          phx-submit="create_account"
        >
          <div class="grid gap-x-3 sm:grid-cols-2">
            <.input
              field={@account_form[:username]}
              type="text"
              label="Username"
              autocomplete="off"
              required
            />
            <.input
              field={@account_form[:email]}
              type="email"
              label="Email"
              placeholder="name@company.com"
              autocomplete="off"
              required
            />
            <.input
              field={@account_form[:password]}
              type="password"
              label="Temporary password"
              autocomplete="new-password"
              required
            />
            <.input
              field={@account_form[:password_confirmation]}
              type="password"
              label="Confirm temporary password"
              autocomplete="new-password"
              required
            />
            <.input
              id="account_role"
              name="account[role]"
              type="select"
              label="Role"
              value={@account_role}
              options={[{"Staff", "staff"}, {"Owner", "owner"}]}
              class={form_select_class() <> " w-full"}
            />
          </div>

          <button
            type="submit"
            id="create-account-submit"
            phx-disable-with="Creating…"
            class={[action_button_class(), "mt-1"]}
          >
            <.icon name="hero-user-plus" class="size-4" /> Create account
          </button>
        </.form>
      </.card>

      <.card class="mb-3">
        <h3 class="mb-3 text-sm font-semibold">Members</h3>

        <table class="table table-fixed">
          <thead>
            <tr class={table_head_class()}>
              <th>Email</th>
              <th class="w-32">Role</th>
              <th class="w-28">Status</th>
              <th class="w-56">Change</th>
            </tr>
          </thead>

          <tbody>
            <tr
              :for={%{user: user} = member <- @members}
              id={"user-#{user.id}"}
              class={table_row_class()}
            >
              <td class="truncate">
                {user.email}
                <span :if={user.id == @current_scope.user.id} class="text-xs text-base-content/45">
                  (you)
                </span>
              </td>

              <td>
                <.status_badge status={if Membership.owner?(member), do: "Active", else: "Inactive"} />
                <span class="ml-1 text-xs">{member.role}</span>
              </td>

              <td id={"user-#{user.id}-confirmation"} class="text-xs text-base-content/60">
                {cond do
                  user.password_change_required -> "Must set password"
                  user.confirmed_at -> "Confirmed"
                  true -> "Pending"
                end}
              </td>

              <td>
                <button
                  :if={not Membership.owner?(member)}
                  type="button"
                  phx-click="set_role"
                  phx-value-id={user.id}
                  phx-value-role="owner"
                  data-confirm={"Make #{user.email} an owner? Owners can administer accounts, credentials and the full data export."}
                  data-confirm-tone="neutral"
                  class="btn btn-xs btn-ghost"
                >
                  Make owner
                </button>

                <button
                  :if={Membership.owner?(member) and @owner_count > 1}
                  type="button"
                  phx-click="set_role"
                  phx-value-id={user.id}
                  phx-value-role="staff"
                  data-confirm={"Make #{user.email} staff? They will lose access to accounts, credentials and the data export."}
                  data-confirm-tone="neutral"
                  class="btn btn-xs btn-ghost"
                >
                  Make staff
                </button>

                <span
                  :if={Membership.owner?(member) and @owner_count == 1}
                  class="text-xs text-base-content/45"
                >
                  Only owner
                </span>

                <button
                  :if={not Membership.owner?(member) or @owner_count > 1}
                  type="button"
                  id={"remove-member-#{user.id}"}
                  phx-click="remove"
                  phx-value-id={user.id}
                  data-confirm={"Remove #{user.email} from #{@current_scope.business.name}? Their account and any other businesses stay as they are."}
                  class="btn btn-xs btn-ghost text-error"
                >
                  Remove
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </.card>

      <.card>
        <h3 class="mb-3 text-sm font-semibold">Invitations</h3>

        <.empty_state
          :if={@invitations == []}
          icon="hero-envelope"
          title="No invitations"
          description="Invitations you send appear here until they are used or withdrawn."
        />

        <table :if={@invitations != []} class="table table-fixed">
          <thead>
            <tr class={table_head_class()}>
              <th>Email</th>
              <th class="w-24">Role</th>
              <th class="w-32">State</th>
              <th class="w-28">Actions</th>
            </tr>
          </thead>

          <tbody>
            <tr
              :for={invitation <- @invitations}
              id={"invitation-#{invitation.id}"}
              class={table_row_class()}
            >
              <td class="truncate">{invitation.email}</td>
              <td class="text-xs">{invitation.role}</td>

              <td class="text-xs text-base-content/60">
                {cond do
                  invitation.accepted_at -> "Accepted"
                  QuantumBilling.Accounts.Invitation.pending?(invitation) -> "Pending"
                  true -> "Expired"
                end}
              </td>

              <td>
                <button
                  :if={is_nil(invitation.accepted_at)}
                  type="button"
                  phx-click="revoke"
                  phx-value-id={invitation.id}
                  data-confirm="Withdraw this invitation?"
                  class="btn btn-xs btn-ghost text-error"
                >
                  Withdraw
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </.card>
    </Layouts.app>
    """
  end
end
