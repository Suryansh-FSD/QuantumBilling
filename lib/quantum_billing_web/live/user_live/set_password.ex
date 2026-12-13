defmodule QuantumBillingWeb.UserLive.SetPassword do
  @moduledoc """
  Where an account an owner created on the Team page replaces its temporary
  password with one of its own.

  Until it does, every signed-in page sends it here (see `UserAuth`). The form
  posts to `UserSessionController.set_initial_password/2`, since only an HTTP
  response can write the new session.
  """
  use QuantumBillingWeb, :live_view

  import QuantumBillingWeb.UserLive.AuthComponents

  alias QuantumBilling.Accounts

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.auth flash={@flash}>
      <:top_link>
        <.link
          id="set-password-log-out"
          href={~p"/users/log-out"}
          method="delete"
          class={top_link_class()}
        >
          Log out
        </.link>
      </:top_link>

      <Layouts.auth_heading
        title="Choose your password"
        subtitle={"Your account #{@email} was set up with a temporary password. Replace it with one only you know."}
      />
      <div class="grid gap-6">
        <.form
          for={@form}
          id="set_password_form"
          action={~p"/users/set-password"}
          method="post"
          phx-change="validate"
          phx-submit="save"
          phx-trigger-action={@trigger_submit}
          class="space-y-3"
        >
          <input
            type="hidden"
            name={@form[:email].name}
            id="set_password_email"
            value={@email}
            autocomplete="username"
          />
          <.input
            field={@form[:password]}
            type="password"
            placeholder="New password"
            autocomplete="new-password"
            spellcheck="false"
            required
            phx-mounted={JS.focus()}
            class={input_class()}
            error_class="border-red-500"
          />
          <.input
            field={@form[:password_confirmation]}
            type="password"
            placeholder="Confirm new password"
            autocomplete="new-password"
            spellcheck="false"
            required
            class={input_class()}
            error_class="border-red-500"
          />
          <p class="text-xs text-base-content/60">
            Use at least 8 characters, and not the temporary password.
          </p>

          <.button
            id="set-password-submit"
            phx-disable-with="Saving..."
            class={primary_button_class()}
          >
            Set password and continue
          </.button>
        </.form>
      </div>
    </Layouts.auth>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user

    if user.password_change_required do
      {:ok,
       socket
       |> assign(:page_title, "Choose your password")
       |> assign(:user, user)
       |> assign(:email, user.email)
       |> assign(:trigger_submit, false)
       |> assign_form(Accounts.change_initial_password(user, %{}, hash_password: false))}
    else
      {:ok, push_navigate(socket, to: ~p"/")}
    end
  end

  @impl true
  def handle_event("validate", %{"user" => params}, socket) do
    changeset =
      socket.assigns.user
      |> Accounts.change_initial_password(params, hash_password: false)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"user" => params}, socket) do
    # Checked in full here, so a refusal shows on the form instead of after the post.
    case Accounts.change_initial_password(socket.assigns.user, params) do
      %{valid?: true} = changeset ->
        {:noreply, socket |> assign(:trigger_submit, true) |> assign_form(changeset)}

      changeset ->
        {:noreply, assign_form(socket, Map.put(changeset, :action, :insert))}
    end
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    assign(socket, :form, to_form(changeset, as: "user"))
  end
end
