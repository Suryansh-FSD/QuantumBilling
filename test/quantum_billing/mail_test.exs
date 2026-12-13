defmodule QuantumBilling.MailTest do
  # Not async: one sender test sets the app relay address in application config.
  use QuantumBilling.DataCase, async: false

  import Swoosh.TestAssertions

  alias QuantumBilling.Mail
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.Organization

  describe "smtp_config/1" do
    test "falls back to the application mailer when no relay is configured" do
      assert Mail.smtp_config(%Organization{}) == []
      refute Mail.own_relay?(%Organization{})
    end

    test "falls back to the application mailer when a username has no password" do
      # gen_smtp answers `no_credentials` to every send with this config.
      config =
        Mail.smtp_config(%Organization{
          smtp_host: "smtp.example.com",
          smtp_port: 587,
          smtp_username: "postmaster",
          smtp_password: nil
        })

      assert config == []
    end

    test "uses the relay when it needs no authentication at all" do
      config =
        Mail.smtp_config(%Organization{
          smtp_host: "smtp.example.com",
          smtp_port: 587,
          smtp_username: nil,
          smtp_password: nil
        })

      assert config[:relay] == "smtp.example.com"
      assert config[:auth] == :never
    end

    test "verifies the relay's certificate and requires STARTTLS on 587" do
      config =
        Mail.smtp_config(%Organization{
          smtp_host: "smtp.example.com",
          smtp_port: 587,
          smtp_username: "postmaster",
          smtp_password: "secret"
        })

      assert config[:adapter] == Swoosh.Adapters.SMTP
      assert config[:relay] == "smtp.example.com"
      assert config[:port] == 587
      assert config[:ssl] == false
      # Required, not opportunistic: a downgrade would send the password in
      # the clear.
      assert config[:tls] == :always
      assert config[:auth] == :always
      assert config[:tls_options][:verify] == :verify_peer
      assert config[:tls_options][:server_name_indication] == ~c"smtp.example.com"
      assert config[:tls_options][:customize_hostname_check] != nil
    end

    test "connects with TLS immediately on 465" do
      config = Mail.smtp_config(%Organization{smtp_host: "smtp.example.com", smtp_port: 465})

      assert config[:ssl] == true
      assert config[:tls] == :never
      # Implicit TLS reads its options from the socket options, so the
      # verification settings have to be there too.
      assert config[:sockopts][:verify] == :verify_peer
    end

    # Both are needed for relays with a current Let's Encrypt certificate under
    # OTP 27 — see `verify_cert/3` and the comment above it in `Mail`.
    test "carries the certificate check and the TLS 1.3 allowance on 587 and 465" do
      for port <- [587, 465] do
        config = Mail.smtp_config(%Organization{smtp_host: "smtp.example.com", smtp_port: port})
        options = if port == 465, do: config[:sockopts], else: config[:tls_options]

        assert options[:verify_fun] == {&Mail.verify_cert/3, nil}
        assert options[:middlebox_comp_mode] == false
      end
    end

    test "does not authenticate when no username is configured" do
      config = Mail.smtp_config(%Organization{smtp_host: "smtp.example.com", smtp_port: 25})

      assert config[:auth] == :never
      refute Keyword.has_key?(config, :username)
    end

    test "trims a pasted host and treats blanks as unconfigured" do
      assert Mail.smtp_config(%Organization{smtp_host: "  "}) == []

      assert Mail.smtp_config(%Organization{smtp_host: " smtp.example.com "})[:relay] ==
               "smtp.example.com"
    end
  end

  describe "verify_cert/3" do
    # The shape OTP 27.2 reports for Let's Encrypt's "ISRG Root YR".
    @ca_mismatch {:bad_cert,
                  {:key_usage_mismatch,
                   {{:Extension, {2, 5, 29, 15}, true, [:keyCertSign, :cRLSign]},
                    {:Extension, {2, 5, 29, 37}, false, [{1, 3, 6, 1, 5, 5, 7, 3, 1}]}}}}

    test "excuses a CA certificate whose key usage OTP misreads" do
      assert Mail.verify_cert(:cert, @ca_mismatch, :state) == {:valid, :state}
    end

    test "does not excuse the same mismatch on a certificate that cannot sign others" do
      leaf =
        {:bad_cert,
         {:key_usage_mismatch,
          {{:Extension, {2, 5, 29, 15}, true, [:digitalSignature]},
           {:Extension, {2, 5, 29, 37}, false, [{1, 3, 6, 1, 5, 5, 7, 3, 2}]}}}}

      assert {:fail, ^leaf} = Mail.verify_cert(:cert, leaf, :state)
    end

    test "still fails everything else" do
      for reason <- [:hostname_check_failed, :unknown_ca, :cert_expired, :selfsigned_peer] do
        assert {:fail, {:bad_cert, ^reason}} =
                 Mail.verify_cert(:cert, {:bad_cert, reason}, :state)
      end
    end

    test "passes valid certificates and leaves unknown extensions to OTP" do
      assert Mail.verify_cert(:cert, :valid, :state) == {:valid, :state}
      assert Mail.verify_cert(:cert, :valid_peer, :state) == {:valid, :state}
      assert Mail.verify_cert(:cert, {:extension, :ext}, :state) == {:unknown, :state}
    end
  end

  describe "sender/2" do
    @relay %{smtp_host: "smtp.acme.test", smtp_username: "mailer@acme.test", smtp_password: "pw"}

    test "with the business's relay, its Sender Email wins" do
      organization =
        struct(
          Organization,
          Map.merge(@relay, %{
            smtp_from_email: "billing@acme.test",
            smtp_from_name: "Books",
            email: "hello@acme.test"
          })
        )

      assert {"Books", "billing@acme.test"} = Mail.sender(organization, nil)
    end

    test "with the business's relay and no Sender Email, the SMTP username sends" do
      organization = struct(Organization, Map.put(@relay, :email, "hello@acme.test"))

      assert {_name, "mailer@acme.test"} = Mail.sender(organization, nil)
    end

    test "a username that is not an address falls back to the business email" do
      organization =
        struct(
          Organization,
          %{@relay | smtp_username: "apikey"} |> Map.put(:email, "hello@acme.test")
        )

      assert {_name, "hello@acme.test"} = Mail.sender(organization, nil)
    end

    test "through the app relay, the app's own address sends, not the business's" do
      Application.put_env(:quantum_billing, :mailer_from_email, "app@relay.test")
      on_exit(fn -> Application.delete_env(:quantum_billing, :mailer_from_email) end)

      organization = %Organization{
        smtp_from_email: "billing@acme.test",
        email: "hello@acme.test",
        company_name: "Acme"
      }

      assert {"Acme", "app@relay.test"} = Mail.sender(organization, nil)
    end

    test "with no app address configured, the business email is used" do
      assert {"Acme", "hello@acme.test"} =
               Mail.sender(%Organization{email: "hello@acme.test", company_name: "Acme"}, nil)
    end

    test "falls back to the invoice's company name before the application's own" do
      assert {"Acme Exports", _} = Mail.sender(%Organization{}, "Acme Exports")
      assert {"QuantumBilling", _} = Mail.sender(%Organization{}, nil)
    end
  end

  describe "reply_to/2" do
    test "points replies at the business when mail goes out from another address" do
      email = Swoosh.Email.new() |> Swoosh.Email.from({"Acme", "mailer@acme.test"})

      assert %{reply_to: {"", "hello@acme.test"}} =
               Mail.reply_to(email, %Organization{email: "hello@acme.test"})
    end

    test "adds nothing when From is already the business email" do
      email = Swoosh.Email.new() |> Swoosh.Email.from({"Acme", "Hello@Acme.test"})

      assert %{reply_to: nil} = Mail.reply_to(email, %Organization{email: "hello@acme.test"})
      assert %{reply_to: nil} = Mail.reply_to(email, %Organization{})
    end
  end

  describe "error_message/1 for a refused sender" do
    test "says to change Sender Email" do
      message =
        Mail.error_message(
          {:permanent_failure, "smtp.acme.test",
           "550 Sender verify failed for billing@acme.test\r\n"}
        )

      assert message =~ "doesn't accept the sender address"
      assert message =~ "Sender Email"
      assert message =~ "550 Sender verify failed"
    end

    test "other rejections keep the generic message" do
      assert Mail.error_message({:permanent_failure, "smtp.acme.test", "552 Message too large"}) ==
               "The relay rejected the message: 552 Message too large"
    end
  end

  describe "deliver/2" do
    test "sends through the application mailer when no relay is configured" do
      email =
        Swoosh.Email.new()
        |> Swoosh.Email.to("someone@example.com")
        |> Swoosh.Email.from({"QuantumBilling", "billing@example.com"})
        |> Swoosh.Email.subject("Hello")
        |> Swoosh.Email.text_body("Hi")

      assert {:ok, _metadata} = Mail.deliver(email, %Organization{})
      assert_email_sent(subject: "Hello")
    end

    test "a relay that becomes private is refused instead of falling back to the app mailer" do
      previous = Application.get_env(:quantum_billing, :url_guard_resolver)
      Application.put_env(:quantum_billing, :url_guard_resolver, QuantumBilling.FakeDNS)

      on_exit(fn ->
        if is_nil(previous),
          do: Application.delete_env(:quantum_billing, :url_guard_resolver),
          else: Application.put_env(:quantum_billing, :url_guard_resolver, previous)
      end)

      QuantumBilling.FakeDNS.put("relay-rebound.example.test", [{203, 0, 113, 10}])

      {:ok, organization} =
        Settings.update_section(
          Settings.get_organization(),
          %{"smtp_host" => "relay-rebound.example.test", "smtp_port" => "587"},
          :smtp
        )

      QuantumBilling.FakeDNS.put("relay-rebound.example.test", [{10, 0, 0, 5}])
      email = Swoosh.Email.new() |> Swoosh.Email.to("someone@example.com")

      assert {:error, message} = Mail.deliver(email, organization)
      assert message =~ "SMTP host or port is not allowed"
      refute_email_sent()
    end

    test "a previously saved non-SMTP port is refused at send time" do
      organization = %Organization{smtp_host: "smtp.example.test", smtp_port: 5432}
      email = Swoosh.Email.new() |> Swoosh.Email.to("someone@example.com")

      assert {:error, message} = Mail.deliver(email, organization)
      assert message =~ "SMTP host or port is not allowed"
      refute_email_sent()
    end

    # Prod without SMTP_HOST uses this adapter (config/runtime.exs).
    test "a server with no relay fails the send with a message, not a crash" do
      email =
        Swoosh.Email.new()
        |> Swoosh.Email.to("someone@example.com")
        |> Swoosh.Email.from({"QuantumBilling", "billing@example.com"})
        |> Swoosh.Email.subject("Hello")

      assert {:error, :no_relay} =
               QuantumBilling.Mailer.deliver(email, adapter: QuantumBilling.Mailer.NoRelay)

      assert Mail.error_message(:no_relay) =~ "No mail relay is configured"
      assert Mail.error_message(:no_relay) =~ "Settings > SMTP"
    end
  end

  describe "send_test/1" do
    test "records the attempt in the delivery ledger" do
      assert {:ok, _metadata} = Mail.send_test("owner@example.com")

      assert [delivery] = Mail.list_recent_deliveries()
      assert delivery.to_email == "owner@example.com"
      assert delivery.kind == "test"
      assert delivery.status == "sent"
      assert delivery.attempts == 1
      assert delivery.delivered_at
    end
  end

  describe "the delivery ledger" do
    test "a failed attempt stays queued while Oban still intends to retry" do
      {:ok, delivery} =
        Mail.record_queued(%{to_email: "client@example.com", kind: "invoice", subject: "INV-1"})

      assert delivery.status == "queued"

      {:ok, delivery} = Mail.mark_failed(delivery, "relay refused", false)

      assert delivery.status == "queued"
      assert delivery.attempts == 1
      assert delivery.last_error == "relay refused"

      {:ok, delivery} = Mail.mark_failed(delivery, "relay refused again", true)

      assert delivery.status == "failed"
      assert delivery.attempts == 2
    end

    test "rejects a recipient that is not an address" do
      assert {:error, changeset} = Mail.record_queued(%{to_email: "not-an-address"})
      assert %{to_email: [_ | _]} = errors_on(changeset)
    end

    test "a delivery can be removed from the log" do
      {:ok, delivery} = Mail.record_queued(%{to_email: "gone@example.com"})
      Mail.subscribe()

      assert {:ok, _} = Mail.delete_delivery(delivery.id)
      assert Mail.get_delivery(delivery.id) == nil

      # Pinned: other async tests broadcast on the same topic.
      id = delivery.id
      assert_receive {:email_delivery_changed, %{id: ^id}}

      assert Mail.delete_delivery(delivery.id) == {:error, :not_found}
    end

    test "announces changes on the mail topic" do
      Mail.subscribe()

      {:ok, delivery} = Mail.record_queued(%{to_email: "watch@example.com"})

      # Pinned: other async tests broadcast on the same topic.
      id = delivery.id
      assert_receive {:email_delivery_changed, %{id: ^id}}
    end
  end

  describe "error_message/1" do
    test "explains the failures a person has to fix" do
      assert Mail.error_message(:auth_failed) =~ "username or password"

      assert Mail.error_message({:network_failure, ~c"smtp.example.com", {:error, :nxdomain}}) =~
               "could not be resolved"

      assert Mail.error_message({:missing_requirement, ~c"smtp.example.com", :tls}) =~ "STARTTLS"

      assert Mail.error_message(
               {:network_failure, ~c"smtp.example.com",
                {:error, {:tls_alert, {:handshake_failure, ~c"bad certificate"}}}}
             ) =~ "certificate"
    end
  end

  describe "organisation credentials" do
    test "the SMTP password is encrypted in the database" do
      {:ok, _organization} =
        Settings.update_section(
          Settings.get_organization(),
          %{"smtp_host" => "smtp.example.com", "smtp_password" => "plaintext-would-be-bad"},
          :smtp
        )

      # Read around Ecto, as a database dump or a replica would.
      %{rows: [[stored]]} =
        Repo.query!("SELECT smtp_password FROM biz_1.organization_settings LIMIT 1", [])

      assert is_binary(stored)
      refute stored =~ "plaintext-would-be-bad"

      # And still usable through the schema, which is the point of encrypting
      # rather than hashing.
      assert Settings.get_organization().smtp_password == "plaintext-would-be-bad"
    end
  end
end
