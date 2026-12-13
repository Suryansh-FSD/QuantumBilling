defmodule QuantumBilling.SettingsTest do
  use QuantumBilling.DataCase, async: true

  import QuantumBilling.AccountsFixtures

  alias QuantumBilling.{Accounts, Audit, Mail, Repo}
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.Organization

  defp save(attrs, section, opts \\ []) do
    Settings.update_section(Settings.get_organization(), attrs, section, opts)
  end

  describe "inspect/2 for the Organization module" do
    test "does not include stored credentials" do
      organization = %Organization{
        smtp_password: "smtp-pass-1",
        razorpay_key_secret: "rzp-secret-1",
        irp_password: "irp-pass-1",
        webhook_secret: "webhook-secret-1"
      }

      inspected = inspect(organization)

      for secret <- ~w(smtp-pass-1 rzp-secret-1 irp-pass-1 webhook-secret-1) do
        refute inspected =~ secret
      end
    end
  end

  describe "get_organization/0" do
    test "returns usable defaults on an empty database" do
      organization = Settings.get_organization()

      assert organization.id == nil
      assert organization.currency == "INR (₹) - Indian Rupee"
      assert organization.default_gst_rate == 18
      assert organization.invoice_prefix == "INV"
      assert organization.rows_per_page == 10
    end

    test "does not write a row just for being read" do
      Settings.get_organization()

      assert Repo.aggregate(Organization, :count) == 0
    end
  end

  describe "update_section/3" do
    test "inserts the first time and updates after, never creating a second row" do
      assert {:ok, first} = save(%{"company_name" => "Acme Traders"}, :general)
      assert first.id

      assert {:ok, second} = save(%{"company_name" => "Acme Traders Ltd"}, :general)

      assert second.id == first.id
      assert second.company_name == "Acme Traders Ltd"
      assert Repo.aggregate(Organization, :count) == 1
    end

    test "persists across a fresh read" do
      {:ok, _} = save(%{"company_name" => "Acme Traders", "phone" => "+91 98765 43210"}, :general)

      reloaded = Settings.get_organization()

      assert reloaded.company_name == "Acme Traders"
      assert reloaded.phone == "+91 98765 43210"
    end

    test "saving one section leaves the others alone" do
      {:ok, _} = save(%{"company_name" => "Acme Traders"}, :general)
      {:ok, _} = save(%{"default_gst_rate" => 12}, :tax)

      organization = Settings.get_organization()

      assert organization.company_name == "Acme Traders"
      assert organization.default_gst_rate == 12
    end
  end

  describe "general section" do
    test "requires a company name" do
      assert {:error, changeset} = save(%{"company_name" => ""}, :general)
      assert %{company_name: ["can't be blank"]} = errors_on(changeset)
    end

    test "accepts and upcases a valid GSTIN and PAN" do
      assert {:ok, organization} =
               save(
                 %{
                   "company_name" => "Acme",
                   "gstin" => "27aabca1234a1z5",
                   "pan" => "aabca1234a"
                 },
                 :general
               )

      assert organization.gstin == "27AABCA1234A1Z5"
      assert organization.pan == "AABCA1234A"
    end

    test "rejects a malformed GSTIN" do
      assert {:error, changeset} = save(%{"company_name" => "Acme", "gstin" => "NOPE"}, :general)
      assert %{gstin: ["is not a valid GSTIN"]} = errors_on(changeset)
    end

    test "rejects a PAN that contradicts the GSTIN" do
      assert {:error, changeset} =
               save(
                 %{"company_name" => "Acme", "gstin" => "27AABCA1234A1Z5", "pan" => "ZZZZZ9999Z"},
                 :general
               )

      assert %{pan: ["does not match the PAN in the GSTIN (AABCA1234A)"]} = errors_on(changeset)
    end

    test "rejects a state outside the list" do
      assert {:error, changeset} =
               save(%{"company_name" => "Acme", "state" => "Atlantis"}, :general)

      assert %{state: ["is invalid"]} = errors_on(changeset)
    end

    test "rejects a malformed email" do
      assert {:error, changeset} =
               save(%{"company_name" => "Acme", "email" => "not an email"}, :general)

      assert %{email: [_]} = errors_on(changeset)
    end
  end

  describe "invoice section" do
    test "rejects a next number below one" do
      assert {:error, changeset} = save(%{"invoice_next_number" => 0}, :invoice)
      assert %{invoice_next_number: ["must be greater than 0"]} = errors_on(changeset)
    end

    test "a blank prefix resets to the default rather than clearing" do
      # cast/4 replaces an empty value with the field default, so the prefix resets
      # to "INV" rather than going blank.
      {:ok, _} = save(%{"invoice_prefix" => "GST"}, :invoice)
      assert {:ok, organization} = save(%{"invoice_prefix" => ""}, :invoice)

      assert organization.invoice_prefix == "INV"
    end

    test "rejects a prefix with spaces or punctuation" do
      assert {:error, changeset} = save(%{"invoice_prefix" => "IN V!"}, :invoice)
      assert %{invoice_prefix: [_]} = errors_on(changeset)
    end

    test "accepts dashes and slashes, which real numbering uses" do
      assert {:ok, _} = save(%{"invoice_prefix" => "INV-24/25"}, :invoice)
    end

    # Rule 46(b): at most 16 characters, so GSTR-1 and the IRP accept the number.
    test "rejects a prefix and padding that make numbers over 16 characters" do
      assert {:error, changeset} = save(%{"invoice_prefix" => "QUANTUMBILLS"}, :invoice)
      assert %{invoice_prefix: [message]} = errors_on(changeset)
      assert message =~ "QUANTUMBILLS-0001"

      assert {:error, changeset} =
               save(%{"invoice_prefix" => "INV/2026", "invoice_number_padding" => 8}, :invoice)

      assert %{invoice_prefix: [_]} = errors_on(changeset)
    end

    test "accepts exactly 16 characters" do
      assert {:ok, organization} =
               save(%{"invoice_prefix" => "QUANTUMBILL", "invoice_number_padding" => 4}, :invoice)

      assert Settings.next_invoice_number(organization) == "QUANTUMBILL-0001"
    end

    test "counts a next number wider than the padding" do
      assert {:error, changeset} =
               save(
                 %{"invoice_prefix" => "QUANTUMBILL", "invoice_next_number" => 10_000},
                 :invoice
               )

      assert %{invoice_prefix: [_]} = errors_on(changeset)
    end

    test "rejects a prefix starting with -, / or 0" do
      for prefix <- ["-INV", "/INV", "0INV"] do
        assert {:error, changeset} = save(%{"invoice_prefix" => prefix}, :invoice)
        assert %{invoice_prefix: [_]} = errors_on(changeset)
      end
    end

    test "saves the credit and debit note series" do
      assert {:ok, organization} =
               save(
                 %{
                   "credit_note_prefix" => "CR",
                   "credit_note_next_number" => 12,
                   "debit_note_prefix" => "DR/26",
                   "debit_note_next_number" => 3
                 },
                 :invoice
               )

      assert Settings.next_note_number(organization, "Credit") == "CR-0012"
      assert Settings.next_note_number(organization, "Debit") == "DR/26-0003"
    end

    test "saves the quotation series and holds it to the same rules" do
      assert {:ok, organization} =
               save(%{"quotation_prefix" => "EST/26", "quotation_next_number" => 7}, :invoice)

      assert Settings.next_quotation_number(organization) == "EST/26-0007"

      assert {:error, changeset} =
               save(%{"quotation_prefix" => "0QT", "quotation_next_number" => 0}, :invoice)

      assert %{quotation_prefix: [_], quotation_next_number: [_]} = errors_on(changeset)
    end

    test "holds note series to the same rules" do
      assert {:error, changeset} =
               save(
                 %{
                   "credit_note_prefix" => "CREDITNOTES1",
                   "debit_note_prefix" => "0DN",
                   "debit_note_next_number" => 0
                 },
                 :invoice
               )

      assert %{credit_note_prefix: [_], debit_note_prefix: [_], debit_note_next_number: [_]} =
               errors_on(changeset)
    end

    test "saves bank details, normalising the IFSC and account number" do
      assert {:ok, organization} =
               save(
                 %{
                   "bank_account_name" => " Acme Traders ",
                   "bank_ifsc" => "hdfc0001234",
                   "bank_account_number" => "5010 0012 3456"
                 },
                 :invoice,
                 scope: owner_scope_fixture()
               )

      assert organization.bank_account_name == "Acme Traders"
      assert organization.bank_ifsc == "HDFC0001234"
      assert organization.bank_account_number == "501000123456"
    end

    test "rejects an IFSC or account number that cannot be real" do
      assert {:error, changeset} =
               save(%{"bank_ifsc" => "HDFC1234", "bank_account_number" => "12ab"}, :invoice)

      assert %{bank_ifsc: [_], bank_account_number: [_]} = errors_on(changeset)
    end
  end

  describe "payee authorization and audit" do
    test "checks current membership when writing bank and UPI details" do
      scope = owner_scope_fixture()
      owner_fixture()
      assert {:ok, _} = Accounts.set_role(scope.business, scope.user, "staff")

      assert {:error, bank} =
               save(%{"bank_account_number" => "1234567890"}, :invoice, scope: scope)

      assert errors_on(bank).bank_account_number == ["can only be changed by a business owner"]

      assert {:error, upi} = save(%{"upi_vpa" => "acme@okaxis"}, :integrations, scope: scope)
      assert errors_on(upi).upi_vpa == ["can only be changed by a business owner"]

      assert is_nil(Settings.get_organization().bank_account_number)
      assert is_nil(Settings.get_organization().upi_vpa)
    end

    test "audits masked account values and notifies another owner of bank and UPI changes" do
      scope = owner_scope_fixture()
      other = owner_fixture()
      assert {:ok, _} = save(%{"bank_account_number" => "501000123456"}, :invoice, scope: scope)
      assert {:ok, _} = save(%{"bank_account_number" => "501009876543"}, :invoice, scope: scope)
      assert {:ok, _} = save(%{"upi_vpa" => "acme@okaxis"}, :integrations, scope: scope)
      assert {:ok, _} = save(%{"invoice_due_days" => "21"}, :invoice)

      logs = Audit.list_audit_logs()

      assert Enum.any?(logs, fn entry ->
               entry.action == "settings_updated" and entry.user_id == scope.user.id and
                 entry.details["section"] == "invoice" and
                 entry.details["changes"]["bank_account_number"] == %{
                   "from" => "••••3456",
                   "to" => "••••6543"
                 }
             end)

      assert Enum.any?(logs, fn entry ->
               entry.action == "settings_updated" and entry.details["section"] == "invoice" and
                 get_in(entry.details, ["changes", "invoice_due_days", "to"]) == 21
             end)

      alerts =
        Enum.filter(Mail.list_recent_deliveries(), fn delivery ->
          delivery.to_email == other.email and
            delivery.subject =~ "changed invoice payment details"
        end)

      assert length(alerts) == 3
    end
  end

  describe "next_invoice_number/1" do
    test "pads to the configured width" do
      organization = %Organization{
        invoice_prefix: "INV",
        invoice_next_number: 7,
        invoice_number_padding: 4
      }

      assert Settings.next_invoice_number(organization) == "INV-0007"
    end

    test "no padding leaves the number alone" do
      organization = %Organization{
        invoice_prefix: "GST",
        invoice_next_number: 42,
        invoice_number_padding: 0
      }

      assert Settings.next_invoice_number(organization) == "GST-42"
    end

    test "copes with the unsaved defaults" do
      assert Settings.next_invoice_number(%Organization{}) == "INV-0001"
      assert Settings.next_note_number(%Organization{}, "Credit") == "CN-0001"
      assert Settings.next_note_number(%Organization{}, "Debit") == "DN-0001"
    end
  end

  describe "tax section" do
    test "accepts a statutory slab" do
      for rate <- Organization.gst_rates() do
        assert {:ok, _} = save(%{"default_gst_rate" => rate}, :tax)
      end
    end

    test "rejects a rate that is not a slab" do
      assert {:error, changeset} = save(%{"default_gst_rate" => 7}, :tax)
      assert %{default_gst_rate: [message]} = errors_on(changeset)
      assert message =~ "GST slabs"
    end

    test "toggles save as booleans" do
      assert {:ok, organization} =
               save(%{"cess_enabled" => "true", "composition_scheme" => "false"}, :tax)

      assert organization.cess_enabled == true
      assert organization.composition_scheme == false
    end
  end

  describe "e-way bill section" do
    test "leaves an optional transporter ID alone when blank" do
      assert {:ok, _} = save(%{"ewb_transporter_id" => ""}, :e_way_bill)
    end

    test "validates a transporter ID that is supplied" do
      assert {:error, changeset} = save(%{"ewb_transporter_id" => "NOPE"}, :e_way_bill)
      assert %{ewb_transporter_id: [_]} = errors_on(changeset)

      assert {:ok, _} = save(%{"ewb_transporter_id" => "27AABCA1234A1Z5"}, :e_way_bill)
    end

    test "rejects an unknown transport mode" do
      assert {:error, changeset} = save(%{"ewb_transport_mode" => "Teleport"}, :e_way_bill)
      assert %{ewb_transport_mode: ["is invalid"]} = errors_on(changeset)
    end
  end

  describe "notifications section" do
    test "bounds the reminder lead time" do
      assert {:error, changeset} = save(%{"reminder_lead_days" => 0}, :notifications)
      assert %{reminder_lead_days: [_]} = errors_on(changeset)

      assert {:error, changeset} = save(%{"reminder_lead_days" => 90}, :notifications)
      assert %{reminder_lead_days: [_]} = errors_on(changeset)

      assert {:ok, _} = save(%{"reminder_lead_days" => 14}, :notifications)
    end
  end

  describe "preferences section" do
    test "rejects a rows-per-page outside the offered options" do
      assert {:error, changeset} = save(%{"rows_per_page" => 7}, :preferences)
      assert %{rows_per_page: ["is invalid"]} = errors_on(changeset)
    end
  end

  describe "financial_years/3" do
    test "is generated around the given day, newest first" do
      years = Settings.financial_years(~D[2026-07-31])

      assert hd(years) == "2027-28 (Apr 2027 - Mar 2028)"
      assert "2026-27 (Apr 2026 - Mar 2027)" in years
      assert "2023-24 (Apr 2023 - Mar 2024)" in years
    end

    test "follows the April boundary rather than the calendar year" do
      # 15 Feb 2026 still sits in FY 2025-26.
      years = Settings.financial_years(~D[2026-02-15])

      assert "2025-26 (Apr 2025 - Mar 2026)" in years
    end
  end
end
