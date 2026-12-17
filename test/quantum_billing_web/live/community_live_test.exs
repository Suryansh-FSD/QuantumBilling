defmodule QuantumBillingWeb.CommunityLiveTest do
  @moduledoc "The Community page: contributor avatars from GitHub, stubbed here."
  use QuantumBillingWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  @png <<137, 80, 78, 71, 13, 10, 26, 10>>

  defp github(conn) do
    case conn.host do
      "api.github.com" ->
        Req.Test.json(conn, [
          %{
            "login" => "ada",
            "type" => "User",
            "contributions" => 12,
            "avatar_url" => "https://avatars.githubusercontent.com/u/1?v=4"
          },
          %{"login" => "grace", "type" => "User", "contributions" => 1, "avatar_url" => nil},
          %{"login" => "robot", "type" => "Bot", "contributions" => 40}
        ])

      "avatars.githubusercontent.com" ->
        conn
        |> Plug.Conn.put_resp_content_type("image/png", nil)
        |> Plug.Conn.send_resp(200, @png)
    end
  end

  test "shows each contributor as an avatar circle linking to their profile", %{conn: conn} do
    Req.Test.stub(QuantumBilling.GitHub, &github/1)

    {:ok, view, _html} = live(conn, ~p"/community")
    assert has_element?(view, "#settings-back")
    assert has_element?(view, ~s(#settings-link-community[aria-current="page"]))

    render_async(view, 5_000)

    assert has_element?(
             view,
             ~s(#contributor-ada[href="https://github.com/ada"] img[src^="data:image/png;base64,"])
           )

    # No avatar: an initials circle instead.
    assert has_element?(view, "#contributor-grace")
    refute has_element?(view, "#contributor-grace img")
    # Bots are left out.
    refute has_element?(view, "#contributor-robot")
    assert has_element?(view, "#community-wall #contributors")
    assert has_element?(view, "#contributors-count", "2 people")
  end

  test "leaves out the accounts AI coding agents commit under", %{conn: conn} do
    Req.Test.stub(QuantumBilling.GitHub, fn
      %{host: "api.github.com"} = conn ->
        Req.Test.json(
          conn,
          for login <- ~w(ada claude Copilot agenticsymphony-tech devin-ai-integration[bot]) do
            %{"login" => login, "type" => "User", "contributions" => 3, "avatar_url" => nil}
          end
        )
    end)

    {:ok, view, _html} = live(conn, ~p"/community")
    render_async(view, 5_000)

    assert has_element?(view, "#contributor-ada")
    refute has_element?(view, "#contributor-claude")
    refute has_element?(view, "#contributor-Copilot")
    refute has_element?(view, "#contributor-agenticsymphony-tech")
    refute has_element?(view, ~s([id="contributor-devin-ai-integration[bot]"]))
    assert has_element?(view, "#contributors-count", "1 person")
  end

  test "types an avatar by its bytes, not by GitHub's Content-Type", %{conn: conn} do
    Req.Test.stub(QuantumBilling.GitHub, fn
      %{host: "api.github.com"} = conn ->
        Req.Test.json(conn, [
          %{
            "login" => "ada",
            "type" => "User",
            "contributions" => 2,
            "avatar_url" => "https://avatars.githubusercontent.com/u/1?v=4"
          },
          %{
            "login" => "grace",
            "type" => "User",
            "contributions" => 1,
            "avatar_url" => "https://avatars.githubusercontent.com/u/2?v=4"
          }
        ])

      %{host: "avatars.githubusercontent.com", request_path: "/u/1"} = conn ->
        # A PNG labelled as a GIF, as GitHub sometimes serves it.
        conn
        |> Plug.Conn.put_resp_content_type("image/gif", nil)
        |> Plug.Conn.send_resp(200, @png)

      %{host: "avatars.githubusercontent.com"} = conn ->
        conn
        |> Plug.Conn.put_resp_content_type("image/png", nil)
        |> Plug.Conn.send_resp(200, "<html>not an image</html>")
    end)

    {:ok, view, _html} = live(conn, ~p"/community")
    render_async(view, 5_000)

    assert has_element?(view, ~s(#contributor-ada img[src^="data:image/png;base64,"]))
    # Not an image whatever the header says: the initials circle.
    refute has_element?(view, "#contributor-grace img")
  end

  test "links to the community, OSWORKS and the ways to take part", %{conn: conn} do
    Req.Test.stub(QuantumBilling.GitHub, &github/1)

    {:ok, view, _html} = live(conn, ~p"/community")
    repo = QuantumBilling.GitHub.repo_url()

    refute has_element?(view, "#community-discord")
    refute has_element?(view, ~s|a[href*="discord"]|)
    assert has_element?(view, ~s|#community-github[href="#{repo}"]|)
    assert has_element?(view, ~s|#community-osworks[href="https://osworks.in"]|)
    assert has_element?(view, ~s|#community-issues[href="#{repo}/issues"]|)
    assert has_element?(view, ~s|#community-conduct[href$="CODE_OF_CONDUCT.md"]|)
    assert has_element?(view, ~s|#community-releases[href="#{repo}/releases"]|)
  end

  test "falls back to a link when GitHub cannot be reached", %{conn: conn} do
    Req.Test.stub(QuantumBilling.GitHub, &Plug.Conn.send_resp(&1, 503, ""))

    {:ok, view, _html} = live(conn, ~p"/community")
    render_async(view, 5_000)

    assert has_element?(view, "#contributors-unavailable")
    refute has_element?(view, "#contributors")
    assert has_element?(view, "#community-contribute")
  end
end
