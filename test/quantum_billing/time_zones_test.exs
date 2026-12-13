defmodule QuantumBilling.TimeZonesTest do
  @moduledoc """
  Business dates come from the IANA zone database, so a business changes date
  at its own midnight, daylight saving included.
  """
  use QuantumBilling.DataCase, async: true

  alias QuantumBilling.Compliance
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.Organization
  alias QuantumBilling.Tax
  alias QuantumBilling.Worker

  describe "local dates" do
    test "India is on the next day from 18:30 UTC" do
      assert Compliance.local_date(~U[2026-03-31 18:29:59Z], "Asia/Kolkata") == ~D[2026-03-31]
      assert Compliance.local_date(~U[2026-03-31 19:00:00Z], "Asia/Kolkata") == ~D[2026-04-01]
    end

    test "a London business changes date at local midnight in winter and in summer" do
      # GMT, UTC+0.
      assert Compliance.local_date(~U[2026-01-15 23:59:59Z], "Europe/London") == ~D[2026-01-15]
      assert Compliance.local_date(~U[2026-01-16 00:00:00Z], "Europe/London") == ~D[2026-01-16]

      # BST, UTC+1: the 16th starts at 23:00 UTC on the 15th.
      assert Compliance.local_date(~U[2026-07-15 22:59:59Z], "Europe/London") == ~D[2026-07-15]
      assert Compliance.local_date(~U[2026-07-15 23:00:00Z], "Europe/London") == ~D[2026-07-16]
    end

    test "London's clocks go forward and back on the right instants" do
      # Forward at 01:00 UTC on 29 March 2026: 00:59:59 GMT, then 02:00 BST.
      assert Compliance.local_time(~U[2026-03-29 00:59:59Z], "Europe/London") ==
               ~N[2026-03-29 00:59:59]

      assert Compliance.local_time(~U[2026-03-29 01:00:00Z], "Europe/London") ==
               ~N[2026-03-29 02:00:00]

      # Back at 01:00 UTC on 25 October 2026: 01:30 happens twice.
      assert Compliance.local_time(~U[2026-10-25 00:30:00Z], "Europe/London") ==
               ~N[2026-10-25 01:30:00]

      assert Compliance.local_time(~U[2026-10-25 01:30:00Z], "Europe/London") ==
               ~N[2026-10-25 01:30:00]
    end

    test "local midnight converts back to UTC in both seasons" do
      assert Compliance.from_local(~N[2026-01-16 00:00:00], "Europe/London") ==
               ~U[2026-01-16 00:00:00Z]

      assert Compliance.from_local(~N[2026-07-16 00:00:00], "Europe/London") ==
               ~U[2026-07-15 23:00:00Z]

      assert Compliance.from_local(~N[2026-04-01 00:00:00], "Asia/Kolkata") ==
               ~U[2026-03-31 18:30:00Z]
    end

    test "a skipped local time is the moment the clocks went forward; a repeated one, the first" do
      assert Compliance.from_local(~N[2026-03-29 01:30:00], "Europe/London") ==
               ~U[2026-03-29 01:00:00Z]

      assert Compliance.from_local(~N[2026-10-25 01:30:00], "Europe/London") ==
               ~U[2026-10-25 00:30:00Z]
    end

    test "an unknown zone counts as UTC" do
      assert Compliance.local_time(~U[2026-03-31 19:00:00Z], "Mars/Olympus") ==
               ~N[2026-03-31 19:00:00]

      assert Compliance.from_local(~N[2026-03-31 19:00:00], "Mars/Olympus") ==
               ~U[2026-03-31 19:00:00Z]
    end
  end

  describe "the zones on offer" do
    test "every zone is in the zone database" do
      for {_label, zone} <- Organization.timezones() do
        assert {:ok, _local} = DateTime.shift_zone(~U[2026-01-01 00:00:00Z], zone), zone
      end
    end

    test "every VAT country starts on a zone from the list" do
      zones = Enum.map(Organization.timezones(), &elem(&1, 1))

      for country <- Tax.country_codes() do
        zone = Organization.default_timezone(%{tax_regime: "vat", vat_country: country})
        assert zone in zones, "#{country} has no time zone"
      end
    end

    test "India comes first, and GST businesses start on it" do
      assert [{"India (Asia/Kolkata)", "Asia/Kolkata"} | _rest] = Organization.timezones()
      assert Organization.default_timezone(%{tax_regime: "gst"}) == "Asia/Kolkata"
    end

    test "a daily job's quarter hour comes once every local day, across the clock changes" do
      for {_label, zone} <- Organization.timezones(),
          start <- [~U[2026-03-27 00:00:00Z], ~U[2026-10-23 00:00:00Z]] do
        due_days =
          for step <- 0..(4 * 96 - 1),
              at = DateTime.add(start, step * 15 * 60),
              Worker.local_time_due?(at, ~T[07:00:00], zone),
              do: Compliance.local_date(at, zone)

        # The four UTC days hold three or four whole local days; each once.
        assert due_days == Enum.uniq(due_days), "#{zone} ran twice on a day"
        assert length(due_days) in 3..4, "#{zone} missed a day: #{inspect(due_days)}"
      end
    end
  end

  describe "choosing a zone" do
    defp save(section, attrs),
      do: Settings.update_section(Settings.get_organization(), attrs, section)

    test "an existing business keeps Asia/Kolkata" do
      assert Settings.get_organization().timezone == "Asia/Kolkata"
    end

    test "a VAT business can choose its own zone, and only one from the list" do
      assert {:ok, %{timezone: "Europe/Dublin"}} =
               save(:general, %{"company_name" => "Liffey Ltd", "timezone" => "Europe/Dublin"})

      assert {:error, changeset} =
               save(:general, %{"company_name" => "Liffey Ltd", "timezone" => "America/New_York"})

      assert %{timezone: [_message]} = errors_on(changeset)
    end

    test "switching to VAT moves the business to its country's zone, and back" do
      assert {:ok, %{timezone: "Europe/London"}} =
               save(:tax, %{"tax_regime" => "vat", "vat_country" => "GB"})

      assert {:ok, %{timezone: "Europe/Paris"}} = save(:tax, %{"vat_country" => "FR"})
      assert {:ok, %{timezone: "Asia/Kolkata"}} = save(:tax, %{"tax_regime" => "gst"})
    end

    test "a zone picked by hand stays when the tax country changes" do
      {:ok, _org} =
        save(:general, %{"company_name" => "Canary Co", "timezone" => "Atlantic/Canary"})

      assert {:ok, %{timezone: "Atlantic/Canary"}} =
               save(:tax, %{"tax_regime" => "vat", "vat_country" => "ES"})
    end
  end
end
