defmodule QuantumBilling.EInvoiceTest do
  @moduledoc """
  The GST e-invoice (INV-01) export. Asserts on the re-parsed tree, so
  malformed XML fails.
  """
  use QuantumBilling.DataCase, async: false

  alias QuantumBilling.EInvoice
  alias QuantumBilling.Invoices
  alias QuantumBilling.Settings

  setup do
    {:ok, organization} =
      Settings.update_section(
        Settings.ensure_organization(),
        %{
          "company_name" => "Acme Traders Private Limited",
          "address" => "221B Example Street\nAndheri East",
          "city" => "Mumbai",
          "pincode" => "400001",
          "gstin" => "27AABCA1234A1Z5",
          "pan" => "AABCA1234A",
          "state" => "Maharashtra (27)"
        },
        :general
      )

    %{organization: organization}
  end

  defp invoice(attrs \\ %{}, item_attrs \\ %{}) do
    item =
      Map.merge(
        %{
          "description" => "Design retainer",
          "hsn_sac" => "998311",
          "quantity" => "2",
          "unit" => "Hrs",
          "rate" => "500",
          "tax_rate" => "18"
        },
        item_attrs
      )

    {:ok, invoice} =
      Invoices.create_invoice(
        Map.merge(
          %{
            "invoice_date" => Date.to_iso8601(~D[2026-04-18]),
            "place_of_supply" => "Maharashtra (27)",
            "client_name" => "Northwind Traders",
            "client_gstin" => "27AAACN1234C1ZP",
            "client_state" => "Maharashtra (27)",
            "client_billing_address" => "14 Harbour Road\nColaba",
            "client_city" => "Mumbai",
            "client_pincode" => "400002",
            "items" => %{"0" => item}
          },
          Map.delete(attrs, "status")
        )
      )

    # Status is set by the application, never through create_invoice/1.
    case attrs do
      %{"status" => status} -> Repo.update!(Ecto.Changeset.change(invoice, status: status))
      _no_status -> invoice
    end
  end

  # The tree, so assertions are about structure rather than about a string that
  # happens to contain the right characters somewhere.
  defp tree(invoice) do
    {:ok, xml} = EInvoice.xml_for(invoice)
    {:ok, parsed} = Saxy.SimpleForm.parse_string(xml)
    parsed
  end

  defp text(tree, path), do: tree |> at(path) |> content()

  defp at({_name, _attrs, children}, [step | rest]) do
    children
    |> Enum.filter(&match?({n, _, _} when is_binary(n), &1))
    |> Enum.find(fn {name, _attrs, _kids} -> name == step end)
    |> case do
      nil -> nil
      found -> at(found, rest)
    end
  end

  defp at(node, []), do: node

  defp content(nil), do: nil

  defp content({_name, _attrs, children}),
    do: children |> Enum.filter(&is_binary/1) |> Enum.join()

  defp names({_name, _attrs, children}) do
    for {name, _attrs, _kids} <- children, is_binary(name), do: name
  end

  defp all_names(node), do: node |> flatten() |> Enum.uniq()

  defp flatten({name, _attrs, children}) when is_binary(name) do
    [name | Enum.flat_map(children, &flatten/1)]
  end

  defp flatten(_other), do: []

  # Three lines of 555.61 at 18%: each half rounds on its own to 50.00.
  defp three_lines(attrs \\ %{}) do
    line = %{
      "description" => "Design retainer",
      "hsn_sac" => "998311",
      "quantity" => "1",
      "unit" => "Nos",
      "rate" => "555.61",
      "tax_rate" => "18"
    }

    invoice(Map.put(attrs, "items", %{"0" => line, "1" => line, "2" => line}))
  end

  # A buyer abroad: no GSTIN, no Indian PIN, and a place of supply outside
  # Maharashtra, so the ₹1,000 line carries ₹180 IGST.
  defp export(attrs \\ %{}, item_attrs \\ %{}) do
    invoice(
      Map.merge(
        %{
          "invoice_type" => "Export Invoice",
          "client_gstin" => nil,
          "place_of_supply" => "Other Territory (97)",
          "client_state" => nil,
          "client_billing_address" => "500 Market Street\nSan Francisco, CA",
          "client_city" => "San Francisco",
          "client_pincode" => "94105"
        },
        attrs
      ),
      item_attrs
    )
  end

  defp item_nodes(tree) do
    {_name, _attrs, children} = at(tree, ["ItemList"])
    for {"Item", _attrs, _kids} = item <- children, do: item
  end

  defp sum(items, field) do
    items |> Enum.map(&Decimal.new(text(&1, [field]))) |> Enum.reduce(&Decimal.add/2)
  end

  describe "the document" do
    test "carries the schema's own shape" do
      tree = tree(invoice())

      assert {"Invoice", _attrs, _children} = tree

      assert names(tree) == [
               "Version",
               "TranDtls",
               "DocDtls",
               "SellerDtls",
               "BuyerDtls",
               "ItemList",
               "ValDtls"
             ]

      assert text(tree, ["Version"]) == "1.1"
    end

    # Guards against a fabricated IRN or an unsigned QR.
    test "carries no IRN, acknowledgement or QR code" do
      names = all_names(tree(invoice()))

      for forged <- ~w(Irn AckNo AckDt SignedInvoice SignedQRCode QRCodeUrl) do
        refute forged in names, "the export emitted #{forged}, which only the IRP can issue"
      end
    end

    test "says in the file that it is not a registered e-invoice" do
      {:ok, xml} = EInvoice.xml_for(invoice())

      assert xml =~ "NOT a registered e-invoice"
      assert xml =~ "no IRN"
    end
  end

  describe "the parties" do
    test "odd-paisa item totals agree with stored invoice heads" do
      invoice = invoice(%{}, %{"quantity" => "1", "rate" => "555.61", "tax_rate" => "18"})
      parsed = tree(invoice)
      assert text(parsed, ["ItemList", "Item", "CgstAmt"]) == "50.00"
      assert text(parsed, ["ItemList", "Item", "SgstAmt"]) == "50.00"
      assert text(parsed, ["ItemList", "Item", "TotItemVal"]) == "655.61"
      assert text(parsed, ["ValDtls", "CgstVal"]) == "50.00"

      old = Repo.update!(Ecto.Changeset.change(invoice, sgst_amount: 5_001))
      parsed = tree(old)
      assert text(parsed, ["ItemList", "Item", "SgstAmt"]) == "50.01"
      assert text(parsed, ["ItemList", "Item", "TotItemVal"]) == "655.62"
      assert text(parsed, ["ValDtls", "SgstVal"]) == "50.01"
    end

    test "every line splits evenly and the lines add up to the invoice" do
      parsed = tree(three_lines())
      items = item_nodes(parsed)

      assert length(items) == 3

      for item <- items do
        assert text(item, ["CgstAmt"]) == "50.00"
        assert text(item, ["SgstAmt"]) == "50.00"
      end

      assert Decimal.equal?(sum(items, "CgstAmt"), text(parsed, ["ValDtls", "CgstVal"]))
      assert Decimal.equal?(sum(items, "SgstAmt"), text(parsed, ["ValDtls", "SgstVal"]))
    end

    # Saved before each half was rounded on its own: 300.03 halved into
    # 150.01 and 150.02.
    test "an older invoice's rounding paise go on its last line" do
      old =
        Repo.update!(
          Ecto.Changeset.change(three_lines(), cgst_amount: 15_001, sgst_amount: 15_002)
        )

      parsed = tree(old)
      items = item_nodes(parsed)

      assert Enum.map(items, &text(&1, ["CgstAmt"])) == ["50.00", "50.00", "50.01"]
      assert Enum.map(items, &text(&1, ["SgstAmt"])) == ["50.00", "50.00", "50.02"]
      assert Decimal.equal?(sum(items, "CgstAmt"), text(parsed, ["ValDtls", "CgstVal"]))
      assert Decimal.equal?(sum(items, "SgstAmt"), text(parsed, ["ValDtls", "SgstVal"]))
    end

    test "a buyer with a GSTIN is B2B and carries it" do
      tree = tree(invoice())

      assert text(tree, ["TranDtls", "SupTyp"]) == "B2B"
      assert text(tree, ["BuyerDtls", "Gstin"]) == "27AAACN1234C1ZP"
    end

    test "domestic consumers cannot request an IRN" do
      invoice = invoice(%{"client_gstin" => nil})
      assert {:error, problems} = EInvoice.xml_for(invoice)
      assert Enum.any?(problems, &String.contains?(&1, "B2C"))
      assert {:error, {:einvoice_ineligible, message}} = Invoices.queue_einvoice(invoice)
      assert message =~ "B2C"
    end

    # Exports do need an IRN; calling one B2C would tell the user it needs none.
    test "an export without a GSTIN can request an IRN, by either marker" do
      for attrs <- [%{}, %{"invoice_type" => "Tax Invoice", "export_type" => "EXPORT_WITH_PAY"}] do
        invoice = export(attrs)

        assert EInvoice.eligible?(invoice)
        assert {:ok, _xml} = EInvoice.xml_for(invoice)
        assert {:ok, :queued} = Invoices.queue_einvoice(invoice)
      end
    end

    test "to_json/1 emits export SupTyp, foreign BuyerDetails, and ExpDetails for exports" do
      expwp =
        invoice(%{
          "client_gstin" => nil,
          "export_type" => "EXPORT_WITH_PAY",
          "currency" => "USD",
          "exchange_rate" => "82.50"
        })

      json_wp = EInvoice.to_json(expwp)
      assert json_wp["TranDetails"]["SupTyp"] == "EXPWP"
      assert json_wp["BuyerDetails"]["Gstin"] == "URP"
      assert json_wp["BuyerDetails"]["Pos"] == "96"
      assert json_wp["BuyerDetails"]["Stcd"] == "96"
      assert json_wp["BuyerDetails"]["Pin"] == 999_999
      assert json_wp["ExpDetails"] == %{"ForCur" => "USD", "RefClm" => "Y"}

      expwop =
        invoice(%{
          "client_gstin" => nil,
          "export_type" => "EXPORT_WITHOUT_PAY",
          "currency" => "EUR",
          "exchange_rate" => "90.00"
        })

      json_wop = EInvoice.to_json(expwop)
      assert json_wop["TranDetails"]["SupTyp"] == "EXPWOP"
      assert json_wop["BuyerDetails"]["Gstin"] == "URP"
      assert json_wop["ExpDetails"] == %{"ForCur" => "EUR", "RefClm" => "N"}
    end

    test "the seller comes from the organisation, split into its parts" do
      tree = tree(invoice())

      assert text(tree, ["SellerDtls", "Gstin"]) == "27AABCA1234A1Z5"
      assert text(tree, ["SellerDtls", "LglNm"]) == "Acme Traders Private Limited"
      assert text(tree, ["SellerDtls", "Addr1"]) == "221B Example Street"
      assert text(tree, ["SellerDtls", "Addr2"]) == "Andheri East"
      assert text(tree, ["SellerDtls", "Loc"]) == "Mumbai"
      assert text(tree, ["SellerDtls", "Pin"]) == "400001"
      assert text(tree, ["SellerDtls", "Stcd"]) == "27"
    end

    test "state codes are the two digits out of the state label" do
      tree = tree(invoice())

      assert text(tree, ["BuyerDtls", "Pos"]) == "27"
      assert text(tree, ["BuyerDtls", "Stcd"]) == "27"
    end
  end

  describe "the figures" do
    test "an intra-state supply splits into CGST and SGST" do
      tree = tree(invoice())

      assert text(tree, ["ValDtls", "CgstVal"]) == "90.00"
      assert text(tree, ["ValDtls", "SgstVal"]) == "90.00"
      assert text(tree, ["ValDtls", "IgstVal"]) == "0.00"

      item = at(tree, ["ItemList", "Item"])
      assert content(at(item, ["CgstAmt"])) == "90.00"
      assert content(at(item, ["IgstAmt"])) == "0.00"
    end

    test "an inter-state supply is all IGST" do
      tree =
        tree(
          invoice(%{"place_of_supply" => "Karnataka (29)", "client_state" => "Karnataka (29)"})
        )

      assert text(tree, ["ValDtls", "IgstVal"]) == "180.00"
      assert text(tree, ["ValDtls", "CgstVal"]) == "0.00"
      assert text(tree, ["ValDtls", "SgstVal"]) == "0.00"

      item = at(tree, ["ItemList", "Item"])
      assert content(at(item, ["IgstAmt"])) == "180.00"
      assert content(at(item, ["CgstAmt"])) == "0.00"
    end

    test "the parts add up to the total" do
      tree = tree(invoice())
      number = fn field -> tree |> text(["ValDtls", field]) |> String.to_float() end

      sum =
        ~w(AssVal CgstVal SgstVal IgstVal CesVal RndOffAmt)
        |> Enum.map(number)
        |> Enum.sum()

      assert Float.round(sum, 2) == number.("TotInvVal")
    end

    test "amounts carry two decimals" do
      tree = tree(invoice())

      for field <- ~w(AssVal CgstVal TotInvVal) do
        assert tree |> text(["ValDtls", field]) |> String.contains?("."),
               "#{field} was not written as a decimal"
      end
    end

    test "a fractional quantity, paise and the round off all reach the file" do
      # 2.5 × ₹99.99 = ₹249.98; 18% GST = ₹45.00; ₹294.98 rounds to ₹295.
      tree = tree(invoice(%{}, %{"quantity" => "2.5", "rate" => "99.99"}))
      item = at(tree, ["ItemList", "Item"])

      assert content(at(item, ["Qty"])) == "2.500"
      assert content(at(item, ["UnitPrice"])) == "99.99"
      assert text(tree, ["ValDtls", "AssVal"]) == "249.98"
      assert text(tree, ["ValDtls", "RndOffAmt"]) == "0.02"
      assert text(tree, ["ValDtls", "TotInvVal"]) == "295.00"
    end

    test "the IRP JSON carries rupees, not the stored paise" do
      invoice =
        invoice(%{}, %{"quantity" => "2.5", "rate" => "99.99"})
        |> QuantumBilling.Repo.preload(:items)

      json = EInvoice.to_json(invoice)
      [item] = json["ItemList"]

      assert item["Qty"] == 2.5
      assert item["UnitPrice"] == 99.99
      assert json["ValDetails"]["AssVal"] == 249.98
      assert json["ValDetails"]["RndOffAmt"] == 0.02
      assert json["ValDetails"]["TotInvVal"] == 295.0
    end

    test "a SAC marks the line as a service, an HSN as goods" do
      service = tree(invoice()) |> at(["ItemList", "Item", "IsServc"]) |> content()

      goods =
        invoice(%{}, %{"hsn_sac" => "847130"})
        |> tree()
        |> at(["ItemList", "Item", "IsServc"])
        |> content()

      assert service == "Y"
      assert goods == "N"
    end

    test "the unit is the schema's code, not the form's label" do
      assert tree(invoice()) |> at(["ItemList", "Item", "Unit"]) |> content() == "HRS"
    end

    test "the date is written the way the schema asks" do
      assert text(tree(invoice()), ["DocDtls", "Dt"]) == "18/04/2026"
    end
  end

  describe "exports" do
    test "the buyer abroad is unregistered, in Other Countries, at the IRP's PIN" do
      tree = tree(export())

      assert text(tree, ["DocDtls", "Typ"]) == "INV"
      assert text(tree, ["BuyerDtls", "Gstin"]) == "URP"
      assert text(tree, ["BuyerDtls", "Pos"]) == "96"
      assert text(tree, ["BuyerDtls", "Stcd"]) == "96"
      assert text(tree, ["BuyerDtls", "Pin"]) == "999999"
      assert text(tree, ["BuyerDtls", "Loc"]) == "San Francisco"
      assert text(tree, ["BuyerDtls", "Addr1"]) == "500 Market Street"

      # The IRP's 999999 stands in for a PIN abroad, so none is needed.
      assert {:ok, _xml} = EInvoice.xml_for(export(%{"client_pincode" => nil}))
    end

    test "with IGST paid it is EXPWP and claims the refund; under a LUT, EXPWOP" do
      paid = tree(export())
      assert text(paid, ["TranDtls", "SupTyp"]) == "EXPWP"
      assert text(paid, ["ValDtls", "IgstVal"]) == "180.00"
      assert text(paid, ["ExpDtls", "RefClm"]) == "Y"
      # A rupee export names no foreign currency.
      assert names(at(paid, ["ExpDtls"])) == ["RefClm"]

      for attrs <- [%{}, %{"export_type" => "EXPORT_WITHOUT_PAY"}] do
        lut = tree(export(attrs, %{"tax_rate" => "0"}))
        assert text(lut, ["TranDtls", "SupTyp"]) == "EXPWOP"
        assert text(lut, ["ValDtls", "IgstVal"]) == "0.00"
        assert text(lut, ["ExpDtls", "RefClm"]) == "N"
      end
    end

    test "comes after the totals, as the schema orders it" do
      assert tree(export()) |> names() |> Enum.take(-2) == ["ValDtls", "ExpDtls"]
      refute "ExpDtls" in names(tree(invoice()))
    end

    # USD 1,000 + 18% IGST = USD 1,180, at ₹83.25.
    test "a foreign-currency export is reported in rupees at its exchange rate" do
      invoice = export(%{"currency" => "USD", "exchange_rate" => "83.25"})
      tree = tree(invoice)
      item = at(tree, ["ItemList", "Item"])

      assert content(at(item, ["UnitPrice"])) == "41625.00"
      assert content(at(item, ["AssAmt"])) == "83250.00"
      assert content(at(item, ["IgstAmt"])) == "14985.00"
      assert content(at(item, ["TotItemVal"])) == "98235.00"
      assert text(tree, ["ValDtls", "AssVal"]) == "83250.00"
      assert text(tree, ["ValDtls", "IgstVal"]) == "14985.00"
      assert text(tree, ["ValDtls", "TotInvVal"]) == "98235.00"
      assert text(tree, ["ValDtls", "TotInvValFc"]) == "1180.00"
      assert text(tree, ["ExpDtls", "ForCur"]) == "USD"

      json = EInvoice.to_json(invoice)
      assert json["ValDetails"]["AssVal"] == 83_250.0
      assert json["ValDetails"]["TotInvVal"] == 98_235.0
      assert json["ValDetails"]["TotInvValFc"] == 1180.0
      assert [%{"UnitPrice" => 41_625.0, "TotAmt" => 83_250.0}] = json["ItemList"]
      assert json["ExpDetails"] == %{"ForCur" => "USD", "RefClm" => "Y"}
    end

    # Three lines of USD 555.61 at ₹83.3333: each converts with a rounding
    # paisa the total doesn't have, and USD 1,966.86 rounds to USD 1,967.
    test "the converted lines and round-off still add up to the converted total" do
      line = %{
        "description" => "Design retainer",
        "hsn_sac" => "998311",
        "quantity" => "1",
        "unit" => "Nos",
        "rate" => "555.61",
        "tax_rate" => "18"
      }

      tree =
        tree(
          export(%{
            "currency" => "USD",
            "exchange_rate" => "83.3333",
            "items" => %{"0" => line, "1" => line, "2" => line}
          })
        )

      items = item_nodes(tree)
      value = &Decimal.new(text(tree, ["ValDtls", &1]))

      assert Decimal.equal?(sum(items, "AssAmt"), value.("AssVal"))
      assert Decimal.equal?(sum(items, "IgstAmt"), value.("IgstVal"))

      assert Decimal.equal?(
               sum(items, "TotItemVal") |> Decimal.add(value.("RndOffAmt")),
               value.("TotInvVal")
             )

      # USD 1,967 at ₹83.3333.
      assert text(tree, ["ValDtls", "TotInvVal"]) == "163916.60"
      assert text(tree, ["ValDtls", "RndOffAmt"]) == "11.67"
    end

    # The rule GSTR-1 files it under: a buyer with a GSTIN is in India (an SEZ
    # unit, say), so an export type doesn't make the invoice an export.
    test "a buyer with a GSTIN stays B2B, whatever the export type" do
      invoice = invoice(%{"export_type" => "EXPORT_WITHOUT_PAY"})
      tree = tree(invoice)

      assert text(tree, ["TranDtls", "SupTyp"]) == "B2B"
      assert text(tree, ["BuyerDtls", "Gstin"]) == "27AAACN1234C1ZP"
      refute "ExpDtls" in names(tree)

      json = EInvoice.to_json(invoice)
      assert json["TranDetails"]["SupTyp"] == "B2B"
      assert json["BuyerDetails"]["Gstin"] == "27AAACN1234C1ZP"
      refute Map.has_key?(json, "ExpDetails")
    end

    test "is refused when it charges CGST/SGST, which an export never carries" do
      assert {:error, problems} =
               EInvoice.xml_for(export(%{"place_of_supply" => "Maharashtra (27)"}))

      assert Enum.any?(problems, &(&1 =~ "charges CGST/SGST"))
    end

    test "is refused when marked as under a LUT but charging IGST" do
      assert {:error, problems} =
               EInvoice.xml_for(export(%{"export_type" => "EXPORT_WITHOUT_PAY"}))

      assert Enum.any?(problems, &(&1 =~ "without payment of tax"))
    end

    # 1 is the column's default, so nobody set a rate for USD.
    test "is refused in a foreign currency at the default exchange rate" do
      assert {:error, problems} = EInvoice.xml_for(export(%{"currency" => "USD"}))
      assert Enum.any?(problems, &(&1 =~ "USD at the default exchange rate of 1"))
    end
  end

  describe "escaping" do
    # `Saxy.encode!/2` emits a bare binary child unescaped, so this is what
    # catches a value being passed as a string rather than a character node.
    test "markup characters in a name survive the round trip" do
      name = ~s(Smith & Sons <"Exports"> Ltd)

      assert text(tree(invoice(%{"client_name" => name})), ["BuyerDtls", "LglNm"]) == name
    end
  end

  describe "refusing to export" do
    test "a document type the schema cannot describe" do
      assert {:error, problems} = EInvoice.xml_for(invoice(%{"invoice_type" => "Bill of Supply"}))
      assert Enum.any?(problems, &(&1 =~ "Bill of Supply"))
    end

    test "a cancelled invoice" do
      assert {:error, problems} = EInvoice.xml_for(invoice(%{"status" => "Cancelled"}))
      assert Enum.any?(problems, &(&1 =~ "cancelled"))
    end

    test "an invalid buyer GSTIN" do
      assert {:error, problems} = EInvoice.xml_for(invoice(%{"client_gstin" => "NOTAGSTIN"}))
      assert Enum.any?(problems, &(&1 =~ "client's GSTIN"))
    end

    # The likeliest real failure: HSN is optional on a line item here and
    # mandatory in the schema.
    test "a line with no HSN, naming the line and where to find one" do
      assert {:error, problems} = EInvoice.xml_for(invoice(%{}, %{"hsn_sac" => nil}))

      message = Enum.find(problems, &(&1 =~ "HSN"))
      assert message =~ "line 1"
      assert message =~ "HSN Finder"
    end

    test "a missing seller PIN, pointing at where to set it" do
      {:ok, _organization} =
        Settings.get_organization()
        |> Ecto.Changeset.change(%{pincode: nil})
        |> Repo.update()

      assert {:error, problems} = EInvoice.xml_for(invoice())
      assert Enum.any?(problems, &(&1 =~ "PIN code" and &1 =~ "Settings"))
    end

    # More than a paisa a line is not rounding; hiding it on the last line
    # would send a wrong line to the IRP.
    test "lines whose tax does not add up to the invoice's" do
      wrong = Repo.update!(Ecto.Changeset.change(three_lines(), sgst_amount: 25_000))

      assert {:error, problems} = EInvoice.xml_for(wrong)
      assert Enum.any?(problems, &(&1 =~ "does not add up"))
    end

    test "a missing client city" do
      assert {:error, problems} = EInvoice.xml_for(invoice(%{"client_city" => nil}))
      assert Enum.any?(problems, &(&1 =~ "client's city"))
    end

    # Every problem at once, so a user fixes them in one pass rather than
    # discovering them one download at a time.
    test "reports every problem together" do
      {:ok, _organization} =
        Settings.get_organization()
        |> Ecto.Changeset.change(%{pincode: nil, city: nil})
        |> Repo.update()

      assert {:error, problems} = EInvoice.xml_for(invoice(%{}, %{"hsn_sac" => nil}))
      assert length(problems) >= 3
    end
  end

  describe "the GSTIN a live IRN is requested under" do
    test "is the one saved on the invoice, when Settings still holds it", %{
      organization: organization
    } do
      assert {:ok, "27AABCA1234A1Z5"} = EInvoice.registration_gstin(invoice(), organization)
    end

    test "is refused when the invoice was issued without one", %{organization: organization} do
      for gstin <- [nil, "", "NOT-A-GSTIN"] do
        invoice = %{invoice() | company_gstin: gstin}
        assert {:error, message} = EInvoice.registration_gstin(invoice, organization)
        assert message =~ "issued without your GSTIN"
      end
    end

    test "is refused when Settings now holds a different GSTIN", %{organization: organization} do
      invoice = %{invoice() | company_gstin: "29AAACI4166L1ZB"}

      assert {:error, message} = EInvoice.registration_gstin(invoice, organization)
      assert message =~ "issued under GSTIN 29AAACI4166L1ZB"
      assert message =~ "now 27AABCA1234A1Z5"
    end
  end

  describe "requesting an IRN in live mode" do
    setup do
      saved = Map.new(~w(IRP_CLIENT_ID IRP_CLIENT_SECRET IRP_SANDBOX), &{&1, System.get_env(&1)})

      on_exit(fn ->
        Enum.each(saved, fn
          {key, nil} -> System.delete_env(key)
          {key, value} -> System.put_env(key, value)
        end)
      end)

      System.put_env("IRP_CLIENT_ID", "id")
      System.put_env("IRP_CLIENT_SECRET", "secret")
      System.put_env("IRP_SANDBOX", "false")

      Req.Test.stub(QuantumBilling.EInvoice.IRPClient, fn _conn ->
        flunk("no request should reach the IRP")
      end)

      :ok
    end

    # Oban runs inline here, so a queued job would have run and marked the
    # invoice "E-Invoice Failed"; an unchanged status means nothing was queued.
    test "an invoice issued without a GSTIN is refused before anything is queued" do
      invoice = Repo.update!(Ecto.Changeset.change(invoice(), company_gstin: nil))

      assert {:error, {:einvoice_ineligible, message}} = Invoices.queue_einvoice(invoice)
      assert message =~ "issued without your GSTIN"
      assert Repo.reload!(invoice).status == invoice.status
    end
  end
end
