defmodule QuantumBilling.Accounts.Scope do
  @moduledoc """
  The caller's scope (user, business and role), passed as the first argument to contexts.
  """

  alias QuantumBilling.Accounts.User
  alias QuantumBilling.Businesses.Membership
  alias QuantumBilling.Uploads

  # `business` and `membership` are the business being worked in and the
  # caller's place in it; `businesses` is every one they may switch to.
  # `tax_regime` and `logo_url` are that business's, read once when it is chosen.
  defstruct user: nil,
            business: nil,
            membership: nil,
            businesses: [],
            tax_regime: nil,
            logo_url: nil

  @doc "A scope for `user`, or `nil` without one."
  def for_user(%User{} = user) do
    %__MODULE__{user: user}
  end

  def for_user(nil), do: nil

  @doc "The scope with the business `membership` belongs to chosen."
  def put_membership(%__MODULE__{} = scope, %Membership{business: business} = membership) do
    %{scope | business: business, membership: membership}
  end

  @doc """
  Whether the caller owns their current business. `false` when signed out or with no business.
  """
  def owner?(%__MODULE__{membership: membership}), do: Membership.owner?(membership)
  def owner?(_scope), do: false

  @doc """
  Whether the caller is a super admin of the whole installation. `false` when signed out.
  """
  def admin?(%__MODULE__{user: %User{is_admin: true}}), do: true
  def admin?(_scope), do: false

  @doc "The scope with the business's tax regime (`\"gst\"` or `\"vat\"`) recorded."
  def put_tax_regime(%__MODULE__{} = scope, regime) when regime in ["gst", "vat"],
    do: %{scope | tax_regime: regime}

  @doc """
  The scope with the business's logo recorded, from its stored `/uploads/...`
  path (or `nil`): the URL to show it at, or `nil` when the file is missing,
  so the sidebar falls back to the initial instead of a broken image.
  """
  def put_logo(%__MODULE__{} = scope, path) when is_binary(path) or is_nil(path),
    do: %{scope | logo_url: Uploads.versioned_url(path)}

  @doc "Whether the current business charges VAT, so the India GST features are off."
  def vat?(%__MODULE__{tax_regime: "vat"}), do: true
  def vat?(_scope), do: false
end
