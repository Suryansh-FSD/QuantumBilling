defmodule QuantumBilling.BankingTest do
  use QuantumBilling.DataCase, async: true

  alias QuantumBilling.Accounts.Scope
  alias QuantumBilling.AccountsFixtures
  alias QuantumBilling.Audit
  alias QuantumBilling.Banking
  alias QuantumBilling.Banking.BankStatement
  alias QuantumBilling.Banking.BankTransaction
  alias QuantumBilling.Businesses
  alias QuantumBilling.Invoices
  alias QuantumBilling.Invoices.Invoice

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

  defp invoice_fixture(attrs \\ %{}) do
    Repo.insert!(
      struct(
        Invoice,
        Map.merge(
          %{
            invoice_number: "INV-#{System.unique_integer([:positive])}",
            invoice_date: ~D[2026-03-01],
            place_of_supply: "Maharashtra (27)",
            client_name: "Acme Corp",
            grand_total: 118_000,
            currency: "INR"
          },
          attrs
        )
      )
    )
  end

  defp statement_attrs(attrs \\ %{}) do
    Map.merge(
      %{
        filename: "hdfc-march.csv",
        account_label: "HDFC Operating",
        account_last4: "4321",
        bank_name: "HDFC Bank",
        currency: "INR"
      },
      attrs
    )
  end

  defp statement_trusted(attrs \\ %{}) do
    Map.merge(
      %{
        file_fingerprint: BankStatement.file_fingerprint("stmt-#{System.unique_integer()}"),
        imported_at: DateTime.utc_now(:second)
      },
      attrs
    )
  end

  defp tx_attrs(attrs \\ %{}) do
    Map.merge(
      %{
        transaction_date: ~D[2026-03-10],
        description: "NEFT-CR-ACME CORP",
        reference: "UTR123456",
        amount: 118_000,
        direction: "credit",
        currency: "INR"
      },
      attrs
    )
  end

  describe "BankStatement.changeset/3" do
    test "accepts valid attributes, derives account_key, and normalizes currency" do
      cs = BankStatement.changeset(%BankStatement{}, statement_attrs(), statement_trusted())
      assert cs.valid?
      assert get_field(cs, :currency) == "INR"
      assert get_change(cs, :account_key) == "hdfc bank:4321"
    end

    test "accepts 3-decimal supported currencies like KWD" do
      cs =
        BankStatement.changeset(
          %BankStatement{},
          statement_attrs(%{currency: "kwd"}),
          statement_trusted()
        )

      assert cs.valid?
      assert get_change(cs, :currency) == "KWD"
    end

    test "rejects missing required fields and unsupported currency" do
      cs = BankStatement.changeset(%BankStatement{}, %{filename: "", currency: "XYZ"}, %{})
      refute cs.valid?
      errors = errors_on(cs)
      assert errors[:filename]
      assert errors[:currency]
      assert errors[:file_fingerprint]
      assert errors[:imported_at]
    end

    test "rejects invalid statement status" do
      cs =
        BankStatement.changeset(
          %BankStatement{},
          statement_attrs(),
          statement_trusted(%{status: "unknown"})
        )

      refute cs.valid?
      assert errors_on(cs)[:status]
    end

    test "requires both bank_name and account_last4 for account_key and ignores mutable account_label" do
      for partial_attrs <- [
            %{filename: "stmt.csv", account_label: "Mutable Label", currency: "INR"},
            %{filename: "stmt.csv", account_last4: "4321", currency: "INR"},
            %{filename: "stmt.csv", bank_name: "HDFC Bank", currency: "INR"}
          ] do
        cs = BankStatement.changeset(%BankStatement{}, partial_attrs, statement_trusted())
        assert cs.valid?
        assert get_field(cs, :account_key) == ""
      end

      cs_with_both =
        BankStatement.changeset(
          %BankStatement{},
          %{
            filename: "stmt.csv",
            bank_name: "HDFC Bank",
            account_last4: "4321",
            account_label: "Renamed Label",
            currency: "INR"
          },
          statement_trusted()
        )

      assert cs_with_both.valid?
      assert get_field(cs_with_both, :account_key) == "hdfc bank:4321"
    end

    test "rejects invalid account_last4 and negative counts" do
      cs =
        BankStatement.changeset(
          %BankStatement{},
          statement_attrs(%{account_last4: "12345"}),
          statement_trusted(%{total_rows: -1})
        )

      refute cs.valid?
      errors = errors_on(cs)
      assert errors[:account_last4]
      assert errors[:total_rows]
    end

    test "ignores server-controlled fields in untrusted attrs" do
      cs =
        BankStatement.changeset(
          %BankStatement{},
          statement_attrs(%{status: "reconciled", file_fingerprint: "forged", account_key: "bad"}),
          statement_trusted()
        )

      assert cs.valid?
      assert get_field(cs, :status) == "imported"
      assert get_field(cs, :account_key) == "hdfc bank:4321"
      refute get_change(cs, :file_fingerprint) == "forged"
    end

    test "scopes file_fingerprint uniqueness by account_key" do
      scope = owner_scope()
      fp = BankStatement.file_fingerprint("same-file")

      assert {:ok, _} =
               Banking.create_statement(
                 scope,
                 statement_attrs(%{bank_name: "HDFC Bank", account_last4: "4321"}),
                 %{file_fingerprint: fp}
               )

      # Same account + same file is rejected.
      assert {:error, cs} =
               Banking.create_statement(
                 scope,
                 statement_attrs(%{bank_name: "HDFC Bank", account_last4: "4321"}),
                 %{file_fingerprint: fp}
               )

      assert errors_on(cs)[:account_key] || errors_on(cs)[:file_fingerprint]

      # Different account identity + same file is allowed.
      assert {:ok, _} =
               Banking.create_statement(
                 scope,
                 statement_attrs(%{bank_name: "ICICI Bank", account_last4: "9999"}),
                 %{file_fingerprint: fp}
               )
    end
  end

  describe "BankTransaction.changeset/3 and match consistency" do
    setup do
      scope = owner_scope()

      {:ok, statement} =
        Banking.create_statement(scope, statement_attrs(), statement_trusted())

      %{scope: scope, statement: statement}
    end

    test "accepts valid credit and debit transactions", %{statement: statement} do
      for dir <- ["credit", "debit"] do
        attrs = tx_attrs(%{direction: dir})

        cs =
          BankTransaction.changeset(%BankTransaction{}, attrs, %{
            bank_statement_id: statement.id,
            row_fingerprint: BankTransaction.row_fingerprint(attrs)
          })

        assert cs.valid?
      end
    end

    test "rejects zero or negative amount, invalid direction, and unsupported currency", %{
      statement: statement
    } do
      for bad_amount <- [0, -500] do
        attrs = tx_attrs(%{amount: bad_amount, direction: "wire", currency: "ZZZ"})

        cs =
          BankTransaction.changeset(%BankTransaction{}, attrs, %{
            bank_statement_id: statement.id,
            row_fingerprint: "fp"
          })

        refute cs.valid?
        errors = errors_on(cs)
        assert errors[:amount]
        assert errors[:direction]
        assert errors[:currency]
      end
    end

    test "rejects zero or negative occurrence_index", %{statement: statement} do
      for bad_occ <- [0, -1] do
        cs =
          BankTransaction.changeset(%BankTransaction{}, tx_attrs(), %{
            bank_statement_id: statement.id,
            row_fingerprint: "fp-occ",
            occurrence_index: bad_occ
          })

        refute cs.valid?
        assert errors_on(cs)[:occurrence_index]
      end
    end

    test "rejects matching a debit transaction to an invoice", %{statement: statement} do
      invoice = invoice_fixture()
      attrs = tx_attrs(%{direction: "debit"})

      cs =
        BankTransaction.changeset(%BankTransaction{}, attrs, %{
          bank_statement_id: statement.id,
          row_fingerprint: "fp-debit-match",
          status: "matched",
          matched_invoice_id: invoice.id,
          confirmed_at: DateTime.utc_now(:second)
        })

      refute cs.valid?
      assert errors_on(cs)[:direction]
    end

    test "enforces match metadata consistency for matched, unmatched, and ignored statuses", %{
      scope: scope,
      statement: statement
    } do
      invoice = invoice_fixture()
      attrs = tx_attrs()
      now = DateTime.utc_now(:second)

      missing_invoice =
        BankTransaction.changeset(%BankTransaction{}, attrs, %{
          bank_statement_id: statement.id,
          row_fingerprint: "fp-1",
          status: "matched",
          confirmed_at: now
        })

      refute missing_invoice.valid?
      assert errors_on(missing_invoice)[:matched_invoice_id]

      missing_confirmed_at =
        BankTransaction.changeset(%BankTransaction{}, attrs, %{
          bank_statement_id: statement.id,
          row_fingerprint: "fp-2",
          status: "matched",
          matched_invoice_id: invoice.id
        })

      refute missing_confirmed_at.valid?
      assert errors_on(missing_confirmed_at)[:confirmed_at]

      for status <- ["unmatched", "ignored"] do
        stale_meta =
          BankTransaction.changeset(%BankTransaction{}, attrs, %{
            bank_statement_id: statement.id,
            row_fingerprint: "fp-stale-#{status}",
            status: status,
            matched_invoice_id: invoice.id,
            confirmed_at: now,
            confirmed_by_id: scope.user.id
          })

        refute stale_meta.valid?
        errors = errors_on(stale_meta)
        assert errors[:matched_invoice_id]
        assert errors[:confirmed_at]
        assert errors[:confirmed_by_id]
      end

      # reconcile_changeset/2 requires confirmed_by_id actor.
      {:ok, tx} = Banking.create_transaction(scope, statement, attrs)

      no_actor =
        BankTransaction.reconcile_changeset(tx, %{
          status: "matched",
          matched_invoice_id: invoice.id,
          confirmed_at: now
        })

      refute no_actor.valid?
      assert errors_on(no_actor)[:confirmed_by_id]
    end

    test "prevents matching the same invoice to two different bank transactions", %{
      scope: scope,
      statement: statement
    } do
      invoice = invoice_fixture()
      now = DateTime.utc_now(:second)

      assert {:ok, _tx1} =
               Banking.create_transaction(
                 scope,
                 statement,
                 tx_attrs(%{reference: "UTR-1"}),
                 %{
                   status: "matched",
                   matched_invoice_id: invoice.id,
                   confirmed_by_id: scope.user.id,
                   confirmed_at: now
                 }
               )

      assert {:error, cs} =
               Banking.create_transaction(
                 scope,
                 statement,
                 tx_attrs(%{reference: "UTR-2"}),
                 %{
                   status: "matched",
                   matched_invoice_id: invoice.id,
                   confirmed_by_id: scope.user.id,
                   confirmed_at: now
                 }
               )

      assert errors_on(cs)[:matched_invoice_id]
    end

    test "prevents purging an invoice matched to a bank transaction", %{
      scope: scope,
      statement: statement
    } do
      invoice = invoice_fixture()
      {:ok, binned} = Invoices.delete_invoice(invoice)

      assert {:ok, tx} =
               Banking.create_transaction(
                 scope,
                 statement,
                 tx_attrs(%{reference: "UTR-LOCK"}),
                 %{
                   status: "matched",
                   matched_invoice_id: binned.id,
                   confirmed_by_id: scope.user.id,
                   confirmed_at: DateTime.utc_now(:second)
                 }
               )

      assert {:error, cs} = Invoices.purge_invoice(binned)
      assert errors_on(cs)[:id]
      assert Repo.get(Invoice, binned.id) != nil
      assert {:ok, %{id: tx_id}} = Banking.get_transaction(scope, tx.id)
      assert tx_id == tx.id
    end
  end

  describe "Banking context authorization, atomicity, and deduplication" do
    test "forbids staff from reading or writing statements and transactions" do
      staff = staff_scope()
      owner = owner_scope()

      assert {:error, :unauthorized} = Banking.list_statements(staff)
      assert {:error, :unauthorized} = Banking.get_statement(staff, 1)
      assert {:error, :unauthorized} = Banking.list_transactions(staff)
      assert {:error, :unauthorized} = Banking.get_transaction(staff, 1)

      assert {:error, :unauthorized} =
               Banking.create_statement(staff, statement_attrs(), statement_trusted())

      assert {:error, :unauthorized} =
               Banking.create_statement_with_transactions(
                 staff,
                 statement_attrs(),
                 [tx_attrs()],
                 statement_trusted()
               )

      {:ok, statement} = Banking.create_statement(owner, statement_attrs(), statement_trusted())

      assert {:error, :unauthorized} =
               Banking.create_transaction(staff, statement, tx_attrs())
    end

    test "rejects empty imports and rolls back entire statement when any row is invalid" do
      scope = owner_scope()

      assert {:error, :empty_statement} =
               Banking.create_statement_with_transactions(
                 scope,
                 statement_attrs(),
                 [],
                 statement_trusted()
               )

      bad_row = tx_attrs(%{amount: -10})

      assert {:error, _cs} =
               Banking.create_statement_with_transactions(
                 scope,
                 statement_attrs(%{filename: "rollback.csv"}),
                 [tx_attrs(), bad_row],
                 statement_trusted()
               )

      assert {:ok, []} = Banking.list_statements(scope)
      assert {:ok, []} = Banking.list_transactions(scope)
    end

    test "handles overlapping imports, delta append_all, and unidentified accounts safely" do
      scope = owner_scope()
      identical_row = tx_attrs(%{reference: nil, description: "NEFT-CR-RECURRING"})
      unique_row = tx_attrs(%{reference: "UTR-UNIQUE", amount: 50_000})

      assert {:ok, stmt1} =
               Banking.create_statement_with_transactions(
                 scope,
                 statement_attrs(%{filename: "jan-1-15.csv"}),
                 [identical_row, identical_row],
                 %{file_fingerprint: BankStatement.file_fingerprint("jan-1-15")}
               )

      assert stmt1.imported_rows == 2
      assert stmt1.duplicate_rows == 0

      # Overlapping import skips already-imported occurrences.
      assert {:ok, stmt2} =
               Banking.create_statement_with_transactions(
                 scope,
                 statement_attrs(%{filename: "jan-10-25.csv"}),
                 [identical_row, unique_row],
                 %{file_fingerprint: BankStatement.file_fingerprint("jan-10-25")},
                 duplicate_mode: :skip_overlaps
               )

      assert stmt2.imported_rows == 1
      assert stmt2.duplicate_rows == 1

      # Separate non-overlapping same-day delta with explicit append_all preserves identical row.
      assert {:ok, stmt3} =
               Banking.create_statement_with_transactions(
                 scope,
                 statement_attrs(%{filename: "jan-10-evening.csv"}),
                 [identical_row],
                 %{file_fingerprint: BankStatement.file_fingerprint("jan-10-evening")},
                 duplicate_mode: :append_all
               )

      assert stmt3.imported_rows == 1
      assert stmt3.duplicate_rows == 0

      {:ok, all_txs} = Banking.list_transactions(scope)
      assert length(all_txs) == 4

      # Unidentified account (account_key == "") does not silently collapse rows across statements.
      unidentified_attrs = %{filename: "anon1.csv", currency: "INR"}
      unidentified_attrs2 = %{filename: "anon2.csv", currency: "INR"}

      assert {:ok, anon1} =
               Banking.create_statement_with_transactions(
                 scope,
                 unidentified_attrs,
                 [identical_row],
                 %{file_fingerprint: BankStatement.file_fingerprint("anon1")}
               )

      assert {:ok, anon2} =
               Banking.create_statement_with_transactions(
                 scope,
                 unidentified_attrs2,
                 [identical_row],
                 %{file_fingerprint: BankStatement.file_fingerprint("anon2")}
               )

      assert anon1.imported_rows == 1
      assert anon2.imported_rows == 1
      assert anon2.duplicate_rows == 0

      assert Enum.any?(Audit.list_audit_logs(), &(&1.action == "bank_statement_imported"))
    end
  end
end
