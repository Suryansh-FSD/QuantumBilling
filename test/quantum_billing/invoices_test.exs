defmodule QuantumBilling.InvoicesTest do
  use QuantumBilling.DataCase, async: false

  alias QuantumBilling.Clients
  alias QuantumBilling.Invoices
  alias QuantumBilling.Settings

  # Maharashtra is the company's own state throughout, so "Maharashtra (27)"
  # means intra-state and anything else means inter-state.
  defp setup_company(_context) do
    {:ok, organization} =
      Settings.update_section(
        Settings.get_organization(),
        %{
          "company_name" => "ABC Solutions Private Limited",
          "gstin" => "27AABCA1234A1Z5",
          "pan" => "AABCA1234A",
          "state" => "Maharashtra (27)",
          "address" => "123 Business Park, Mumbai"
        },
        :general
      )

    %{organization: organization}
  end

  defp item(over \\ %{}) do
    Map.merge(
      %{
        "description" => "Web Development Services",
        "hsn_sac" => "998313",
        "quantity" => "1",
        "unit" => "Nos",
        "rate" => "50000",
        "tax_rate" => "18",
        "position" => "0"
      },
      over
    )
  end

  defp attrs(over \\ %{}) do
    Map.merge(
      %{
        "invoice_date" => "2024-05-28",
        "place_of_supply" => "Maharashtra (27)",
        "client_name" => "V2V Technologies",
        "items" => %{"0" => item()}
      },
      over
    )
  end

  # These are written only from the IRP's and Razorpay's answers. A form that
  # could set them could plant a fake registration or a fake payment.
  describe "portal and payment fields from form input" do
    setup :setup_company

    @forged %{
      "irn" => "forged-irn",
      "ack_number" => "999",
      "ack_date" => "2026-01-01T00:00:00Z",
      "signed_qr_code" => "forged-qr",
      "signed_invoice" => "forged-jwt",
      "irn_mode" => "live",
      "razorpay_payment_link_id" => "plink_forged",
      "razorpay_payment_url" => "https://evil.example/pay",
      "razorpay_payment_id" => "pay_forged"
    }

    @fields ~w(irn ack_number ack_date signed_qr_code signed_invoice irn_mode
               razorpay_payment_link_id razorpay_payment_url razorpay_payment_id)a

    test "are ignored on create" do
      {:ok, invoice} = Invoices.create_invoice(attrs(@forged))

      for field <- @fields, do: assert(is_nil(Map.fetch!(invoice, field)), "#{field} was set")
    end

    test "are ignored on update" do
      {:ok, invoice} = Invoices.create_invoice(attrs())
      {:ok, updated} = Invoices.update_invoice(invoice, @forged)

      for field <- @fields, do: assert(is_nil(Map.fetch!(updated, field)), "#{field} was set")
    end

    # Fields the application sets: a crafted form post could otherwise mark an
    # invoice Paid with no payment, renumber it, or reissue it under another
    # company's name.
    @server_set %{
      "status" => "Paid",
      "invoice_number" => "FORGED-1",
      "company_name" => "Impostor Pvt Ltd",
      "company_gstin" => "29AAAAA0000A1Z5",
      "company_state" => "Karnataka (29)",
      "company_address" => "Elsewhere",
      "layout_xml" => "<invoice-template version=\"1\"/>"
    }

    test "status, number, company and layout are ignored on create" do
      {:ok, invoice} = Invoices.create_invoice(attrs(@server_set))

      assert invoice.status == "Draft"
      refute invoice.invoice_number == "FORGED-1"
      refute invoice.company_name == "Impostor Pvt Ltd"
      refute invoice.company_gstin == "29AAAAA0000A1Z5"
      refute invoice.layout_xml == @server_set["layout_xml"]
    end

    test "status, number, company and layout are ignored on update" do
      {:ok, invoice} = Invoices.create_invoice(attrs())
      {:ok, updated} = Invoices.update_invoice(invoice, @server_set)

      assert updated.status == invoice.status
      assert updated.invoice_number == invoice.invoice_number
      assert updated.company_name == invoice.company_name
      assert updated.company_gstin == invoice.company_gstin
      refute updated.layout_xml == @server_set["layout_xml"]
    end
  end

  describe "create_invoice/1" do
    setup :setup_company

    test "computes the totals from the screenshot" do
      # Two lines at 18%: 50,000 + 10,000 taxable, 10,800 tax split evenly.
      attrs =
        attrs(%{
          "items" => %{
            "0" => item(),
            "1" =>
              item(%{
                "description" => "Hosting Services",
                "hsn_sac" => "998422",
                "rate" => "10000",
                "position" => "1"
              })
          }
        })

      assert {:ok, invoice} = Invoices.create_invoice(attrs)

      assert invoice.total_items == 2
      assert Decimal.equal?(invoice.total_quantity, 2)
      assert invoice.taxable_value == 6_000_000
      assert invoice.cgst_amount == 540_000
      assert invoice.sgst_amount == 540_000
      assert invoice.igst_amount == 0
      assert invoice.round_off == 0
      assert invoice.grand_total == 7_080_000
    end

    test "a mixed-rate invoice taxes each line at its own rate" do
      attrs =
        attrs(%{
          "items" => %{
            # 18% of 50,000 = 9,000
            "0" => item(),
            # 5% of 10,000 = 500
            "1" => item(%{"rate" => "10000", "tax_rate" => "5", "position" => "1"})
          }
        })

      assert {:ok, invoice} = Invoices.create_invoice(attrs)

      assert invoice.taxable_value == 6_000_000
      assert invoice.cgst_amount + invoice.sgst_amount == 950_000
    end

    test "rounds each intra-state half rate independently" do
      attrs = attrs(%{"items" => %{"0" => item(%{"rate" => "10.10", "tax_rate" => "5"})}})

      assert {:ok, invoice} = Invoices.create_invoice(attrs)

      assert invoice.cgst_amount == 25
      assert invoice.sgst_amount == 25
      assert invoice.grand_total == invoice.taxable_value + 50 + invoice.round_off
    end

    test "a fractional quantity at a rate with paise is worked out to the paisa" do
      # 2.5 × ₹99.99 = ₹249.975, rounded half-up; 18% of that is ₹44.9964.
      attrs =
        attrs(%{"items" => %{"0" => item(%{"quantity" => "2.5", "rate" => "99.99"})}})

      assert {:ok, invoice} = Invoices.create_invoice(attrs)
      [item] = invoice.items

      assert Decimal.equal?(item.quantity, Decimal.new("2.5"))
      assert item.amount == 24_998
      assert invoice.taxable_value == 24_998
      assert invoice.cgst_amount + invoice.sgst_amount == 4_500
    end

    test "the grand total rounds to the rupee and shows the difference as round off" do
      # ₹10,000.34 + 18% (₹1,800.06) = ₹11,800.40, billed as ₹11,800.
      attrs = attrs(%{"items" => %{"0" => item(%{"rate" => "10000.34"})}})

      assert {:ok, invoice} = Invoices.create_invoice(attrs)

      assert invoice.taxable_value == 1_000_034
      assert invoice.cgst_amount + invoice.sgst_amount == 180_006
      assert invoice.grand_total == 1_180_000
      assert invoice.round_off == -40
    end

    test "an invoice above ₹2.1 crore saves, so the columns hold more than 32 bits of paise" do
      attrs = attrs(%{"items" => %{"0" => item(%{"rate" => "25000000"})}})

      assert {:ok, invoice} = Invoices.create_invoice(attrs)

      assert invoice.taxable_value == 2_500_000_000
      assert Invoices.get_invoice!(invoice.id).grand_total == 2_950_000_000
    end

    test "a rate with more than two decimal places is refused" do
      attrs = attrs(%{"items" => %{"0" => item(%{"rate" => "10.005"})}})

      assert {:error, _changeset} = Invoices.create_invoice(attrs)
    end

    test "a quantity with more than three decimal places is refused" do
      attrs = attrs(%{"items" => %{"0" => item(%{"quantity" => "1.0005"})}})

      assert {:error, _changeset} = Invoices.create_invoice(attrs)
    end

    test "the grand total always equals its parts" do
      attrs =
        attrs(%{
          "items" => %{
            "0" => item(%{"rate" => "333", "tax_rate" => "18"}),
            "1" => item(%{"rate" => "777", "tax_rate" => "12", "position" => "1"}),
            "2" => item(%{"rate" => "1111", "tax_rate" => "28", "position" => "2"})
          }
        })

      assert {:ok, invoice} = Invoices.create_invoice(attrs)

      assert invoice.grand_total ==
               invoice.taxable_value + invoice.cgst_amount + invoice.sgst_amount +
                 invoice.igst_amount + invoice.cess_amount + invoice.round_off
    end

    test "quantity multiplies the rate" do
      attrs = attrs(%{"items" => %{"0" => item(%{"quantity" => "3", "rate" => "1000"})}})

      assert {:ok, invoice} = Invoices.create_invoice(attrs)

      assert invoice.taxable_value == 300_000
      assert Decimal.equal?(invoice.total_quantity, 3)
    end
  end

  describe "intra-state versus inter-state" do
    setup :setup_company

    test "the company's own state splits into CGST and SGST" do
      assert {:ok, invoice} = Invoices.create_invoice(attrs())

      assert invoice.cgst_amount == 450_000
      assert invoice.sgst_amount == 450_000
      assert invoice.igst_amount == 0
    end

    test "a different state charges IGST at the full rate" do
      assert {:ok, invoice} =
               Invoices.create_invoice(attrs(%{"place_of_supply" => "Karnataka (29)"}))

      assert invoice.cgst_amount == 0
      assert invoice.sgst_amount == 0
      assert invoice.igst_amount == 900_000
    end

    test "either way the grand total is the same" do
      {:ok, intra} = Invoices.create_invoice(attrs())
      {:ok, inter} = Invoices.create_invoice(attrs(%{"place_of_supply" => "Karnataka (29)"}))

      assert intra.grand_total == inter.grand_total
    end
  end

  # Saved before each half was rounded on its own: 555.61 at 18% charged
  # 100.01 as 50.00 + 50.01, and 655.62 was rounded up by 0.38.
  describe "re-saving an issued invoice" do
    setup :setup_company

    setup do
      {:ok, invoice} =
        Invoices.create_invoice(attrs(%{"items" => %{"0" => item(%{"rate" => "555.61"})}}))

      Repo.update!(
        Ecto.Changeset.change(invoice, status: "Sent", sgst_amount: 5_001, round_off: 38)
      )

      %{invoice: Invoices.get_invoice!(invoice.id)}
    end

    defp heads(invoice),
      do: {invoice.cgst_amount, invoice.sgst_amount, invoice.round_off, invoice.grand_total}

    defp line_params(invoice, over) do
      [line] = invoice.items

      %{
        "items" => %{
          "0" => item(Map.merge(%{"id" => to_string(line.id), "rate" => "555.61"}, over))
        }
      }
    end

    test "keeps the totals it was issued with when only its remarks change", %{invoice: invoice} do
      {:ok, saved} = Invoices.update_invoice(invoice, %{"remarks" => "Paid by NEFT"})

      assert saved.remarks == "Paid by NEFT"
      assert heads(saved) == {5_000, 5_001, 38, 65_600}
    end

    test "keeps them when its lines come back unchanged", %{invoice: invoice} do
      {:ok, saved} = Invoices.update_invoice(invoice, line_params(invoice, %{}))

      assert heads(saved) == {5_000, 5_001, 38, 65_600}
    end

    test "works them out again when a line changes", %{invoice: invoice} do
      {:ok, saved} = Invoices.update_invoice(invoice, line_params(invoice, %{"quantity" => "2"}))

      # 1,111.22 at 9% is 100.0098 each way.
      assert {saved.cgst_amount, saved.sgst_amount} == {10_001, 10_001}
    end

    test "works them out again when the place of supply changes", %{invoice: invoice} do
      {:ok, saved} = Invoices.update_invoice(invoice, %{"place_of_supply" => "Karnataka (29)"})

      assert {saved.cgst_amount, saved.sgst_amount, saved.igst_amount} == {0, 0, 10_001}
    end

    test "a draft is worked out again on every save", %{invoice: invoice} do
      draft = Repo.update!(Ecto.Changeset.change(invoice, status: "Draft"))
      {:ok, saved} = Invoices.update_invoice(draft, %{"remarks" => "Revised"})

      assert heads(saved) == {5_000, 5_000, 39, 65_600}
    end
  end

  describe "invoice numbering" do
    setup :setup_company

    test "uses the organisation's series and advances it" do
      assert {:ok, first} = Invoices.create_invoice(attrs())
      assert first.invoice_number == "INV-0001"
      assert Settings.get_organization().invoice_next_number == 2

      assert {:ok, second} = Invoices.create_invoice(attrs())
      assert second.invoice_number == "INV-0002"
      assert Settings.get_organization().invoice_next_number == 3
    end

    test "respects a configured prefix and padding" do
      {:ok, _} =
        Settings.update_section(
          Settings.get_organization(),
          %{
            "invoice_prefix" => "GST",
            "invoice_next_number" => 42,
            "invoice_number_padding" => 5
          },
          :invoice
        )

      assert {:ok, invoice} = Invoices.create_invoice(attrs())
      assert invoice.invoice_number == "GST-00042"
    end

    test "numbers are unique" do
      # The transaction is what prevents a collision; the unique index is the
      # backstop that would make one loud rather than silent.
      {:ok, a} = Invoices.create_invoice(attrs())
      {:ok, b} = Invoices.create_invoice(attrs())
      {:ok, c} = Invoices.create_invoice(attrs())

      numbers = Enum.map([a, b, c], & &1.invoice_number)
      assert length(Enum.uniq(numbers)) == 3
    end

    test "a rejected invoice does not consume a number" do
      # No items, so the insert fails and the whole transaction rolls back.
      assert {:error, _changeset} = Invoices.create_invoice(attrs(%{"items" => %{}}))

      assert Settings.get_organization().invoice_next_number == 1
    end
  end

  describe "snapshots" do
    setup :setup_company

    test "the company details are copied onto the invoice" do
      assert {:ok, invoice} = Invoices.create_invoice(attrs())

      assert invoice.company_name == "ABC Solutions Private Limited"
      assert invoice.company_gstin == "27AABCA1234A1Z5"
      assert invoice.company_state == "Maharashtra (27)"
    end

    test "editing the company afterwards does not rewrite issued invoices" do
      {:ok, invoice} = Invoices.create_invoice(attrs())

      {:ok, _} =
        Settings.update_section(
          Settings.get_organization(),
          %{"company_name" => "Renamed Solutions Ltd"},
          :general
        )

      # An invoice is a legal document: it has to keep showing what was true
      # when it was issued.
      assert Invoices.get_invoice!(invoice.id).company_name == "ABC Solutions Private Limited"
    end

    test "editing the client afterwards does not rewrite issued invoices" do
      {:ok, client} =
        Clients.create_client(%{
          "client_type" => "Unregistered",
          "name" => "V2V Technologies",
          "phone" => "9876543210",
          "billing_line1" => "123 Business Park",
          "billing_city" => "Mumbai",
          "billing_state" => "Maharashtra (27)",
          "billing_pin" => "400093"
        })

      {:ok, invoice} =
        Invoices.create_invoice(
          attrs(%{"client_id" => client.id, "client_name" => "V2V Technologies"})
        )

      {:ok, _} = Clients.update_client(client, %{"name" => "V2V Technologies Renamed"})

      reloaded = Invoices.get_invoice!(invoice.id)
      assert reloaded.client_name == "V2V Technologies"
      # The link is kept for traceability even though the text is frozen.
      assert reloaded.client_id == client.id
    end
  end

  describe "validation" do
    setup :setup_company

    test "an invoice needs at least one item" do
      assert {:error, changeset} = Invoices.create_invoice(attrs(%{"items" => %{}}))
      assert %{items: ["add at least one item"]} = errors_on(changeset)
    end

    test "an item needs a description" do
      assert {:error, changeset} =
               Invoices.create_invoice(
                 attrs(%{"items" => %{"0" => item(%{"description" => ""})}})
               )

      assert %{items: [%{description: ["can't be blank"]}]} = errors_on(changeset)
    end

    test "quantity must be positive" do
      assert {:error, changeset} =
               Invoices.create_invoice(attrs(%{"items" => %{"0" => item(%{"quantity" => "0"})}}))

      assert %{items: [%{quantity: [_]}]} = errors_on(changeset)
    end

    test "a tax rate must be a statutory slab" do
      assert {:error, changeset} =
               Invoices.create_invoice(attrs(%{"items" => %{"0" => item(%{"tax_rate" => "7"})}}))

      assert %{items: [%{tax_rate: [message]}]} = errors_on(changeset)
      assert message =~ "GST slabs"
    end

    test "the invoice date and place of supply are required" do
      assert {:error, changeset} =
               Invoices.create_invoice(attrs(%{"invoice_date" => "", "place_of_supply" => ""}))

      errors = errors_on(changeset)
      assert errors.invoice_date == ["can't be blank"]
      assert errors.place_of_supply == ["can't be blank"]
    end

    test "the due date cannot precede the invoice date" do
      assert {:error, changeset} =
               Invoices.create_invoice(
                 attrs(%{"invoice_date" => "2024-05-28", "due_date" => "2024-05-01"})
               )

      assert %{due_date: ["cannot be before the invoice date"]} = errors_on(changeset)
    end

    test "an unknown place of supply is rejected" do
      assert {:error, changeset} =
               Invoices.create_invoice(attrs(%{"place_of_supply" => "Atlantis"}))

      assert %{place_of_supply: ["is invalid"]} = errors_on(changeset)
    end
  end

  describe "list_invoices/0" do
    setup :setup_company

    test "is empty to begin with" do
      assert Invoices.list_invoices() == []
    end

    test "returns the shape the list page renders" do
      {:ok, invoice} = Invoices.create_invoice(attrs())

      assert [row] = Invoices.list_invoices()
      assert row.id == invoice.id
      assert row.number == invoice.invoice_number
      assert row.client == "V2V Technologies"
      assert row.amount == invoice.grand_total
      assert row.status == "Draft"
      assert row.invoice_date
      assert row.due_date
    end

    test "a new invoice is a draft" do
      {:ok, invoice} = Invoices.create_invoice(attrs())
      assert invoice.status == "Draft"
    end
  end

  describe "get_invoice/1" do
    setup :setup_company

    test "loads the items in position order" do
      attrs =
        attrs(%{
          "items" => %{
            "0" => item(%{"description" => "First", "position" => "0"}),
            "1" => item(%{"description" => "Second", "position" => "1"}),
            "2" => item(%{"description" => "Third", "position" => "2"})
          }
        })

      {:ok, invoice} = Invoices.create_invoice(attrs)

      assert ["First", "Second", "Third"] =
               Invoices.get_invoice(invoice.id).items |> Enum.map(& &1.description)
    end

    test "is nil for an id that does not exist" do
      assert Invoices.get_invoice(999_999) == nil
    end

    test "is nil rather than raising for something that is not an id" do
      assert Invoices.get_invoice("not-an-id") == nil
    end
  end

  describe "page/1 scoped to a client" do
    setup :setup_company

    setup do
      {:ok, acme} = client("Acme Traders", "27AABCA1234A1Z5")
      {:ok, other} = client("Walk-in Buyer", nil)

      %{acme: acme, other: other}
    end

    defp client(name, gstin) do
      Clients.create_client(%{
        "client_type" => if(gstin, do: "Registered Business", else: "Consumer"),
        "name" => name,
        "gstin" => gstin,
        "phone" => "9876543210",
        "billing_line1" => "1 Main Street",
        "billing_city" => "Mumbai",
        "billing_state" => "Maharashtra (27)",
        "billing_pin" => "400001"
      })
    end

    defp ids(page), do: page.rows |> Enum.map(& &1.id) |> Enum.sort()

    test "without the option every invoice is returned", %{acme: acme} do
      {:ok, linked} = Invoices.create_invoice(attrs(%{"client_id" => acme.id}))
      {:ok, unlinked} = Invoices.create_invoice(attrs())

      assert ids(Invoices.page()) == Enum.sort([linked.id, unlinked.id])
    end

    test "returns the invoices linked to that client", %{acme: acme, other: other} do
      {:ok, mine} =
        Invoices.create_invoice(attrs(%{"client_id" => acme.id, "client_name" => acme.name}))

      {:ok, _theirs} =
        Invoices.create_invoice(attrs(%{"client_id" => other.id, "client_name" => other.name}))

      assert ids(Invoices.page(client: acme)) == [mine.id]
    end

    # `client_id` is optional, so invoices are also matched by name.
    test "also returns an unlinked invoice that names the client", %{acme: acme} do
      {:ok, typed} = Invoices.create_invoice(attrs(%{"client_name" => acme.name}))
      assert is_nil(typed.client_id)

      assert ids(Invoices.page(client: acme)) == [typed.id]
    end

    # `clients.name` is not unique, so an explicit link wins over a name match.
    test "never claims an invoice linked to someone else", %{acme: acme, other: other} do
      {:ok, _theirs} =
        Invoices.create_invoice(attrs(%{"client_id" => other.id, "client_name" => acme.name}))

      assert Invoices.page(client: acme).rows == []
      refute Invoices.page(client: acme).has_next?
    end

    test "counts and pages over the narrowed set", %{acme: acme, other: other} do
      for _ <- 1..3, do: Invoices.create_invoice(attrs(%{"client_id" => acme.id}))
      for _ <- 1..5, do: Invoices.create_invoice(attrs(%{"client_id" => other.id}))

      page = Invoices.page(client: acme, per_page: 2, count: true)

      assert page.total == 3
      assert page.total_pages == 2
      assert length(page.rows) == 2
    end

    test "combines with the status filter", %{acme: acme} do
      {:ok, draft} = Invoices.create_invoice(attrs(%{"client_id" => acme.id}))

      assert ids(Invoices.page(client: acme, status: "Draft")) == [draft.id]
      assert Invoices.page(client: acme, status: "Paid").rows == []
    end
  end

  describe "without an organisation configured" do
    test "an invoice can still be created" do
      # A fresh installation has no settings row. Defaulting to intra-state and
      # numbering from 1 is better than refusing to invoice at all.
      assert {:ok, invoice} = Invoices.create_invoice(attrs())

      assert invoice.invoice_number == "INV-0001"
      assert invoice.cgst_amount == 450_000
      assert invoice.sgst_amount == 450_000
    end
  end

  describe "currency" do
    setup :setup_company

    test "a new invoice bills in the business currency", %{organization: organization} do
      {:ok, _} =
        Settings.update_section(
          organization,
          %{"currency" => QuantumBilling.Currency.label("AED")},
          :general
        )

      assert {:ok, %{currency: "AED"}} = Invoices.create_invoice(attrs())
      assert {:ok, %{currency: "INR"}} = Invoices.create_invoice(attrs(%{"currency" => "INR"}))
    end

    test "the default stays INR" do
      assert {:ok, %{currency: "INR"}} = Invoices.create_invoice(attrs())
    end

    test "status_totals/0 counts per status and sums each currency apart" do
      {:ok, rupees} = Invoices.create_invoice(attrs(%{"currency" => "INR"}))
      {:ok, dollars} = Invoices.create_invoice(attrs(%{"currency" => "USD"}))

      assert %{"Draft" => %{count: 2, amounts: amounts}} = Invoices.status_totals()
      assert amounts == %{"INR" => rupees.grand_total, "USD" => dollars.grand_total}
    end

    test "an unsupported currency is refused" do
      assert {:error, changeset} = Invoices.create_invoice(attrs(%{"currency" => "XYZ"}))
      assert %{currency: ["is not a supported currency"]} = errors_on(changeset)
    end
  end

  # Autosave and the list's inline cells write only while the invoice is still
  # a draft, checked under the row lock, so a save racing an issue or a move to
  # the Bin cannot land on it.
  describe "update_invoice/3 with draft_only" do
    setup :setup_company

    test "writes a draft" do
      {:ok, invoice} = Invoices.create_invoice(attrs())

      assert {:ok, updated} =
               Invoices.update_invoice(invoice, %{"remarks" => "Thanks"}, draft_only: true)

      assert updated.remarks == "Thanks"
    end

    test "refuses an invoice issued since it was read" do
      {:ok, invoice} = Invoices.create_invoice(attrs())

      invoice
      |> Ecto.Changeset.change(status: "Sent")
      |> QuantumBilling.Repo.update!()

      assert Invoices.update_invoice(invoice, %{"remarks" => "Late"}, draft_only: true) ==
               {:error, :not_draft}

      assert Invoices.get_invoice(invoice.id).remarks in [nil, ""]
    end

    test "refuses an invoice moved to the Bin since it was read" do
      {:ok, invoice} = Invoices.create_invoice(attrs())
      {:ok, _} = Invoices.delete_invoice(invoice)

      assert Invoices.update_invoice(invoice, %{"remarks" => "Late"}, draft_only: true) ==
               {:error, :not_found}
    end
  end
end
