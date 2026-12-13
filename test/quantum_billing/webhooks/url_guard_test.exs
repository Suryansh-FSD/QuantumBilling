defmodule QuantumBilling.Webhooks.UrlGuardTest do
  @moduledoc """
  The address ranges outbound webhooks refuse. Tested through `public?/1`
  directly, without DNS.
  """
  use ExUnit.Case, async: false

  alias QuantumBilling.Webhooks.UrlGuard

  defmodule SmtpResolver do
    def resolve_with_dns("public.smtp.test"), do: [{93, 184, 216, 34}]
    def resolve_with_dns("mixed.smtp.test"), do: [{93, 184, 216, 34}, {10, 0, 0, 8}]
    def resolve_with_dns("private.smtp.test"), do: [{10, 0, 0, 8}]
    def resolve_with_dns("127.0.0.1"), do: [{127, 0, 0, 1}]
    def resolve_with_dns("169.254.169.254"), do: [{169, 254, 169, 254}]
    def resolve_with_dns("db"), do: [{172, 17, 0, 2}]
    def resolve_with_dns(_host), do: []
  end

  describe "public?/1" do
    test "refuses loopback" do
      refute UrlGuard.public?({127, 0, 0, 1})
      refute UrlGuard.public?({127, 255, 255, 254})
      refute UrlGuard.public?({0, 0, 0, 0, 0, 0, 0, 1})
    end

    test "refuses the link-local range every cloud metadata service lives in" do
      # The one that matters most: a request here on EC2, GCP or Azure reaches
      # the instance's own credentials endpoint.
      refute UrlGuard.public?({169, 254, 169, 254})
      refute UrlGuard.public?({169, 254, 0, 1})
    end

    test "refuses the RFC 1918 private ranges" do
      refute UrlGuard.public?({10, 0, 0, 1})
      refute UrlGuard.public?({192, 168, 1, 1})
      refute UrlGuard.public?({172, 16, 0, 1})
      refute UrlGuard.public?({172, 31, 255, 254})
    end

    test "allows the addresses either side of 172.16/12, which is easy to get wrong" do
      assert UrlGuard.public?({172, 15, 255, 255})
      assert UrlGuard.public?({172, 32, 0, 1})
    end

    test "refuses carrier-grade NAT, 0.0.0.0/8 and multicast" do
      refute UrlGuard.public?({100, 64, 0, 1})
      refute UrlGuard.public?({100, 127, 255, 254})
      refute UrlGuard.public?({0, 0, 0, 0})
      refute UrlGuard.public?({224, 0, 0, 1})
      refute UrlGuard.public?({255, 255, 255, 255})
    end

    test "allows the addresses either side of 100.64/10" do
      assert UrlGuard.public?({100, 63, 255, 255})
      assert UrlGuard.public?({100, 128, 0, 1})
    end

    test "refuses IPv6 unique-local and link-local" do
      refute UrlGuard.public?({0xFC00, 0, 0, 0, 0, 0, 0, 1})
      refute UrlGuard.public?({0xFD00, 0, 0, 0, 0, 0, 0, 1})
      refute UrlGuard.public?({0xFE80, 0, 0, 0, 0, 0, 0, 1})
    end

    test "judges an IPv4-mapped IPv6 address on what it maps to" do
      # ::ffff:127.0.0.1 — without this the whole guard is one prefix away
      # from being bypassed.
      refute UrlGuard.public?({0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 0x0001})
      # ::ffff:169.254.169.254
      refute UrlGuard.public?({0, 0, 0, 0, 0, 0xFFFF, 0xA9FE, 0xA9FE})
      # ::ffff:10.0.0.1
      refute UrlGuard.public?({0, 0, 0, 0, 0, 0xFFFF, 0x0A00, 0x0001})
      # ::ffff:93.184.216.34, a public address
      assert UrlGuard.public?({0, 0, 0, 0, 0, 0xFFFF, 0x5DB8, 0xD822})
    end

    test "allows ordinary public addresses" do
      assert UrlGuard.public?({93, 184, 216, 34})
      assert UrlGuard.public?({8, 8, 8, 8})
      assert UrlGuard.public?({0x2001, 0x4860, 0x4860, 0, 0, 0, 0, 0x8888})
    end

    test "refuses anything that is not an address" do
      refute UrlGuard.public?("127.0.0.1")
      refute UrlGuard.public?(nil)
    end
  end

  describe "check/1" do
    test "refuses a literal private address without needing DNS" do
      for url <- [
            "http://169.254.169.254/latest/meta-data/",
            "http://127.0.0.1:5432/",
            "http://10.1.2.3/hooks",
            "http://[::1]:4000/hooks"
          ] do
        assert {:error, message} = UrlGuard.check(url), "#{url} was allowed"
        assert message =~ "inside the server's own network"
      end
    end

    test "refuses names that only mean something inside a network" do
      for url <- [
            "http://localhost/hooks",
            "http://metadata.google.internal/x",
            "http://db.local/hooks",
            "http://orders.internal/hooks"
          ] do
        assert {:error, _message} = UrlGuard.check(url), "#{url} was allowed"
      end
    end

    test "refuses a scheme this server will not speak" do
      for url <- ["ftp://example.com/x", "file:///etc/passwd", "gopher://example.com/"] do
        assert {:error, message} = UrlGuard.check(url), "#{url} was allowed"
        assert message =~ "http"
      end
    end

    test "refuses what is not a URL at all" do
      assert {:error, _} = UrlGuard.check("not a url")
      assert {:error, _} = UrlGuard.check("https://")
      assert {:error, _} = UrlGuard.check("https:/hooks")
      assert {:error, _} = UrlGuard.check("")
      assert {:error, _} = UrlGuard.check(nil)
      assert {:error, _} = UrlGuard.check(42)
    end

    test "allows a name it cannot resolve" do
      # Unresolvable names pass here; the worker re-checks live DNS before connecting.
      assert :ok = UrlGuard.check("https://hooks.example.test/incoming")
    end
  end

  describe "pin/1" do
    alias QuantumBilling.FakeDNS

    test "rewrites the URL to the checked address and keeps the name for Host, SNI and TLS" do
      assert {:ok, pinned, options} = UrlGuard.pin("https://hooks.example.test:8443/in?x=1")

      assert pinned == "https://203.0.113.10:8443/in?x=1"
      assert options == [connect_options: [hostname: "hooks.example.test"]]
    end

    # The rebinding attack: the name is public when it is saved and private by
    # the time anything is sent. pin/1 resolves at send time and connects to
    # what it resolved, so there is no later lookup to win.
    test "refuses a name that now resolves inside the network" do
      FakeDNS.put("rebound.example.test", [{127, 0, 0, 1}])

      assert {:error, message} = UrlGuard.pin("https://rebound.example.test/in")
      assert message =~ "inside"
    end

    test "refuses a name with any private address among public ones" do
      FakeDNS.put("mixed.example.test", [FakeDNS.public_address(), {10, 0, 0, 7}])

      assert {:error, _} = UrlGuard.pin("https://mixed.example.test/in")
    end

    test "refuses a name that does not resolve, since there is nothing to pin" do
      FakeDNS.put("gone.example.test", [])

      assert {:error, "could not be resolved"} = UrlGuard.pin("https://gone.example.test/in")
    end

    test "brackets an IPv6 address" do
      FakeDNS.put("v6.example.test", [{0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}])

      assert {:ok, "https://[2001:db8::1]/in", _} = UrlGuard.pin("https://v6.example.test/in")
    end
  end

  describe "SMTP host checks" do
    setup do
      previous = Application.get_env(:quantum_billing, :url_guard_resolver)
      Application.put_env(:quantum_billing, :url_guard_resolver, SmtpResolver)

      on_exit(fn ->
        if is_nil(previous),
          do: Application.delete_env(:quantum_billing, :url_guard_resolver),
          else: Application.put_env(:quantum_billing, :url_guard_resolver, previous)
      end)
    end

    test "accepts and pins a public SMTP hostname" do
      assert :ok = UrlGuard.check_smtp_host("public.smtp.test")
      assert {:ok, "93.184.216.34"} = UrlGuard.pin_host("public.smtp.test")
    end

    test "rejects private IP literals and internal hostnames" do
      for host <- [
            "127.0.0.1",
            "169.254.169.254",
            "localhost",
            "metadata.google.internal",
            "db.local",
            "db"
          ] do
        assert {:error, message} = UrlGuard.check_smtp_host(host), "#{host} was allowed"
        assert message =~ "inside the server's own network", "#{host}: #{message}"
      end
    end

    test "rejects private and mixed public/private DNS answers" do
      assert {:error, message} = UrlGuard.check_smtp_host("private.smtp.test")
      assert message =~ "inside the server's own network"
      assert {:error, _message} = UrlGuard.pin_host("mixed.smtp.test")
    end

    test "rejects unresolvable hostnames" do
      assert {:error, "could not be resolved"} = UrlGuard.check_smtp_host("missing.smtp.test")
      assert {:error, "could not be resolved"} = UrlGuard.pin_host("missing.smtp.test")
    end

    test "the DNS-free SMTP check refuses blocked names and private literals only" do
      QuantumBilling.FakeDNS.put("turns-private.example.test", [{10, 0, 0, 5}])

      assert UrlGuard.check_smtp_host_name("smtp.example.com") == :ok
      assert UrlGuard.check_smtp_host_name("turns-private.example.test") == :ok
      assert UrlGuard.check_smtp_host_name("203.0.113.10") == :ok
      assert {:error, _} = UrlGuard.check_smtp_host_name("127.0.0.1")
      assert {:error, _} = UrlGuard.check_smtp_host_name("::1")
      assert {:error, _} = UrlGuard.check_smtp_host_name("localhost")
      assert {:error, _} = UrlGuard.check_smtp_host_name("db.internal")
      assert {:error, _} = UrlGuard.check_smtp_host_name("")
    end

    test "limits custom SMTP ports unless the operator opts in" do
      previous = Application.get_env(:quantum_billing, :smtp_allow_private_relay, false)

      on_exit(fn ->
        Application.put_env(:quantum_billing, :smtp_allow_private_relay, previous)
      end)

      Application.put_env(:quantum_billing, :smtp_allow_private_relay, false)

      assert UrlGuard.smtp_port_allowed?(25)
      assert UrlGuard.smtp_port_allowed?(465)
      assert UrlGuard.smtp_port_allowed?(587)
      assert UrlGuard.smtp_port_allowed?(2525)
      refute UrlGuard.smtp_port_allowed?(1025)
      refute UrlGuard.smtp_port_allowed?(5432)

      Application.put_env(:quantum_billing, :smtp_allow_private_relay, true)
      assert UrlGuard.smtp_port_allowed?(1025)
      assert UrlGuard.smtp_port_allowed?(5432)
    end
  end
end
