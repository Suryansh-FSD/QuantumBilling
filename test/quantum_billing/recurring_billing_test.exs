defmodule QuantumBilling.RecurringBillingTest do
  use QuantumBilling.DataCase, async: true

  alias QuantumBilling.Audit
  alias QuantumBilling.Clients
  alias QuantumBilling.EInvoice
  alias QuantumBilling.Invoices
  alias QuantumBilling.Mail
  alias QuantumBilling.Notifications
  alias QuantumBilling.Recurring
  alias QuantumBilling.Recurring.RecurringProfile
  alias QuantumBilling.Settings
  alias QuantumBilling.Workers.RecurringInvoiceWorker

  defp client_fixture(attrs \\ %{}) do
    {:ok, client} =
      Clients.create_client(
        Map.merge(
          %{
            client_type: "Registered Business",
            name: "Acme Corp",
            gstin: "27AAACA1234A1Z5",
            phone: "9876543210",
            email: "billing@acme.test",
            billing_line1: "Main St",
            billing_city: "Mumbai",
            billing_state: "Maharashtra (27)",
            billing_pin: "400001"
          },
          attrs
        )
      )

    client
  end

  defp profile_fixture(client, attrs \\ %{}) do
    {:ok, profile} =
      Recurring.create_profile(
        Map.merge(
          %{
            title: "Monthly Retainer",
            frequency: "Monthly",
            next_run_date: QuantumBilling.Compliance.local_date(),
            client_id: client.id,
            auto_send_email: false
          },
          attrs
        )
      )

    profile
  end

  defp catch_up_notifications do
    Enum.filter(Notifications.recent(), &(&1.title =~ "missed cycles"))
  end

  describe "advance_date/2" do
    test "steps by calendar months, not by 30 days" do
      assert Recurring.advance_date(~D[2026-01-31], "Monthly") == ~D[2026-02-28]
      assert Recurring.advance_date(~D[2026-02-28], "Monthly") == ~D[2026-03-28]
      assert Recurring.advance_date(~D[2026-01-15], "Quarterly") == ~D[2026-04-15]
      assert Recurring.advance_date(~D[2026-01-15], "Annually") == ~D[2027-01-15]
    end

    test "lands on the last day of a shorter month" do
      assert Recurring.advance_date(~D[2026-08-31], "Monthly") == ~D[2026-09-30]
      assert Recurring.advance_date(~D[2024-01-31], "Monthly") == ~D[2024-02-29]
    end

    test "a year of monthly billing issues twelve invoices, not thirteen" do
      dates =
        Enum.reduce(1..12, {~D[2026-01-01], []}, fn _step, {date, acc} ->
          next = Recurring.advance_date(date, "Monthly")
          {next, [next | acc]}
        end)
        |> elem(1)

      assert length(Enum.uniq(dates)) == 12
      assert List.first(dates) == ~D[2027-01-01]
    end
  end

  describe "process_profile/2" do
    test "issues the invoice and moves the schedule in one step" do
      client = client_fixture()
      profile = profile_fixture(client)
      today = QuantumBilling.Compliance.local_date()

      assert {:ok, invoice} = Recurring.process_profile(profile, today)

      assert invoice.client_name == "Acme Corp"
      assert invoice.client_email == "billing@acme.test"
      assert invoice.remarks =~ "Monthly Retainer"
      assert invoice.invoice_date == today

      assert Recurring.get_profile!(profile.id).next_run_date ==
               Recurring.advance_date(today, "Monthly")
    end

    test "copies the city and PIN code needed for the buyer's e-invoice" do
      {:ok, _} =
        Settings.update_section(
          Settings.ensure_organization(),
          %{
            "company_name" => "Example Seller",
            "address" => "10 Example Road",
            "city" => "Mumbai",
            "pincode" => "400002",
            "gstin" => "27AABCA1234A1Z5",
            "state" => "Maharashtra (27)"
          },
          :general
        )

      client = client_fixture()
      profile = profile_fixture(client)

      assert {:ok, invoice} = Recurring.process_profile(profile)
      assert {:ok, xml} = EInvoice.xml_for(invoice)
      assert {:ok, {"Invoice", _, sections}} = Saxy.SimpleForm.parse_string(xml)
      assert {"BuyerDtls", _, buyer_details} = List.keyfind(sections, "BuyerDtls", 0)
      assert {"Loc", _, ["Mumbai"]} = List.keyfind(buyer_details, "Loc", 0)
      assert {"Pin", _, ["400001"]} = List.keyfind(buyer_details, "Pin", 0)
    end

    test "a new month-end profile starts on the last day of the selected month" do
      profile =
        profile_fixture(client_fixture(), %{next_run_date: ~D[2026-02-10], month_end: true})

      assert profile.billing_day == 31
      assert profile.next_run_date == ~D[2026-02-28]
      assert {:ok, _} = Recurring.process_profile(profile, ~D[2026-02-28])
      assert Recurring.get_profile!(profile.id).next_run_date == ~D[2026-03-31]
    end

    test "catches up overdue cycles once, using their scheduled dates" do
      profile = profile_fixture(client_fixture(), %{next_run_date: ~D[2026-01-31]})

      assert {:ok, %{invoice_date: ~D[2026-03-31]}} =
               Recurring.process_profile(profile, ~D[2026-04-01])

      assert Recurring.get_profile!(profile.id).next_run_date == ~D[2026-04-30]
      assert {:skip, :not_due} = Recurring.process_profile(profile, ~D[2026-04-01])

      periods = %{
        ~D[2026-01-31] => "Period: 31 Jan 2026 to 27 Feb 2026",
        ~D[2026-02-28] => "Period: 28 Feb 2026 to 30 Mar 2026",
        ~D[2026-03-31] => "Period: 31 Mar 2026 to 29 Apr 2026"
      }

      invoices = Invoices.list_invoices()

      assert Enum.sort(Enum.map(invoices, & &1.invoice_date), Date) ==
               Enum.sort(Map.keys(periods), Date)

      for row <- invoices do
        invoice = Invoices.get_invoice!(row.id)
        assert invoice.remarks =~ Map.fetch!(periods, invoice.invoice_date)
      end

      assert [warning] = catch_up_notifications()
      assert warning.severity == "warning"
      assert warning.title == "3 missed cycles billed for Monthly Retainer"
      assert warning.body =~ "31 Jan 2026 to 31 Mar 2026"
    end

    test "a run that bills one cycle posts no catch-up notice" do
      profile = profile_fixture(client_fixture(), %{next_run_date: ~D[2026-01-31]})

      assert {:ok, invoice} = Recurring.process_profile(profile, ~D[2026-01-31])
      assert Invoices.get_invoice!(invoice.id).remarks =~ "Period: 31 Jan 2026 to 27 Feb 2026"
      assert catch_up_notifications() == []
    end

    test "reactivating a paused profile skips the cycles missed while paused" do
      profile = profile_fixture(client_fixture(), %{next_run_date: ~D[2026-01-15]})
      assert {:ok, paused} = Recurring.update_profile(profile, %{status: "Paused"})
      assert Recurring.process_due_profiles(~D[2026-03-20]) == []

      assert {:ok, %{next_run_date: ~D[2026-04-15], billing_day: 15}} =
               Recurring.update_profile(paused, %{status: "Active"}, ~D[2026-03-20])

      assert Recurring.process_due_profiles(~D[2026-03-20]) == []
      assert Invoices.list_invoices() == []

      assert [resumed] =
               Enum.filter(Audit.list_audit_logs(), &(&1.action == "recurring_profile_resumed"))

      assert inspect(resumed.details) =~ "2026-04-15"
    end

    test "reactivating on a billing day bills that day's cycle" do
      profile = profile_fixture(client_fixture(), %{next_run_date: ~D[2026-01-15]})
      assert {:ok, paused} = Recurring.update_profile(profile, %{status: "Paused"})

      assert {:ok, %{next_run_date: ~D[2026-03-15]} = resumed} =
               Recurring.update_profile(paused, %{status: "Active"}, ~D[2026-03-15])

      assert {:ok, %{invoice_date: ~D[2026-03-15]}} =
               Recurring.process_profile(resumed, ~D[2026-03-15])

      assert [_one] = Invoices.list_invoices()
    end

    test "reactivating a month-end profile stays on month-end" do
      profile = profile_fixture(client_fixture(), %{next_run_date: ~D[2026-01-31]})
      assert {:ok, paused} = Recurring.update_profile(profile, %{status: "Paused"})

      assert {:ok, %{next_run_date: ~D[2026-04-30], billing_day: 31}} =
               Recurring.update_profile(paused, %{status: "Active"}, ~D[2026-04-05])
    end

    test "reactivating leaves a future date, and a date saved with it, alone" do
      client = client_fixture()
      future = profile_fixture(client, %{next_run_date: ~D[2026-05-15]})
      assert {:ok, paused} = Recurring.update_profile(future, %{status: "Paused"})

      assert {:ok, %{next_run_date: ~D[2026-05-15]}} =
               Recurring.update_profile(paused, %{status: "Active"}, ~D[2026-03-20])

      overdue = profile_fixture(client, %{next_run_date: ~D[2026-01-15]})
      assert {:ok, paused} = Recurring.update_profile(overdue, %{status: "Paused"})

      assert {:ok, %{next_run_date: ~D[2026-02-10]}} =
               Recurring.update_profile(
                 paused,
                 %{status: "Active", next_run_date: ~D[2026-02-10]},
                 ~D[2026-03-20]
               )
    end

    test "Change date after reactivating bills the skipped cycles after all" do
      profile = profile_fixture(client_fixture(), %{next_run_date: ~D[2026-01-15]})
      assert {:ok, paused} = Recurring.update_profile(profile, %{status: "Paused"})

      assert {:ok, resumed} =
               Recurring.update_profile(paused, %{status: "Active"}, ~D[2026-03-20])

      assert {:ok, back} = Recurring.reschedule(resumed, "2026-01-15")

      assert {:ok, _invoice} = Recurring.process_profile(back, ~D[2026-03-20])
      assert length(Invoices.list_invoices()) == 3
      assert Recurring.get_profile!(profile.id).next_run_date == ~D[2026-04-15]
    end

    test "downtime while active still bills every missed cycle" do
      profile = profile_fixture(client_fixture(), %{next_run_date: ~D[2026-01-15]})
      assert {:ok, _invoice} = Recurring.process_profile(profile, ~D[2026-03-20])
      assert length(Invoices.list_invoices()) == 3
    end

    test "rescheduling with month-end bills on the last day from the chosen month" do
      profile = profile_fixture(client_fixture(), %{next_run_date: ~D[2026-01-15]})

      assert {:ok, %RecurringProfile{next_run_date: ~D[2026-02-28], billing_day: 31} = moved} =
               Recurring.reschedule(profile, "2026-02-10", month_end: true)

      assert {:ok, _invoice} = Recurring.process_profile(moved, ~D[2026-02-28])
      assert Recurring.get_profile!(profile.id).next_run_date == ~D[2026-03-31]
    end

    test "skips a profile whose schedule has already moved on" do
      client = client_fixture()

      profile =
        profile_fixture(client, %{
          next_run_date: Date.add(QuantumBilling.Compliance.local_date(), 5)
        })

      assert {:skip, :not_due} = Recurring.process_profile(profile)
    end

    test "restores the intended day after shorter months and years" do
      client = client_fixture()

      schedules = [
        {"Monthly", [~D[2026-01-31], ~D[2026-02-28], ~D[2026-03-31]]},
        {"Monthly", [~D[2028-01-31], ~D[2028-02-29], ~D[2028-03-31]]},
        {"Monthly", [~D[2026-01-30], ~D[2026-02-28], ~D[2026-03-30]]},
        {"Quarterly", [~D[2026-08-31], ~D[2026-11-30], ~D[2027-02-28], ~D[2027-05-31]]},
        {"Annually",
         [~D[2024-02-29], ~D[2025-02-28], ~D[2026-02-28], ~D[2027-02-28], ~D[2028-02-29]]}
      ]

      for {frequency, [start | _] = dates} <- schedules do
        profile = profile_fixture(client, %{frequency: frequency, next_run_date: start})

        for [run_date, next_date] <- Enum.chunk_every(dates, 2, 1, :discard) do
          assert %RecurringProfile{next_run_date: ^run_date} =
                   current = Recurring.get_profile!(profile.id)

          assert {:ok, _invoice} = Recurring.process_profile(current, run_date)

          assert %RecurringProfile{next_run_date: ^next_date, billing_day: day} =
                   Recurring.get_profile!(profile.id)

          assert day == start.day
        end
      end
    end

    test "retains the billing day through other edits and resets it on reschedule" do
      profile = profile_fixture(client_fixture(), %{next_run_date: ~D[2026-01-31]})
      assert {:ok, _invoice} = Recurring.process_profile(profile, ~D[2026-01-31])
      clamped = Recurring.get_profile!(profile.id)

      assert {:ok, %RecurringProfile{billing_day: 31} = renamed} =
               Recurring.update_profile(clamped, %{title: "New title"})

      assert {:ok, %RecurringProfile{billing_day: 31} = paused} =
               Recurring.update_profile(renamed, %{status: "Paused"})

      assert {:ok, %RecurringProfile{billing_day: 31} = resumed} =
               Recurring.update_profile(paused, %{status: "Active"})

      assert {:ok, %RecurringProfile{billing_day: 27} = rescheduled} =
               Recurring.update_profile(resumed, %{next_run_date: ~D[2026-02-27]})

      assert {:ok, _invoice} = Recurring.process_profile(rescheduled, ~D[2026-02-27])
      assert Recurring.get_profile!(profile.id).next_run_date == ~D[2026-03-27]
    end

    test "rescheduling to the same clamped date moves the billing day to it" do
      profile = profile_fixture(client_fixture(), %{next_run_date: ~D[2026-01-31]})
      assert {:ok, _invoice} = Recurring.process_profile(profile, ~D[2026-01-31])
      clamped = Recurring.get_profile!(profile.id)
      assert %RecurringProfile{next_run_date: ~D[2026-02-28], billing_day: 31} = clamped

      assert {:ok, %RecurringProfile{next_run_date: ~D[2026-02-28], billing_day: 28} = moved} =
               Recurring.reschedule(clamped, "2026-02-28")

      assert {:ok, _invoice} = Recurring.process_profile(moved, ~D[2026-02-28])
      assert Recurring.get_profile!(profile.id).next_run_date == ~D[2026-03-28]
    end

    test "rescheduling refuses a missing date and changes nothing" do
      profile = profile_fixture(client_fixture(), %{next_run_date: ~D[2026-01-31]})

      assert {:error, %Ecto.Changeset{}} = Recurring.reschedule(profile, "")

      assert %RecurringProfile{next_run_date: ~D[2026-01-31], billing_day: 31} =
               Recurring.get_profile!(profile.id)
    end

    test "a stale run cannot repeat a completed catch-up" do
      profile = profile_fixture(client_fixture(), %{next_run_date: ~D[2026-01-31]})
      today = ~D[2026-04-01]

      assert {:ok, _invoice} = Recurring.process_profile(profile, today)
      assert {:skip, :not_due} = Recurring.process_profile(profile, today)
      assert length(Invoices.list_invoices()) == 3
      assert Recurring.get_profile!(profile.id).next_run_date == ~D[2026-04-30]
    end

    test "skips a paused profile" do
      client = client_fixture()
      profile = profile_fixture(client, %{status: "Paused"})

      assert {:skip, :not_active} = Recurring.process_profile(profile)
    end

    test "queues the invoice email instead of sending it inline" do
      client = client_fixture()
      profile = profile_fixture(client, %{auto_send_email: true})

      assert {:ok, invoice} = Recurring.process_profile(profile)

      assert [delivery] = Mail.list_recent_deliveries()
      assert delivery.invoice_id == invoice.id
      assert delivery.to_email == "billing@acme.test"
    end

    test "bills the stored line items when there are any" do
      client = client_fixture()

      items =
        Jason.encode!([
          %{
            "description" => "Support hours",
            "hsn_sac" => "998313",
            "quantity" => 4,
            "unit" => "Hrs",
            "rate" => 2_500,
            "tax_rate" => 18,
            "position" => 1
          }
        ])

      profile = profile_fixture(client, %{items_json: items})

      assert {:ok, invoice} = Recurring.process_profile(profile)

      invoice = Repo.preload(invoice, :items)
      assert [item] = invoice.items
      assert item.description == "Support hours"
      # Stored rates are rupees, read through the same cast as the form: 4 × ₹2,500.
      assert item.amount == 1_000_000
    end

    test "tracks consecutive failure, timestamp, and failure reason on billing error" do
      client = client_fixture()
      invalid_items = Jason.encode!([%{"description" => "", "quantity" => 0, "rate" => 100}])
      profile = profile_fixture(client, %{items_json: invalid_items})

      assert {:error, _reason} = Recurring.process_profile(profile)

      reloaded = Recurring.get_profile!(profile.id)
      assert reloaded.consecutive_failures == 1
      assert %DateTime{} = reloaded.last_failed_at

      assert reloaded.last_failure_reason =~ "description" or
               reloaded.last_failure_reason =~ "blank"

      assert reloaded.status == "Active"
    end

    test "trips circuit breaker and auto-pauses profile after 3 consecutive failures" do
      client = client_fixture()
      invalid_items = Jason.encode!([%{"description" => "", "quantity" => 0, "rate" => 100}])
      day1 = QuantumBilling.Compliance.local_date()
      profile = profile_fixture(client, %{items_json: invalid_items, next_run_date: day1})

      assert {:error, _} = Recurring.process_profile(profile, day1)
      assert Recurring.get_profile!(profile.id).consecutive_failures == 1
      assert Recurring.get_profile!(profile.id).status == "Active"

      assert {:error, _} = Recurring.process_profile(profile, Date.add(day1, 1))
      assert Recurring.get_profile!(profile.id).consecutive_failures == 2
      assert Recurring.get_profile!(profile.id).status == "Active"

      assert {:error, _} = Recurring.process_profile(profile, Date.add(day1, 2))
      paused_profile = Recurring.get_profile!(profile.id)
      assert paused_profile.consecutive_failures == 3
      assert paused_profile.status == "Paused"

      # Paused profile is excluded from due_profiles sweeps
      assert Recurring.due_profiles() == []

      # Direct processing returns {:skip, :not_active}
      assert {:skip, :not_active} = Recurring.process_profile(paused_profile)
    end

    test "multiple attempts on the same day count at most one failure" do
      client = client_fixture()
      invalid_items = Jason.encode!([%{"description" => "", "quantity" => 0, "rate" => 100}])
      day1 = QuantumBilling.Compliance.local_date()
      profile = profile_fixture(client, %{items_json: invalid_items, next_run_date: day1})

      assert {:error, _} = Recurring.process_profile(profile, day1)
      assert {:error, _} = Recurring.process_profile(profile, day1)
      assert {:error, _} = Recurring.process_profile(profile, day1)

      reloaded = Recurring.get_profile!(profile.id)
      assert reloaded.consecutive_failures == 1
      assert reloaded.status == "Active"
    end

    test "dispatches in-app warning notification on failure and error notification on circuit breaker" do
      client = client_fixture()
      invalid_items = Jason.encode!([%{"description" => "", "quantity" => 0, "rate" => 100}])
      day1 = QuantumBilling.Compliance.local_date()
      profile = profile_fixture(client, %{items_json: invalid_items, next_run_date: day1})

      assert {:error, _} = Recurring.process_profile(profile, day1)
      %{notifications: [n1 | _]} = QuantumBilling.Notifications.feed()
      assert n1.severity == "warning"
      assert n1.title =~ "Recurring Billing Failed"

      assert {:error, _} = Recurring.process_profile(profile, Date.add(day1, 1))
      assert {:error, _} = Recurring.process_profile(profile, Date.add(day1, 2))

      %{notifications: notifications} = QuantumBilling.Notifications.feed()

      assert Enum.any?(notifications, fn n ->
               n.severity == "error" and n.title =~ "Recurring Billing Paused"
             end)
    end

    test "second circuit breaker pause after resume dispatches a new error notification" do
      client = client_fixture()
      invalid_items = Jason.encode!([%{"description" => "", "quantity" => 0, "rate" => 100}])
      day1 = QuantumBilling.Compliance.local_date()
      profile = profile_fixture(client, %{items_json: invalid_items, next_run_date: day1})

      for offset <- 0..2 do
        assert {:error, _} = Recurring.process_profile(profile, Date.add(day1, offset))
      end

      assert {:ok, resumed} =
               Recurring.update_profile(Recurring.get_profile!(profile.id), %{status: "Active"})

      for offset <- 3..5 do
        assert {:error, _} = Recurring.process_profile(resumed, Date.add(day1, offset))
      end

      %{notifications: notifications} = QuantumBilling.Notifications.feed()

      pause_notifications =
        Enum.filter(notifications, fn n ->
          n.severity == "error" and n.title =~ "Recurring Billing Paused"
        end)

      assert length(pause_notifications) == 2
    end

    test "successful billing resets consecutive_failures and last_failure_reason" do
      client = client_fixture()

      profile =
        profile_fixture(client)
        |> Ecto.Changeset.change(consecutive_failures: 2, last_failure_reason: "Previous failure")
        |> Repo.update!()

      assert {:ok, _invoice} = Recurring.process_profile(profile)

      updated = Recurring.get_profile!(profile.id)
      assert updated.consecutive_failures == 0
      assert updated.last_failure_reason == nil
    end

    test "manually activating a paused profile resets failures and re-arms circuit breaker" do
      client = client_fixture()

      profile =
        profile_fixture(client, %{status: "Paused"})
        |> Ecto.Changeset.change(consecutive_failures: 3, last_failure_reason: "Error")
        |> Repo.update!()

      assert {:ok, updated} = Recurring.update_profile(profile, %{status: "Active"})
      assert updated.status == "Active"
      assert updated.consecutive_failures == 0
      assert updated.last_failure_reason == nil
    end

    test "reactivating a profile the circuit breaker paused bills the cycle that failed" do
      invalid_items = Jason.encode!([%{"description" => "", "quantity" => 0, "rate" => 100}])

      fixed_items =
        Jason.encode!([%{"description" => "Retainer", "quantity" => 1, "rate" => 100}])

      profile =
        profile_fixture(client_fixture(), %{
          items_json: invalid_items,
          next_run_date: ~D[2026-12-01]
        })

      for day <- [~D[2026-12-01], ~D[2026-12-02], ~D[2026-12-03]] do
        assert {:error, _} = Recurring.process_profile(Recurring.get_profile!(profile.id), day)
      end

      paused = Recurring.get_profile!(profile.id)
      assert RecurringProfile.auto_paused?(paused)

      {:ok, fixed} = Recurring.update_profile(paused, %{items_json: fixed_items}, ~D[2026-12-05])

      assert {:ok, %{status: "Active", consecutive_failures: 0, next_run_date: ~D[2026-12-01]}} =
               Recurring.update_profile(fixed, %{status: "Active"}, ~D[2026-12-05])

      assert [{:ok, _}] = Recurring.process_due_profiles(~D[2026-12-05])
      assert [%{invoice_date: ~D[2026-12-01]}] = Invoices.list_invoices()
      assert Recurring.get_profile!(profile.id).next_run_date == ~D[2027-01-01]
    end

    test "Change date before reactivating a circuit-broken profile keeps the new date" do
      profile =
        profile_fixture(client_fixture(), %{status: "Paused", next_run_date: ~D[2026-12-01]})
        |> Ecto.Changeset.change(consecutive_failures: 3, last_failure_reason: "Error")
        |> Repo.update!()

      {:ok, moved} = Recurring.reschedule(profile, ~D[2027-01-01])

      assert {:ok, %{status: "Active", next_run_date: ~D[2027-01-01]}} =
               Recurring.update_profile(moved, %{status: "Active"}, ~D[2026-12-05])

      assert Recurring.process_due_profiles(~D[2026-12-05]) == []
    end

    test "a failure counts toward the day it happened where the business is" do
      {:ok, _org} =
        Settings.update_section(
          Settings.get_organization(),
          %{"company_name" => "Dune Trading", "timezone" => "Asia/Dubai"},
          :general
        )

      # 19:30 UTC on 1 December is 23:30 in Dubai, but already 2 December in India.
      profile = %RecurringProfile{last_failed_at: ~U[2026-12-01 19:30:00Z]}

      assert RecurringProfile.failed_on?(profile, ~D[2026-12-01])
      refute RecurringProfile.failed_on?(profile, ~D[2026-12-02])
      refute RecurringProfile.failed_on?(%RecurringProfile{}, ~D[2026-12-01])
    end
  end

  describe "enqueue_due_profiles/1" do
    test "queues one job per due profile and skips the rest" do
      client = client_fixture()
      profile_fixture(client)

      profile_fixture(client, %{
        title: "Not due yet",
        next_run_date: Date.add(QuantumBilling.Compliance.local_date(), 7)
      })

      profile_fixture(client, %{title: "Paused", status: "Paused"})

      assert Recurring.enqueue_due_profiles() == 1
    end

    test "the sweep reports how many it queued" do
      client = client_fixture()
      profile_fixture(client, %{title: "Due now"})

      assert {:ok, %{processed_count: count}} =
               RecurringInvoiceWorker.perform(%Oban.Job{args: %{"business_id" => 1}})

      assert is_integer(count)
    end

    test "a job for a profile that no longer exists is discarded, not retried" do
      assert :discard =
               RecurringInvoiceWorker.perform(%Oban.Job{args: %{"profile_id" => 0}})
    end
  end

  describe "a profile in the Bin" do
    test "leaves the list without being lost" do
      client = client_fixture()
      kept = profile_fixture(client, %{title: "Kept"})
      gone = profile_fixture(client, %{title: "Binned"})

      assert {:ok, binned} = Recurring.delete_profile(gone)
      assert %DateTime{} = binned.deleted_at

      assert Enum.map(Recurring.list_profiles(), & &1.id) == [kept.id]
      assert %{rows: [row]} = Recurring.page()
      assert row.id == kept.id

      assert Recurring.get_profile(gone.id) == nil
      assert_raise Ecto.NoResultsError, fn -> Recurring.get_profile!(gone.id) end

      assert [%{id: id, client: %{name: "Acme Corp"}}] = Recurring.list_deleted_profiles()
      assert id == gone.id
      assert Recurring.get_deleted_profile(gone.id).title == "Binned"
      assert Recurring.get_deleted_profile(kept.id) == nil
      assert Recurring.get_deleted_profile("not-an-id") == nil
    end

    # The read that matters most: a profile somebody deleted must not go on
    # raising invoices against the client.
    test "stops billing" do
      client = client_fixture()
      profile = profile_fixture(client)
      {:ok, binned} = Recurring.delete_profile(profile)

      assert Recurring.due_profiles() == []
      assert Recurring.enqueue_due_profiles() == 0
      assert Recurring.process_due_profiles() == []

      # A job queued just before the profile was binned finds nothing to bill,
      # and a caller that still holds the struct is turned away as well.
      assert :discard =
               RecurringInvoiceWorker.perform(%Oban.Job{args: %{"profile_id" => profile.id}})

      assert {:skip, :deleted} = Recurring.process_profile(binned)
      assert Invoices.list_invoices() == []
    end

    test "is billed again once it is restored" do
      client = client_fixture()
      {:ok, binned} = client |> profile_fixture() |> Recurring.delete_profile()

      assert {:ok, restored} = Recurring.restore_profile(binned)
      assert restored.deleted_at == nil

      assert Recurring.list_deleted_profiles() == []
      assert Enum.map(Recurring.due_profiles(), & &1.id) == [restored.id]
      assert Recurring.enqueue_due_profiles() == 1
    end

    test "can be deleted for good, and only from the Bin" do
      client = client_fixture()
      profile = profile_fixture(client)

      assert {:error, :not_in_bin} = Recurring.purge_profile(profile)
      assert Repo.get(RecurringProfile, profile.id)

      {:ok, binned} = Recurring.delete_profile(profile)

      assert {:ok, _purged} = Recurring.purge_profile(binned)
      refute Repo.get(RecurringProfile, profile.id)
      assert Recurring.list_deleted_profiles() == []
    end

    test "each step is written to the audit trail" do
      client = client_fixture()
      profile = profile_fixture(client)

      {:ok, binned} = Recurring.delete_profile(profile)
      {:ok, restored} = Recurring.restore_profile(binned)
      {:ok, binned} = Recurring.delete_profile(restored)
      {:ok, _purged} = Recurring.purge_profile(binned)

      actions =
        Audit.list_audit_logs()
        |> Enum.filter(&(&1.resource_type == "RecurringProfile"))
        |> Enum.map(& &1.action)
        |> Enum.sort()

      assert actions == [
               "bin_recurring_profile",
               "bin_recurring_profile",
               "purge_recurring_profile",
               "recurring_profile_created",
               "restore_recurring_profile"
             ]
    end
  end
end
