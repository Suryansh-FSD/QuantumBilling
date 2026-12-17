defmodule QuantumBilling.GitHub do
  @moduledoc """
  Reads the project's public GitHub data: the contributors shown on the
  Community page and the latest release shown in the Admin Panel.

  Results are cached for six hours, so a page load costs at most one round of
  requests and the anonymous rate limit is never a concern. A contributor list
  with an avatar missing is kept for five minutes only, so a slow first load
  does not leave initials on the page for hours. Avatars are downloaded here
  and returned as `data:` URIs, so the page's CSP stays `img-src 'self' data:`
  and viewers' browsers never contact GitHub.

  Bots and the accounts AI coding agents commit under are not contributors here.

  Every call fails soft: on any error the caller gets `{:error, reason}` and
  shows a fallback.
  """

  require Logger

  @repo "phravins/QuantumBilling"
  @api "https://api.github.com"
  @ttl_ms :timer.hours(6)
  @retry_ms :timer.minutes(5)
  @max_contributors 60
  @avatar_px 80
  # Larger avatars are dropped rather than inlined into the page.
  @max_avatar_bytes 40_000

  # Accounts that commit for AI coding agents. GitHub lists them as ordinary
  # users, so `"type" => "User"` alone does not leave them out. Lower case.
  @ai_accounts ~w(claude copilot copilot-swe-agent devin-ai-integration cursoragent
                  agenticsymphony-tech)

  @doc "The repository's web address."
  def repo_url, do: "https://github.com/#{@repo}"

  @doc """
  The people who contributed, most commits first, as maps with `:login`,
  `:profile_url`, `:contributions` and `:avatar` (a `data:` URI, or `nil` when
  it could not be fetched). Bots and AI agents' accounts are left out.
  """
  def contributors do
    cached(:contributors, &contributors_ttl/1, fn ->
      with {:ok, list} <- get_json("/repos/#{@repo}/contributors?per_page=#{@max_contributors}") do
        people =
          list
          |> Enum.filter(&person?/1)
          |> Enum.take(@max_contributors)
          |> Task.async_stream(&contributor/1,
            max_concurrency: 8,
            timeout: 10_000,
            on_timeout: :kill_task
          )
          |> Enum.flat_map(fn
            {:ok, person} -> [person]
            {:exit, _reason} -> []
          end)

        {:ok, people}
      end
    end)
  end

  @doc "The latest published release's tag, such as `\"v0.2.0\"`."
  def latest_release do
    cached(:latest_release, fn _tag -> @ttl_ms end, fn ->
      case get_json("/repos/#{@repo}/releases/latest") do
        {:ok, %{"tag_name" => tag}} when is_binary(tag) -> {:ok, tag}
        {:ok, _other} -> {:error, :no_release}
        error -> error
      end
    end)
  end

  defp person?(%{"login" => login, "type" => "User"}) when is_binary(login) do
    not String.ends_with?(login, "[bot]") and String.downcase(login) not in @ai_accounts
  end

  defp person?(_entry), do: false

  # Missing avatars are tried again soon rather than in six hours.
  defp contributors_ttl(people) do
    if Enum.all?(people, & &1.avatar), do: @ttl_ms, else: @retry_ms
  end

  defp contributor(%{"login" => login} = entry) do
    %{
      login: login,
      profile_url: "https://github.com/#{URI.encode(login)}",
      contributions: entry["contributions"] || 0,
      avatar: avatar(entry["avatar_url"])
    }
  end

  defp avatar(url) when is_binary(url) do
    with %URI{scheme: "https", host: "avatars.githubusercontent.com"} <- URI.parse(url),
         {:ok, %Req.Response{status: 200, body: body}} when is_binary(body) <-
           Req.get(req(), url: url, params: [s: @avatar_px]),
         true <- byte_size(body) <= @max_avatar_bytes,
         type when is_binary(type) <- image_type(body) do
      "data:#{type};base64," <> Base.encode64(body)
    else
      _ -> nil
    end
  end

  defp avatar(_url), do: nil

  # Typed from the bytes, not the Content-Type header, which GitHub sometimes
  # gets wrong (a PNG served as image/gif). Anything else is not inlined.
  defp image_type(<<0x89, "PNG", _rest::binary>>), do: "image/png"
  defp image_type(<<0xFF, 0xD8, 0xFF, _rest::binary>>), do: "image/jpeg"
  defp image_type(<<"GIF8", _rest::binary>>), do: "image/gif"
  defp image_type(<<"RIFF", _size::binary-size(4), "WEBP", _rest::binary>>), do: "image/webp"
  defp image_type(_body), do: nil

  defp get_json(path) do
    case Req.get(req(), url: @api <> path, headers: [accept: "application/vnd.github+json"]) do
      {:ok, %Req.Response{status: 200, body: body}} ->
        {:ok, body}

      {:ok, %Req.Response{status: status}} ->
        Logger.info("[GitHub] #{path} answered #{status}")
        {:error, {:status, status}}

      {:error, error} ->
        Logger.info("[GitHub] #{path} failed: #{Exception.message(error)}")
        {:error, :unreachable}
    end
  end

  defp req do
    [
      receive_timeout: 5_000,
      connect_options: [timeout: 5_000],
      retry: false,
      user_agent: "QuantumBilling"
    ]
    |> Keyword.merge(Application.get_env(:quantum_billing, :github_req_options, []))
    |> Req.new()
  end

  # Errors are not cached, so the next page load tries again. `ttl` gives a
  # value's lifetime in milliseconds. Entries hold their expiry time.
  defp cached(key, ttl, fun) do
    if Application.get_env(:quantum_billing, :github_cache, true) do
      now = System.monotonic_time(:millisecond)

      case :persistent_term.get({__MODULE__, key}, nil) do
        {expires_at, value} when now < expires_at ->
          {:ok, value}

        _stale_or_missing ->
          with {:ok, value} <- fun.() do
            :persistent_term.put({__MODULE__, key}, {now + ttl.(value), value})
            {:ok, value}
          end
      end
    else
      fun.()
    end
  end
end
