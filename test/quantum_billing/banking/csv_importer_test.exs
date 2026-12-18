defmodule QuantumBilling.Banking.CsvImporterTest do
  use QuantumBilling.DataCase, async: true

  alias QuantumBilling.Accounts.Scope
  alias QuantumBilling.AccountsFixtures
  alias QuantumBilling.Banking
  alias QuantumBilling.Banking.CsvImporter
  alias QuantumBilling.Businesses

  defp owner_scope do
    user = AccountsFixtures.owner_fixture()
    business = Businesses.default!()
    membership = Businesses.get_membership(user, business.id)

    user
    |> Scope.for_user()
    |> Scope.put_membership(membership)
  end

  defp staff_scope do
    user = AccountsFixtures.user_fixture()
    business = Businesses.default!()
    membership = Businesses.get_membership(user, business.id)

    user
    |> Scope.for_user()
    |> Scope.put_membership(membership)
  end

  @default_mapping %{
    transaction_date: "Date",
    description: "Description",
    reference: "Ref",
    debit: "Debit",
    credit: "Credit",
    currency: "Currency"
  }

  @statement_attrs %{
    filename: "hdfc-march.csv",
    bank_name: "HDFC Bank",
    account_last4: "4321",
    account_label: "HDFC Operating",
    currency: "INR"
  }

  describe "parse_headers/2" do
    test "extracts headers, sample rows, and total row count" do
      csv = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,NEFT Acme Corp,UTR1,,1180.00,INR
      2026-03-02,Bank Fee,FEE1,25.50,,INR
      """

      assert {:ok, info} = CsvImporter.parse_headers(csv)
      assert info.headers == ["Date", "Description", "Ref", "Debit", "Credit", "Currency"]
      assert info.total_rows == 2
      assert length(info.sample_rows) == 2
    end
  end

  describe "parse/3 valid imports and normalization" do
    test "parses valid CSV with debit/credit rows, commas, BOM, and 3-decimal currencies" do
      csv =
        <<0xEF, 0xBB, 0xBF>> <>
          """
          Date,Description,Ref,Debit,Credit,Currency
          2026-03-01,"NEFT  Acme   Corp",  UTR-001 ,"0.00","1,25,000.50",inr
          15/03/2026,"Bank\tCharges","",250.75,"",INR
          """

      assert {:ok, parsed} = CsvImporter.parse(csv, @default_mapping)
      assert parsed.total_rows == 2
      assert parsed.currency == "INR"

      [credit_tx, debit_tx] = parsed.transactions

      assert credit_tx == %{
               transaction_date: ~D[2026-03-01],
               description: "NEFT Acme Corp",
               reference: "UTR-001",
               amount: 12_500_050,
               direction: "credit",
               currency: "INR"
             }

      assert debit_tx == %{
               transaction_date: ~D[2026-03-15],
               description: "Bank Charges",
               reference: nil,
               amount: 25_075,
               direction: "debit",
               currency: "INR"
             }
    end

    test "supports 3-decimal currencies (KWD, BHD, OMR) without floating-point rounding and rejects 4 decimals" do
      for code <- ["KWD", "BHD", "OMR"] do
        csv = """
        Date,Description,Ref,Debit,Credit,Currency
        2026-03-10,Wire Transfer,#{code}-1,,12.345,#{code}
        """

        assert {:ok, parsed} = CsvImporter.parse(csv, @default_mapping)
        assert [%{amount: 12_345, direction: "credit", currency: ^code}] = parsed.transactions

        bad_csv = """
        Date,Description,Ref,Debit,Credit,Currency
        2026-03-10,Precision Overflow,#{code}-2,,12.3456,#{code}
        """

        assert {:error, %{type: :invalid_rows, errors: [%{field: :credit}]}} =
                 CsvImporter.parse(bad_csv, @default_mapping)
      end
    end

    test "handles quoted delimiters, embedded newlines, escaped quotes, and header normalization" do
      csv =
        "\"Transaction\n  Date\";\"Description, (Notes)\";\"Ref\tCode\";\"Debit\";\"Credit\";\"Currency\"\r\n" <>
          "2026-03-10;\"Payment from \"\"Acme, Inc.\"\"\nLine 2\";\"UTR;99\";;1250.50;INR\r\n"

      mapping = %{
        transaction_date: "Transaction Date",
        description: "Description, (Notes)",
        reference: "Ref Code",
        debit: "Debit",
        credit: "Credit",
        currency: "Currency"
      }

      assert {:ok, parsed} = CsvImporter.parse(csv, mapping)

      assert parsed.headers == [
               "Transaction Date",
               "Description, (Notes)",
               "Ref Code",
               "Debit",
               "Credit",
               "Currency"
             ]

      assert [
               %{
                 transaction_date: ~D[2026-03-10],
                 description: "Payment from \"Acme, Inc.\" Line 2",
                 reference: "UTR;99",
                 amount: 125_050,
                 direction: "credit",
                 currency: "INR"
               }
             ] = parsed.transactions
    end

    test "decodes UTF-16 LE and UTF-16 BE CSVs and rejects invalid byte sequences" do
      csv_body =
        "Date,Description,Ref,Debit,Credit,Currency\n2026-03-10,UTF16 Payment,R1,,500.00,INR\n"

      utf16_le =
        <<0xFF, 0xFE>> <> :unicode.characters_to_binary(csv_body, :utf8, {:utf16, :little})

      utf16_be = <<0xFE, 0xFF>> <> :unicode.characters_to_binary(csv_body, :utf8, {:utf16, :big})

      for payload <- [utf16_le, utf16_be] do
        assert {:ok, parsed} = CsvImporter.parse(payload, @default_mapping)
        assert [%{amount: 50_000, description: "UTF16 Payment"}] = parsed.transactions
      end

      invalid_bytes = <<0xFF, 0x00, 0xFE, 0x80>>

      assert {:error, %{type: :invalid_encoding}} =
               CsvImporter.parse(invalid_bytes, @default_mapping)
    end

    test "supports 0-based integer column index mappings" do
      csv = """
      Date,Description,Debit,Credit,Currency
      2026-03-10,Payment,0,500.00,INR
      """

      mapping = %{
        transaction_date: 0,
        description: 1,
        debit: 2,
        credit: 3,
        currency: 4
      }

      assert {:ok, parsed} = CsvImporter.parse(csv, mapping)
      assert [%{amount: 50_000, direction: "credit", reference: nil}] = parsed.transactions
    end
  end

  describe "parse/3 column mapping validation" do
    test "rejects missing required mappings" do
      csv = """
      Date,Description,Debit,Credit,Currency
      2026-03-01,Test,,100.00,INR
      """

      assert {:error, %{type: :invalid_mapping, missing: missing}} =
               CsvImporter.parse(csv, %{transaction_date: "Date"})

      assert :description in missing
      assert :debit in missing
      assert :credit in missing
      assert :currency in missing
    end

    test "rejects unknown mapping keys, unknown column names, out-of-bounds indices, and duplicate column assignments" do
      csv = """
      Date,Description,Debit,Credit,Currency
      2026-03-01,Test,,100.00,INR
      """

      assert {:error, %{type: :invalid_mapping, unknown: [:unexpected_key]}} =
               CsvImporter.parse(csv, Map.put(@default_mapping, :unexpected_key, "Date"))

      assert {:error, %{type: :invalid_mapping}} =
               CsvImporter.parse(csv, Map.put(@default_mapping, :debit, "MissingCol"))

      assert {:error, %{type: :invalid_mapping}} =
               CsvImporter.parse(csv, Map.put(@default_mapping, :debit, 99))

      assert {:error, %{type: :invalid_mapping}} =
               CsvImporter.parse(
                 csv,
                 Map.merge(@default_mapping, %{debit: "Credit", credit: "Credit"})
               )
    end
  end

  describe "parse/3 date, currency, and amount validation" do
    test "rejects impossible and invalid dates" do
      for bad_date <- ["2026-02-30", "31/04/2026", "2025-02-29", "not-a-date", ""] do
        csv = """
        Date,Description,Ref,Debit,Credit,Currency
        #{bad_date},Test,R1,,100.00,INR
        """

        assert {:error, %{type: :invalid_rows, errors: [%{field: :transaction_date} | _]}} =
                 CsvImporter.parse(csv, @default_mapping)
      end
    end

    test "rejects unsupported, mixed, non-binary, or mismatched currencies" do
      csv_unsupported = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,Test,R1,,100.00,XYZ
      """

      assert {:error, %{type: :invalid_rows, errors: [%{field: :currency}]}} =
               CsvImporter.parse(csv_unsupported, @default_mapping)

      csv_mismatch = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,Test,R1,,100.00,USD
      """

      assert {:error, %{type: :invalid_rows, errors: [%{field: :currency}]}} =
               CsvImporter.parse(csv_mismatch, @default_mapping, expected_currency: "INR")

      csv_mixed = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,Row 1,R1,,100.00,INR
      2026-03-02,Row 2,R2,,200.00,USD
      """

      assert {:error, %{type: :invalid_rows, errors: [%{row: 3, field: :currency}]}} =
               CsvImporter.parse(csv_mixed, @default_mapping)

      for bad_expected <- [:inr, 123, %{code: "INR"}] do
        assert {:error, %{type: :invalid_currency}} =
                 CsvImporter.parse(csv_mismatch, @default_mapping,
                   expected_currency: bad_expected
                 )
      end
    end

    test "accepts PostgreSQL signed BIGINT maximum and rejects maximum + 1" do
      max_csv = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,Max BigInt,R1,,92233720368547758.07,INR
      """

      assert {:ok, %{transactions: [%{amount: 9_223_372_036_854_775_807}]}} =
               CsvImporter.parse(max_csv, @default_mapping)

      overflow_csv = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,Overflow BigInt,R1,,92233720368547758.08,INR
      """

      assert {:error, %{type: :invalid_rows, errors: [%{field: :credit}]}} =
               CsvImporter.parse(overflow_csv, @default_mapping)
    end

    test "rejects excess decimal precision without silent rounding" do
      csv = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,Precision Overflow,R1,,10.125,INR
      """

      assert {:error, %{type: :invalid_rows, errors: [%{field: :credit}]}} =
               CsvImporter.parse(csv, @default_mapping)
    end

    test "rejects negative, zero, both-positive, and malformed amounts" do
      cases = [
        {"-50.00", "", :debit},
        {"", "(50.00)", :credit},
        {"0.00", "0.00", :amount},
        {"", "", :amount},
        {"10.00", "20.00", :amount},
        {"abc", "", :debit},
        {"", "1e5", :credit}
      ]

      for {debit, credit, expected_field} <- cases do
        csv = """
        Date,Description,Ref,Debit,Credit,Currency
        2026-03-01,Bad Amount,R1,"#{debit}","#{credit}",INR
        """

        assert {:error, %{type: :invalid_rows, errors: [%{field: ^expected_field}]}} =
                 CsvImporter.parse(csv, @default_mapping)
      end
    end
  end

  describe "parse/3 file limits and malformed CSV handling" do
    test "enforces file-size and row-count limits" do
      csv = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,Row 1,R1,,100.00,INR
      2026-03-02,Row 2,R2,,200.00,INR
      """

      assert {:error, %{type: :file_too_large}} =
               CsvImporter.parse(csv, @default_mapping, max_bytes: 20)

      assert {:error, %{type: :too_many_rows}} =
               CsvImporter.parse(csv, @default_mapping, max_rows: 1)
    end

    test "rejects empty files, header-only files, unclosed quotes, and ragged rows" do
      assert {:error, %{type: :empty_file}} = CsvImporter.parse("", @default_mapping)

      header_only = "Date,Description,Ref,Debit,Credit,Currency\n"
      assert {:error, %{type: :no_data_rows}} = CsvImporter.parse(header_only, @default_mapping)

      unclosed_quote = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,"Unclosed,R1,,100.00,INR
      """

      assert {:error, %{type: :malformed_csv}} =
               CsvImporter.parse(unclosed_quote, @default_mapping)

      ragged_row = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,Only Two Columns
      """

      assert {:error, %{type: :invalid_rows, errors: [%{field: :row}]}} =
               CsvImporter.parse(ragged_row, @default_mapping)
    end

    test "never partially accepts valid rows when another row is invalid" do
      csv = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,Valid Row,R1,,100.00,INR
      2026-02-30,Invalid Date Row,R2,,200.00,INR
      """

      assert {:error, %{type: :invalid_rows, errors: [%{row: 3, field: :transaction_date}]}} =
               CsvImporter.parse(csv, @default_mapping)
    end
  end

  describe "import/5 persistence, deduplication, and authorization" do
    test "imports valid CSV, skips overlapping rows on subsequent statement, and enforces owner role" do
      owner = owner_scope()
      staff = staff_scope()

      csv1 = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,NEFT Acme Corp,UTR-1,,1000.00,INR
      2026-03-01,NEFT Acme Corp,UTR-1,,1000.00,INR
      """

      assert {:error, :unauthorized} =
               CsvImporter.import(staff, csv1, @statement_attrs, @default_mapping)

      assert {:ok, stmt1} =
               CsvImporter.import(owner, csv1, @statement_attrs, @default_mapping)

      assert stmt1.total_rows == 2
      assert stmt1.imported_rows == 2
      assert stmt1.duplicate_rows == 0

      # Exact same file for same account is rejected by file_fingerprint uniqueness.
      assert {:error, %Ecto.Changeset{}} =
               CsvImporter.import(owner, csv1, @statement_attrs, @default_mapping)

      # Overlapping CSV with one existing row and one new row.
      csv2 = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,NEFT Acme Corp,UTR-1,,1000.00,INR
      2026-03-05,Bank Fee,FEE-1,50.00,,INR
      """

      assert {:ok, stmt2} =
               CsvImporter.import(
                 owner,
                 csv2,
                 Map.put(@statement_attrs, :filename, "hdfc-march-2.csv"),
                 @default_mapping
               )

      assert stmt2.total_rows == 2
      assert stmt2.imported_rows == 1
      assert stmt2.duplicate_rows == 1

      assert {:ok, txs} = Banking.list_transactions(owner)
      assert length(txs) == 3
    end

    test "authorizes before parsing and rejects mismatched business scope" do
      staff = staff_scope()
      owner = owner_scope()
      mismatched_scope = %{owner | business: %{owner.business | id: -1}}

      malformed_csv = "not,a,\"valid\ncsv"

      assert {:error, :unauthorized} =
               CsvImporter.import(staff, malformed_csv, @statement_attrs, @default_mapping)

      assert {:error, :unauthorized} =
               CsvImporter.import(
                 mismatched_scope,
                 malformed_csv,
                 @statement_attrs,
                 @default_mapping
               )

      assert {:error, :unauthorized} =
               CsvImporter.import(nil, malformed_csv, @statement_attrs, @default_mapping)
    end

    test "rolls back / persists nothing when any row in CSV is invalid" do
      owner = owner_scope()

      bad_csv = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,Valid Row,R1,,100.00,INR
      2026-03-02,Bad Precision,R2,,10.999,INR
      """

      assert {:error, %{type: :invalid_rows}} =
               CsvImporter.import(owner, bad_csv, @statement_attrs, @default_mapping)

      assert {:ok, []} = Banking.list_statements(owner)
      assert {:ok, []} = Banking.list_transactions(owner)
    end

    test "accepts string-keyed statement_attrs without explicit currency" do
      owner = owner_scope()

      csv = """
      Date,Description,Ref,Debit,Credit,Currency
      2026-03-01,NEFT Acme Corp,UTR-STR,,1000.00,INR
      """

      assert {:ok, stmt} =
               CsvImporter.import(
                 owner,
                 csv,
                 %{"filename" => "string-keys.csv"},
                 @default_mapping
               )

      assert stmt.filename == "string-keys.csv"
      assert stmt.currency == "INR"
      assert stmt.imported_rows == 1
    end
  end
end
