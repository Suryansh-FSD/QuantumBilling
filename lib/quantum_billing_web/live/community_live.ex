defmodule QuantumBillingWeb.CommunityLive do
  @moduledoc """
  The Community page: a wall of the people who built QuantumBilling, then
  where to talk, who stands behind the project and how to take part, each
  as a row-like card that opens in a new tab.

  Contributors come from `QuantumBilling.GitHub`, loaded after the page shows
  so a slow or unreachable GitHub never delays it. Avatars arrive as `data:`
  URIs; a contributor without one gets an initials circle. Behind the real
  faces sits a faint, purely decorative wall of empty circles, so the banner
  reads as a wall however few people there are.
  """
  use QuantumBillingWeb, :live_view

  alias QuantumBilling.GitHub

  # The Code Social server, where the project's channel lives (see README).
  @discord_url "https://discord.gg/MSTNyRSPYW"
  @osworks_url "https://osworks.in"

  # Enough empty circles to fill the banner on a wide screen; the rest clip.
  @wall_slots 220

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Community")
     |> assign(:repo_url, GitHub.repo_url())
     |> assign(:discord_url, @discord_url)
     |> assign(:osworks_url, @osworks_url)
     |> assign(:wall_slots, @wall_slots)
     |> assign_async(:contributors, fn ->
       case GitHub.contributors() do
         {:ok, people} -> {:ok, %{contributors: people}}
         {:error, reason} -> {:error, reason}
       end
     end)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      sidebar={:settings}
      active_sub={:community}
    >
      <.header>
        <span class="text-base-content/45">Other /</span> Community
      </.header>

      <div id="community-page" class="mx-auto w-full max-w-3xl px-1 pb-10 pt-2 sm:px-4">
        <%!-- The wall: real contributors in front of a faint, fading wall of circles. --%>
        <section
          id="community-wall"
          aria-label="Contributors"
          class="relative overflow-hidden rounded-box border border-base-300 bg-base-100"
        >
          <div
            aria-hidden="true"
            class="pointer-events-none absolute inset-0 flex flex-wrap content-start justify-center gap-1.5 p-2 [mask-image:linear-gradient(to_bottom,transparent,black_18%,black_82%,transparent)]"
          >
            <span
              :for={_ <- 1..@wall_slots}
              class="size-9 shrink-0 rounded-full bg-base-content/[0.045]"
            />
          </div>

          <div class="relative flex min-h-52 flex-col items-center justify-center gap-3 px-6 py-8">
            <.async_result :let={people} assign={@contributors}>
              <:loading>
                <div
                  id="contributors-loading"
                  class="flex max-w-md flex-wrap justify-center gap-2"
                  aria-busy="true"
                >
                  <span
                    :for={_ <- 1..12}
                    class="size-11 animate-pulse rounded-full bg-base-200 ring-4 ring-base-100 motion-reduce:animate-none"
                  />
                </div>
                <span class="sr-only">Loading contributors</span>
              </:loading>
              <:failed>
                <p
                  id="contributors-unavailable"
                  class="max-w-sm rounded-box bg-base-100/90 px-4 py-3 text-center text-sm text-base-content/60 shadow-sm ring-1 ring-base-300"
                >
                  GitHub could not be reached, so contributors are not shown right now.
                  <.link
                    href={"#{@repo_url}/graphs/contributors"}
                    target="_blank"
                    rel="noopener noreferrer"
                    class="underline underline-offset-2 hover:text-base-content"
                  >
                    See them on GitHub
                  </.link>
                </p>
              </:failed>

              <p
                :if={people == []}
                id="contributors-empty"
                class="rounded-box bg-base-100/90 px-4 py-3 text-sm text-base-content/60 shadow-sm ring-1 ring-base-300"
              >
                No contributors yet.
              </p>
              <ul
                :if={people != []}
                id="contributors"
                class="flex max-w-xl flex-wrap justify-center gap-2"
              >
                <li :for={person <- people}>
                  <.link
                    id={"contributor-#{person.login}"}
                    href={person.profile_url}
                    target="_blank"
                    rel="noopener noreferrer"
                    title={"#{person.login} · #{person.contributions} #{commits(person.contributions)}"}
                    aria-label={"#{person.login}, #{person.contributions} #{commits(person.contributions)}"}
                    class={[
                      "flex size-11 items-center justify-center overflow-hidden rounded-full",
                      "bg-base-200 shadow-sm ring-4 ring-base-100 transition duration-200",
                      "hover:z-10 hover:scale-110 hover:shadow-md motion-reduce:transition-none",
                      "focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content"
                    ]}
                  >
                    <img
                      :if={person.avatar}
                      src={person.avatar}
                      alt=""
                      width="44"
                      height="44"
                      class="size-full object-cover"
                    />
                    <span
                      :if={is_nil(person.avatar)}
                      class="text-xs font-semibold uppercase text-base-content/70"
                    >
                      {String.slice(person.login, 0, 2)}
                    </span>
                  </.link>
                </li>
              </ul>
              <p
                :if={people != []}
                id="contributors-count"
                class="rounded-full bg-base-100/90 px-2.5 py-0.5 text-xs text-base-content/55 ring-1 ring-base-300"
              >
                {length(people)} {if length(people) == 1, do: "person has", else: "people have"} built QuantumBilling
              </p>
            </.async_result>
          </div>
        </section>

        <.community_section
          id="community-join"
          title="Join the community"
          text="Talk to the people building QuantumBilling and hear about new releases first."
        >
          <div class="grid gap-2 sm:grid-cols-2">
            <.community_card
              id="community-discord"
              href={@discord_url}
              icon="hero-chat-bubble-left-right"
              icon_class="text-indigo-500"
              label="Join our Discord"
            />
            <.community_card
              id="community-github"
              href={@repo_url}
              icon="hero-star"
              icon_class="text-amber-500"
              label="Star us on GitHub"
            />
          </div>
        </.community_section>

        <.community_section
          id="community-osworks-section"
          title="Built by OSWORKS"
          text="QuantumBilling is a community-driven, open-source project under OSWORKS."
        >
          <.community_card id="community-osworks" href={@osworks_url} label="Visit OSWORKS">
            <:mark>
              <QuantumBillingWeb.OSWorks.mark id="community-osworks-mark" class="size-4" />
            </:mark>
          </.community_card>
        </.community_section>

        <.community_section
          id="community-involved"
          title="Get involved"
          text="Report a bug, suggest a feature or send a pull request. Everyone is welcome."
        >
          <div class="grid gap-2 sm:grid-cols-2">
            <.community_card
              id="community-contribute"
              href={@repo_url}
              icon="hero-code-bracket"
              label="Contribute on GitHub"
            />
            <.community_card
              id="community-issues"
              href={"#{@repo_url}/issues"}
              icon="hero-bug-ant"
              label="Open issues"
            />
            <.community_card
              id="community-conduct"
              href={"#{@repo_url}/blob/main/CODE_OF_CONDUCT.md"}
              icon="hero-hand-raised"
              label="Code of conduct"
            />
            <.community_card
              id="community-contributors-graph"
              href={"#{@repo_url}/graphs/contributors"}
              icon="hero-chart-bar"
              label="See every contributor"
            />
          </div>
          <.community_card
            id="community-releases"
            href={"#{@repo_url}/releases"}
            icon="hero-arrow-path-rounded-square"
            label="Read changelog"
            class="mt-2"
          />
        </.community_section>
      </div>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :text, :string, required: true
  slot :inner_block, required: true

  # A heading, a muted line under it, then its cards.
  defp community_section(assigns) do
    ~H"""
    <section id={@id} class="mt-9">
      <h2 class="text-sm font-semibold tracking-tight">{@title}</h2>
      <p class="mb-3 mt-1 text-sm text-base-content/55">{@text}</p>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, required: true
  attr :href, :string, required: true
  attr :label, :string, required: true
  attr :icon, :string, default: nil
  attr :icon_class, :string, default: "text-base-content/60"
  attr :class, :any, default: nil
  slot :mark, doc: "a custom mark in place of the icon"

  # A one-line card: mark, label, and a chevron that nudges right on hover.
  defp community_card(assigns) do
    ~H"""
    <.link
      id={@id}
      href={@href}
      target="_blank"
      rel="noopener noreferrer"
      class={[
        "group flex h-11 items-center gap-3 rounded-box border border-base-300 bg-base-100 px-3.5",
        "text-sm font-medium text-base-content/80 transition-colors duration-150",
        "hover:border-base-content/20 hover:bg-base-200/60 hover:text-base-content",
        "focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content",
        @class
      ]}
    >
      <span class="flex size-5 shrink-0 items-center justify-center">
        {render_slot(@mark)}
        <.icon :if={@mark == [] and @icon} name={@icon} class={["size-4", @icon_class]} />
      </span>
      <span class="min-w-0 flex-1 truncate">{@label}</span>
      <.icon
        name="hero-chevron-right"
        class="size-3.5 shrink-0 text-base-content/40 transition-transform duration-150 group-hover:translate-x-0.5 group-hover:text-base-content/70 motion-reduce:transition-none"
      />
      <span class="sr-only">(opens in a new tab)</span>
    </.link>
    """
  end

  defp commits(1), do: "commit"
  defp commits(_count), do: "commits"
end
