defmodule QuantumBilling.BankingIsolationTest do
  @moduledoc """
  Verifies tenant isolation, scope-business mismatch protection, and concurrent
  overlapping import serialization for bank reconciliation. Not async: creating
  a business runs DDL and concurrency tests share the sandbox connection.
  """
  use QuantumBilling.DataCase, async: false

  alias QuantumBilling.Accounts.Scope
  alias QuantumBilling.AccountsFixtures
  alias QuantumBilling.Banking
  alias QuantumBilling.Banking.BankStatement
  alias QuantumBilling.Banking.BankTransaction
  alias QuantumBilling.Businesses
  alias QuantumBilling.Invoices.Invoice

  setup do
    owner1 = AccountsFixtures.owner_fixture()
    biz1 = Businesses.default!()

    scope1 =
      owner1
      |> Scope.for_user()
      |> Scope.put_membership(Businesses.get_membership(owner1, biz1.id))

    owner2 = AccountsFixtures.owner_fixture()
    {:ok, biz2} = Businesses.create(owner2, %{"name" => "Other Firm"})

    scope2 =
      owner2
      |> Scope.for_user()
      |> Scope.put_membership(Businesses.get_membership(owner2, biz2.id))

    Repo.put_business(biz1)

    %{biz1: biz1, scope1: scope1, biz2: biz2, scope2: scope2}
  end

  test "rejects scope when active Repo business does not match scope.business", %{
    biz1: biz1,
    scope1: scope1,
    biz2: biz2
  } do
    Repo.with_business(biz2, fn ->
      assert {:error, :unauthorized} = Banking.list_statements(scope1)
      assert {:error, :unauthorized} = Banking.get_statement(scope1, 1)

      assert {:error, :unauthorized} =
               Banking.create_statement(scope1, %{filename: "x.csv", currency: "INR"}, %{
                 file_fingerprint: BankStatement.file_fingerprint("mismatch")
               })
    end)

    Repo.put_business(biz1)
    assert {:ok, []} = Banking.list_statements(scope1)
  end

  test "statements, transactions, and colliding numeric IDs stay isolated per business", %{
    biz1: biz1,
    scope1: scope1,
    biz2: biz2,
    scope2: scope2
  } do
    inv1 =
      Repo.with_business(biz1, fn ->
        Repo.insert!(%Invoice{
          invoice_number: "INV-ISO-1",
          invoice_date: ~D[2026-03-01],
          place_of_supply: "Maharashtra (27)",
          client_name: "Biz1 Client",
          grand_total: 100_000,
          currency: "INR"
        })
      end)

    inv2 =
      Repo.with_business(biz2, fn ->
        Repo.insert!(%Invoice{
          id: inv1.id,
          invoice_number: "INV-ISO-2",
          invoice_date: ~D[2026-03-01],
          place_of_supply: "Maharashtra (27)",
          client_name: "Biz2 Client",
          grand_total: 100_000,
          currency: "INR"
        })
      end)

    assert inv1.id == inv2.id

    fp = BankStatement.file_fingerprint("shared-content")
    now = DateTime.utc_now(:second)

    {:ok, stmt1} =
      Repo.with_business(biz1, fn ->
        Banking.create_statement(scope1, %{filename: "biz1.csv", currency: "INR"}, %{
          file_fingerprint: fp,
          imported_at: now
        })
      end)

    stmt2 =
      Repo.with_business(biz2, fn ->
        Repo.insert!(%BankStatement{
          id: stmt1.id,
          filename: "biz2.csv",
          file_fingerprint: fp,
          account_key: "",
          currency: "INR",
          status: "imported",
          imported_at: now
        })
      end)

    assert stmt1.id == stmt2.id

    {:ok, tx1} =
      Repo.with_business(biz1, fn ->
        Banking.create_transaction(
          scope1,
          stmt1,
          %{
            transaction_date: ~D[2026-03-02],
            description: "Biz1 Payment",
            amount: 100_000,
            direction: "credit",
            currency: "INR"
          },
          %{status: "matched", matched_invoice_id: inv1.id, confirmed_at: now}
        )
      end)

    tx2 =
      Repo.with_business(biz2, fn ->
        tx2_attrs = %{
          transaction_date: ~D[2026-03-02],
          description: "Biz2 Payment",
          amount: 100_000,
          direction: "credit",
          currency: "INR"
        }

        Repo.insert!(%BankTransaction{
          id: tx1.id,
          bank_statement_id: stmt2.id,
          transaction_date: tx2_attrs.transaction_date,
          description: tx2_attrs.description,
          amount: tx2_attrs.amount,
          direction: tx2_attrs.direction,
          currency: tx2_attrs.currency,
          row_fingerprint: BankTransaction.row_fingerprint(tx2_attrs),
          occurrence_index: 1,
          status: "matched",
          matched_invoice_id: inv2.id,
          confirmed_at: now
        })
      end)

    assert tx1.id == tx2.id

    Repo.with_business(biz1, fn ->
      assert {:ok, fetched_stmt} = Banking.get_statement(scope1, stmt1.id)
      assert fetched_stmt.filename == "biz1.csv"
      assert {:ok, fetched_tx} = Banking.get_transaction(scope1, tx1.id)
      assert fetched_tx.description == "Biz1 Payment"
    end)

    Repo.with_business(biz2, fn ->
      assert {:ok, fetched_stmt} = Banking.get_statement(scope2, stmt2.id)
      assert fetched_stmt.filename == "biz2.csv"
      assert {:ok, fetched_tx} = Banking.get_transaction(scope2, tx2.id)
      assert fetched_tx.description == "Biz2 Payment"

      # Rejects a BankStatement struct loaded from another business (stmt1 has biz_1 prefix).
      assert {:error, :unauthorized} =
               Banking.create_transaction(scope2, stmt1, %{
                 transaction_date: ~D[2026-03-02],
                 description: "Cross-tenant struct",
                 amount: 10_000,
                 direction: "credit",
                 currency: "INR"
               })

      # Rejects a manually constructed (unpersisted / nil-prefix) BankStatement struct.
      built_stmt = %BankStatement{id: stmt2.id}

      assert {:error, :unauthorized} =
               Banking.create_transaction(scope2, built_stmt, %{
                 transaction_date: ~D[2026-03-02],
                 description: "Forged struct",
                 amount: 10_000,
                 direction: "credit",
                 currency: "INR"
               })
    end)
  end

  # Note: `DataCase` with `async: false` runs Ecto SQL Sandbox in `shared: true` mode
  # (see `CreditNoteNumberingConcurrencyTest`), so both tasks share one connection.
  # This verifies overlapping-import deduplication across concurrent tasks, while
  # `pg_advisory_xact_lock` provides cross-connection serialization in production.
  test "concurrent overlapping imports do not duplicate rows", %{
    biz1: biz1,
    scope1: scope1
  } do
    shared_row = %{
      transaction_date: ~D[2026-03-15],
      description: "NEFT-CONCURRENT",
      reference: "UTR-CONC-1",
      amount: 75_000,
      direction: "credit",
      currency: "INR"
    }

    tasks =
      for idx <- 1..2 do
        Task.async(fn ->
          Repo.with_business(biz1, fn ->
            Banking.create_statement_with_transactions(
              scope1,
              %{
                filename: "concurrent-#{idx}.csv",
                bank_name: "HDFC Bank",
                account_last4: "4321",
                currency: "INR"
              },
              [shared_row],
              %{file_fingerprint: BankStatement.file_fingerprint("concurrent-#{idx}")},
              duplicate_mode: :skip_overlaps
            )
          end)
        end)
      end

    results = Task.await_many(tasks)
    assert [{:ok, s1}, {:ok, s2}] = results
    assert s1.imported_rows + s2.imported_rows == 1
    assert s1.duplicate_rows + s2.duplicate_rows == 1

    {:ok, txs} = Banking.list_transactions(scope1)
    assert length(txs) == 1
  end
end
