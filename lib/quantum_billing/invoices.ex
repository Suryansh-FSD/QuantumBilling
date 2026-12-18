defmodule QuantumBilling.Invoices do
  @moduledoc """
  GST invoices.

  Numbers are taken from the invoice series' counter for the invoice date's
  period (`DocumentCounter`) in the same transaction as the insert, so the
  series has no duplicates. Deleting moves an invoice to the
  Bin; every read goes through `Invoice.kept/1`, so binned invoices are hidden.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Ecto.Multi
  alias QuantumBilling.Audit
  alias QuantumBilling.Clients.Client
  alias QuantumBilling.Compliance
  alias QuantumBilling.EInvoice.IRPClient
  alias QuantumBilling.CreditNotes.CreditNote
  alias QuantumBilling.CustomFields
  alias QuantumBilling.Events
  alias QuantumBilling.Invoices.Invoice
  alias QuantumBilling.Notifications
  alias QuantumBilling.Paging
  alias QuantumBilling.Repo
  alias QuantumBilling.Settings
  alias QuantumBilling.Settings.DocumentCounter
  alias QuantumBilling.Settings.Organization
  alias QuantumBilling.Templates
  alias QuantumBilling.Webhooks
  alias QuantumBilling.Workers.EInvoiceWorker
  alias QuantumBillingWeb.Format
  alias QuantumBillingWeb.InvoiceDoc.Catalog
  alias QuantumBillingWeb.InvoiceDoc.Layout

  # Allowlisted: the sort field comes from the browser.
  @sortable %{
    seq: :id,
    number: :invoice_number,
    client: :client_name,
    invoice_date: :invoice_date,
    due_date: :due_date,
    amount: :grand_total,
    status: :status
  }

  @default_per_page 10
  @max_per_page 200

  @doc "Every invoice, newest first. Unbounded; use `page/1` for screens."
  def list_invoices do
    Repo.all(from i in Invoice.kept(), order_by: [desc: i.invoice_date, desc: i.id])
    |> Enum.map(&to_row/1)
  end

  @doc """
  One page of invoices, filtered and sorted in the database.

  Options: `:search`, `:status`, `:client`, `:sort_field`, `:sort_dir`,
  `:page`, `:per_page`, `:count`, `:custom` (custom-field filters, see
  `CustomFields.filter_where/3`), and `:keyset`/`:before_id` for keyset paging.
  """
  def page(opts \\ []) do
    per_page = opts |> Keyword.get(:per_page, @default_per_page) |> clamp(1, @max_per_page)
    sort_field = Keyword.get(opts, :sort_field, :invoice_date)
    sort_dir = Keyword.get(opts, :sort_dir, :desc)

    query =
      Invoice.kept()
      |> search_where(Keyword.get(opts, :search))
      |> status_where(Keyword.get(opts, :status))
      |> client_where(Keyword.get(opts, :client))
      |> custom_where(Keyword.get(opts, :custom))

    result =
      if Keyword.get(opts, :keyset, false) do
        Paging.keyset(query, Keyword.get(opts, :before_id), per_page)
      else
        Paging.page(query, &order(&1, sort_field, sort_dir),
          page: Keyword.get(opts, :page, 1),
          per_page: per_page,
          count: Keyword.get(opts, :count, false)
        )
      end

    shape(result, Keyword.get(opts, :records, false))
  end

  # `records: true` returns the invoices themselves (used by the API).
  defp shape(result, true), do: result
  defp shape(result, _rows), do: %{result | rows: Enum.map(result.rows, &to_row/1)}

  @doc """
  Invoices that can still get an e-way bill, newest first.

  Excludes cancelled invoices and those with a live bill
  (`EWayBills.live/1`). A cancelled bill (Rule 138(9)) or an expired one does
  not exclude its invoice.
  """
  def awaiting_e_way_bill(limit \\ 50) do
    live_bills =
      QuantumBilling.EWayBills.EWayBill.kept()
      |> QuantumBilling.EWayBills.live()
      |> where([b], b.invoice_id == parent_as(:invoice).id)
      |> select(1)

    Invoice.kept()
    |> where([i], i.status != "Cancelled")
    |> where([i], not exists(live_bills))
    |> from(as: :invoice)
    |> order_by([i], desc: i.invoice_date, desc: i.id)
    |> limit(^limit)
    |> Repo.all()
  end

  @doc """
  Counts and totals across every invoice: `%{count:, revenue:, tax:, outstanding:, paid_count:}`.

  `outstanding` is what clients owe, net of credit and debit notes: the sum of
  `outstanding_by_client/1`, plus unpaid invoices without a client. A client's
  spare credit lowers only their own balance, never another client's.
  """
  def totals do
    %{invoice_totals() | outstanding: client_balances() + unbilled_outstanding()}
  end

  defp client_balances do
    from(o in subquery(outstanding_by_client()),
      select: type(coalesce(sum(o.outstanding), 0), :integer)
    )
    |> Repo.one()
  end

  # Notes need a client, so an invoice without one is owed in full.
  defp unbilled_outstanding do
    Invoice.kept()
    |> where([i], is_nil(i.client_id) and i.status not in ["Paid", "Credited", "Cancelled"])
    |> select([i], type(coalesce(sum(i.grand_total), 0), :integer))
    |> Repo.one()
  end

  defp invoice_totals do
    Invoice.kept()
    |> select([i], %{
      count: count(i.id),
      revenue: type(coalesce(sum(i.grand_total), 0), :integer),
      tax:
        type(
          coalesce(
            sum(
              coalesce(i.cgst_amount, 0) + coalesce(i.sgst_amount, 0) +
                coalesce(i.igst_amount, 0) + coalesce(i.cess_amount, 0) +
                coalesce(i.vat_amount, 0)
            ),
            0
          ),
          :integer
        ),
      outstanding:
        type(
          coalesce(
            sum(
              fragment(
                "CASE WHEN ? IN ('Paid', 'Credited', 'Cancelled') THEN 0 ELSE COALESCE(?, 0) END",
                i.status,
                i.grand_total
              )
            ),
            0
          ),
          :integer
        ),
      paid_count: coalesce(count(i.id) |> filter(i.status == "Paid"), 0)
    })
    |> Repo.one()
    |> case do
      nil -> %{count: 0, revenue: 0, tax: 0, outstanding: 0, paid_count: 0}
      totals -> totals
    end
  end

  @doc """
  What each client still owes, as a query of `%{client_id:, outstanding:}`.

  Their unpaid invoices, less their credit notes and plus their debit notes,
  never below zero. Notes on paid invoices count too: crediting a paid invoice
  leaves the client credit to set against what else they owe. A credited
  invoice's total and its notes cancel out. Cancelled notes, and anything on a
  cancelled or binned invoice, do not count.

  Pass `client_ids` to limit the query to those clients.
  """
  def outstanding_by_client(client_ids \\ nil) do
    invoices =
      from i in Invoice.kept(),
        where: not is_nil(i.client_id) and i.status != "Cancelled",
        select: %{
          client_id: i.client_id,
          amount:
            fragment(
              "CASE WHEN ? = 'Paid' THEN ? - COALESCE(?, ?) ELSE ? END",
              i.status,
              i.grand_total,
              i.settled_amount,
              i.grand_total,
              i.grand_total
            )
        }

    notes =
      from n in CreditNote,
        join: i in Invoice,
        on: i.id == n.invoice_id,
        where: n.status != "Cancelled" and i.status != "Cancelled" and is_nil(i.deleted_at),
        select: %{
          client_id: n.client_id,
          amount:
            fragment(
              "CASE WHEN ? = 'Credit' THEN -? ELSE ? END",
              n.note_type,
              n.grand_total,
              n.grand_total
            )
        }

    {invoices, notes} =
      case client_ids do
        nil ->
          {invoices, notes}

        ids ->
          {where(invoices, [i], i.client_id in ^ids), where(notes, [n], n.client_id in ^ids)}
      end

    from e in subquery(union_all(invoices, ^notes)),
      group_by: e.client_id,
      select: %{
        client_id: e.client_id,
        outstanding: type(fragment("GREATEST(SUM(COALESCE(?, 0)), 0)", e.amount), :integer)
      }
  end

  @doc "Totals for the invoices dated within `month`."
  def month_totals(date \\ Compliance.local_date()) do
    from = Date.beginning_of_month(date)
    to = Date.end_of_month(date)

    Invoice.kept()
    |> where([i], i.invoice_date >= ^from and i.invoice_date <= ^to)
    |> where([i], i.status != "Cancelled")
    |> select([i], %{
      count: count(i.id),
      taxable_value: type(coalesce(sum(i.taxable_value), 0), :integer),
      cgst: type(coalesce(sum(i.cgst_amount), 0), :integer),
      sgst: type(coalesce(sum(i.sgst_amount), 0), :integer),
      igst: type(coalesce(sum(i.igst_amount), 0), :integer),
      cess: type(coalesce(sum(i.cess_amount), 0), :integer),
      vat: type(coalesce(sum(i.vat_amount), 0), :integer),
      invoice_value: type(coalesce(sum(i.grand_total), 0), :integer)
    })
    |> Repo.one()
    |> case do
      nil ->
        %{
          count: 0,
          taxable_value: 0,
          cgst: 0,
          sgst: 0,
          igst: 0,
          cess: 0,
          vat: 0,
          invoice_value: 0,
          tax: 0
        }

      totals ->
        Map.put(totals, :tax, totals.cgst + totals.sgst + totals.igst + totals.cess + totals.vat)
    end
  end

  @doc """
  Tax charged per month for the last `count` months, oldest first, split
  into CGST + SGST, IGST and VAT.

  Months without invoices are included as zeros.
  """
  def monthly_tax_split(count \\ 6, today \\ Compliance.local_date()) do
    first = today |> Date.beginning_of_month() |> shift_months(-(count - 1))
    last = Date.end_of_month(today)

    billed =
      Invoice.kept()
      |> where([i], i.invoice_date >= ^first and i.invoice_date <= ^last)
      |> where([i], i.status != "Cancelled")
      |> group_by([i], fragment("date_trunc('month', ?)", i.invoice_date))
      |> select([i], %{
        month: fragment("date_trunc('month', ?)", i.invoice_date),
        cgst_sgst:
          type(
            coalesce(sum(coalesce(i.cgst_amount, 0) + coalesce(i.sgst_amount, 0)), 0),
            :integer
          ),
        igst: type(coalesce(sum(i.igst_amount), 0), :integer),
        vat: type(coalesce(sum(i.vat_amount), 0), :integer)
      })
      |> Repo.all()
      |> Map.new(fn row -> {month_key(row.month), row} end)

    for offset <- 0..(count - 1) do
      month = shift_months(first, offset)
      row = Map.get(billed, {month.year, month.month})

      %{
        label: Calendar.strftime(month, "%b"),
        cgst_sgst: (row && row.cgst_sgst) || 0,
        igst: (row && row.igst) || 0,
        vat: (row && row.vat) || 0
      }
    end
  end

  defp month_key(%Date{} = date), do: {date.year, date.month}
  defp month_key(%NaiveDateTime{} = naive), do: {naive.year, naive.month}
  defp month_key(%DateTime{} = datetime), do: {datetime.year, datetime.month}

  defp shift_months(%Date{} = date, count) do
    total = date.year * 12 + (date.month - 1) + count

    Date.new!(div(total, 12), rem(total, 12) + 1, 1)
  end

  @doc "How many invoices are in each status."
  def status_counts do
    Invoice.kept()
    |> group_by([i], i.status)
    |> select([i], {i.status, count(i.id)})
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  How many invoices are in each status, and what they come to in each currency:
  `%{status => %{count:, amounts: %{currency => minor units}}}`. Amounts in
  different currencies are never added together.
  """
  def status_totals do
    Invoice.kept()
    |> group_by([i], [i.status, i.currency])
    |> select(
      [i],
      {i.status, i.currency, count(i.id), type(coalesce(sum(i.grand_total), 0), :integer)}
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn {status, currency, count, amount}, acc ->
      Map.update(
        acc,
        status,
        %{count: count, amounts: %{currency => amount}},
        fn row -> %{count: row.count + count, amounts: Map.put(row.amounts, currency, amount)} end
      )
    end)
  end

  defp search_where(query, blank) when blank in [nil, ""], do: query

  defp search_where(query, search) do
    pattern = "%" <> String.trim(search) <> "%"

    where(
      query,
      [i],
      ilike(i.invoice_number, ^pattern) or ilike(i.client_name, ^pattern) or
        ilike(i.client_gstin, ^pattern)
    )
  end

  defp status_where(query, status) when status in [nil, "", "All Status"], do: query
  defp status_where(query, status), do: where(query, [i], i.status == ^status)

  defp custom_where(query, filters) when filters in [nil, %{}], do: query

  defp custom_where(query, filters),
    do: CustomFields.filter_where(query, CustomFields.active_definitions("invoice"), filters)

  defp client_where(query, nil), do: query

  # Matched on client_id, or by name for invoices without one.
  defp client_where(query, %Client{id: id, name: name}) do
    where(query, [i], i.client_id == ^id or (is_nil(i.client_id) and i.client_name == ^name))
  end

  defp order(query, field, direction) do
    column = Map.get(@sortable, field, :invoice_date)
    direction = if direction == :asc, do: :asc, else: :desc

    # The id breaks ties so paging is stable.
    order_by(query, [i], [{^direction, field(i, ^column)}, {^direction, i.id}])
  end

  defp clamp(value, minimum, maximum) when is_integer(value),
    do: value |> max(minimum) |> min(maximum)

  defp clamp(_value, minimum, _maximum), do: minimum

  @doc "The columns the list page may sort on."
  def sortable_fields, do: Map.keys(@sortable)

  defp to_row(%Invoice{} = invoice) do
    %{
      id: invoice.id,
      seq: invoice.id,
      number: invoice.invoice_number,
      client: invoice.client_name,
      gstin: invoice.client_gstin,
      invoice_date: invoice.invoice_date,
      due_date: invoice.due_date || invoice.invoice_date,
      amount: invoice.grand_total,
      currency: invoice.currency,
      tax_type: tax_type(invoice),
      status: invoice.status,
      custom_fields: invoice.custom_fields || %{}
    }
  end

  defp tax_type(%Invoice{tax_regime: "vat", reverse_charge: true}), do: "VAT · Reverse charge"
  defp tax_type(%Invoice{tax_regime: "vat"}), do: "VAT"
  defp tax_type(invoice), do: if(Invoice.intra_state?(invoice), do: "CGST + SGST", else: "IGST")

  @doc "Fetches a non-binned invoice with its items. Raises if missing."
  def get_invoice!(id) do
    Invoice.kept()
    |> Repo.get!(id)
    |> with_items()
  end

  @doc "Fetches an invoice by number. `include_binned: true` also finds binned ones."
  def get_invoice_by_number(invoice_number, opts \\ []) when is_binary(invoice_number) do
    query = if Keyword.get(opts, :include_binned, false), do: Invoice, else: Invoice.kept()

    query
    |> Repo.get_by(invoice_number: invoice_number)
    |> with_items()
  end

  @doc "Fetches a non-binned invoice by its public token."
  def get_invoice_by_token(token) when is_binary(token) do
    Invoice.kept()
    |> Repo.get_by(public_token: token)
    |> with_items()
  end

  @doc """
  Fetches an invoice with its line items, or `nil`.
  """
  def get_invoice(id), do: fetch_by_id(Invoice.kept(), id)

  @doc """
  Fetches an invoice that is in the Bin, with its line items, or `nil`.
  """
  def get_deleted_invoice(id), do: fetch_by_id(Invoice.binned(), id)

  @doc """
  Invoices in the Bin, most recently binned first; `limit:` bounds the rows.
  """
  def list_deleted_invoices(opts \\ []) do
    from(i in Invoice.binned(), order_by: [desc: i.deleted_at, desc: i.id])
    |> QuantumBilling.Paging.bounded(opts)
    |> Repo.all()
  end

  @doc "How many invoices are in the Bin."
  def count_deleted_invoices, do: Repo.aggregate(Invoice.binned(), :count)

  defp fetch_by_id(query, id) do
    case Integer.parse(to_string(id)) do
      {int_id, ""} -> query |> Repo.get(int_id) |> with_items()
      _not_an_id -> nil
    end
  end

  defp with_items(nil), do: nil

  defp with_items(%Invoice{} = invoice) do
    Repo.preload(invoice,
      items: from(i in QuantumBilling.Invoices.InvoiceItem, order_by: i.position)
    )
  end

  @doc """
  Builds a changeset for the invoice form.
  """
  def change_invoice(%Invoice{} = invoice \\ %Invoice{}, attrs \\ %{}, trusted \\ %{}) do
    Invoice.changeset(invoice, attrs, trusted)
  end

  @doc """
  The client details an invoice records, copied from the client.

  A snapshot, so the invoice keeps saying what it said when issued. Shared by
  the form and the API, so neither takes client details from the request.
  """
  def client_snapshot(%QuantumBilling.Clients.Client{} = client) do
    %{
      "client_id" => client.id,
      "client_name" => client.name,
      "client_gstin" => client.gstin,
      "client_tax_number" => present(client.tax_number),
      # Every GSTIN contains the PAN.
      "client_pan" => present(client.pan) || QuantumBilling.GST.pan_from_gstin(client.gstin),
      "client_email" => client.email,
      "client_state" => client.billing_state,
      "client_billing_address" => billing_address(client),
      # Stored separately too: the e-invoice export needs them.
      "client_city" => client.billing_city,
      "client_pincode" => client.billing_pin
    }
  end

  defp billing_address(client) do
    [
      client.name,
      client.billing_line1,
      client.billing_line2,
      [client.billing_city, client.billing_state] |> Enum.reject(&is_nil/1) |> Enum.join(", "),
      client.billing_pin
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("\n")
  end

  defp present(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp present(_value), do: nil

  @doc """
  Creates an invoice with the next number in the series.

  With `quotation_id:` the invoice is the conversion of that quotation: the
  quotation row is locked, must be Accepted and not yet converted, and the
  invoice is linked to it. Otherwise `{:error, :quotation_not_convertible}`.
  A change to the accepted total or currency returns
  `{:error, {:quotation_total_changed, totals}}` unless `:confirmed_quotation_total`
  matches the recalculated `{amount, currency}`.
  `user_id:` is recorded on the conversion's audit row.
  """
  def create_invoice(attrs, opts \\ []) do
    quotation_id = Keyword.get(opts, :quotation_id)
    # Outside the transaction: creating the row inside it deadlocks concurrent callers.
    organization = Settings.ensure_organization() || %Organization{}

    # Read-only: inserting the first design inside the transaction deadlocks concurrent saves.
    template = resolve_template(attrs)

    Multi.new()
    # Locked so two transactions cannot take the same number.
    |> Multi.run(:organization, fn repo, _changes ->
      case repo.one(from o in Organization, order_by: [asc: o.id], limit: 1, lock: "FOR UPDATE") do
        nil -> {:ok, %Organization{}}
        organization -> {:ok, organization}
      end
    end)
    |> Multi.run(:quotation, fn repo, _changes ->
      lock_convertible_quotation(repo, quotation_id)
    end)
    |> Multi.run(:invoice, fn repo, %{organization: locked, quotation: quotation} ->
      trusted =
        %{}
        |> with_company_snapshot(locked)
        |> with_layout_snapshot(template, organization)
        |> Map.put(:default_currency, Organization.currency_code(locked))
        |> Map.merge(Organization.invoice_tax_snapshot(locked))
        |> Map.merge(Organization.zatca_snapshot(locked))
        |> Map.put(:payee_snapshot, Organization.payee_snapshot(locked))
        |> with_quotation(quotation)

      changeset = Invoice.changeset(%Invoice{}, attrs, trusted)

      with :ok <- confirm_quotation_total(changeset, quotation, opts) do
        changeset
        |> DocumentCounter.assign_next(locked, "invoice", :invoice_date, :invoice_number)
        |> repo.insert()
      end
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{invoice: invoice, quotation: quotation}} ->
        broadcast_change(invoice, :invoice_changed)

        Audit.log_event(
          :invoice_created,
          "Invoice",
          invoice.id,
          [user_id: Keyword.get(opts, :user_id)] ++ audit_opts(invoice)
        )

        audit_conversion(quotation, invoice, Keyword.get(opts, :user_id))

        Webhooks.publish("invoice.created", invoice.id, %{
          invoice_id: invoice.id,
          invoice_number: invoice.invoice_number,
          client_name: invoice.client_name,
          # Whole units (rupees, dinars), as integrations have always received it.
          grand_total:
            div(invoice.grand_total || 0, QuantumBilling.Currency.unit(invoice.currency)),
          invoice_date: to_string(invoice.invoice_date)
        })

        # Result ignored: a failed notification must not undo the invoice.
        if organization.notify_invoice_created != false do
          Notifications.notify(%{
            kind: "invoice",
            title: "Invoice #{invoice.invoice_number} created",
            body:
              "#{invoice.client_name} · #{Format.money(invoice.grand_total, invoice.currency)}",
            path: "/invoices/#{invoice.id}",
            dedupe_key: "invoice_created:#{invoice.id}"
          })
        end

        {:ok, Repo.preload(invoice, :items)}

      {:error, :invoice, changeset, _changes} ->
        {:error, changeset}

      {:error, _step, reason, _changes} ->
        {:error, reason}
    end
  end

  defp confirm_quotation_total(%Ecto.Changeset{valid?: true} = changeset, quotation, opts)
       when not is_nil(quotation) do
    confirmation = Keyword.get(opts, :confirmed_quotation_total)

    case QuantumBilling.Quotations.conversion_total_change(
           quotation,
           Ecto.Changeset.apply_changes(changeset)
         ) do
      %{proposed: proposed} = totals when proposed != confirmation ->
        {:error, {:quotation_total_changed, totals}}

      _matching_or_confirmed ->
        :ok
    end
  end

  defp confirm_quotation_total(_changeset, _quotation, _opts), do: :ok

  defp lock_convertible_quotation(_repo, nil), do: {:ok, nil}

  # Locked so two saves cannot both convert it; the unique index is the backstop.
  defp lock_convertible_quotation(repo, quotation_id) do
    quotation =
      repo.one(
        from q in QuantumBilling.Quotations.Quotation,
          where: q.id == ^quotation_id and is_nil(q.deleted_at),
          lock: "FOR UPDATE"
      )

    # Binned invoices count: the unique index covers them too.
    converted? = repo.exists?(from i in Invoice, where: i.quotation_id == ^quotation_id)

    case quotation do
      %{status: "Accepted"} when not converted? -> {:ok, quotation}
      _other -> {:error, :quotation_not_convertible}
    end
  end

  defp with_quotation(trusted, nil), do: trusted
  defp with_quotation(trusted, quotation), do: Map.put(trusted, :quotation_id, quotation.id)

  defp audit_conversion(nil, _invoice, _user_id), do: :ok

  defp audit_conversion(quotation, invoice, user_id) do
    Audit.log_event(:convert_quotation, "Quotation", quotation.id,
      user_id: user_id,
      details: %{quotation_number: quotation.number, invoice_number: invoice.invoice_number}
    )

    Webhooks.publish("quotation.converted", quotation.id)
    :ok
  end

  @doc """
  Updates an invoice in place.

  The number, company block and payee details never change. The layout snapshot is refreshed
  only while the invoice is a draft.

  `draft_only: true` writes only if the invoice is still a kept Draft, checked
  under a row lock held through the write, so a save made automatically (or
  inline) can't land on an invoice another session issued or binned meanwhile:
  `{:error, :not_draft}` or `{:error, :not_found}`. The stored row, not the
  given struct, is what the change applies to.
  """
  def update_invoice(%Invoice{} = invoice, attrs, opts \\ []) do
    result =
      if Keyword.get(opts, :draft_only, false) do
        Repo.transaction(fn ->
          with %Invoice{} = locked <- lock_kept_invoice(invoice.id),
               :ok <- check_draft(locked),
               {:ok, written} <- write_invoice(locked, attrs) do
            written
          else
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
      else
        write_invoice(invoice, attrs)
      end

    case result do
      {:ok, {invoice, changeset}} ->
        broadcast_change(invoice, :invoice_changed)
        Webhooks.publish("invoice.updated", invoice.id)
        audit_update(changeset, invoice)
        {:ok, Repo.preload(invoice, :items, force: true)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp check_draft(%Invoice{status: "Draft"}), do: :ok
  defp check_draft(%Invoice{}), do: {:error, :not_draft}

  defp write_invoice(invoice, attrs) do
    changeset =
      invoice
      |> Repo.preload(:items)
      |> Invoice.changeset(
        drop_layout_unless_draft(attrs, invoice),
        refresh_layout(attrs, invoice)
      )
      |> DocumentCounter.keep_numbering_period(:invoice_date)

    with {:ok, updated} <- Repo.update(changeset), do: {:ok, {updated, changeset}}
  end

  # The template's layout refreshes on every draft save, so alone it is not an edit.
  defp audit_update(changeset, invoice) do
    changes = Audit.changes(changeset, summarize: [:layout_xml, :tax_breakdown])

    if Map.drop(changes, ["layout_xml", "tax_breakdown"]) != %{} do
      Audit.log_event(
        :invoice_updated,
        "Invoice",
        invoice.id,
        [changes: changes] ++ audit_opts(invoice)
      )
    end
  end

  @doc "`Audit.log_event/4` options naming an invoice: its number, client and total."
  def audit_opts(%Invoice{} = invoice) do
    [
      label: invoice.invoice_number,
      details: %{
        invoice_number: invoice.invoice_number,
        client_name: invoice.client_name,
        total: Format.money(invoice.grand_total, invoice.currency)
      }
    ]
  end

  @doc """
  Queues IRP registration for an invoice.

  Returns `{:ok, :queued}`, `{:ok, :already_registered}` or `{:error, reason}`:
  `:gst_only` for a VAT business or invoice, and `{:einvoice_ineligible, message}`
  for a buyer without a GSTIN or, in live IRP mode, an invoice that
  `EInvoice.registration_gstin/2` refuses. The status becomes "Pending E-Invoice" until the
  job finishes.
  """
  def queue_einvoice(%Invoice{irn: irn}) when is_binary(irn) and irn != "" do
    {:ok, :already_registered}
  end

  def queue_einvoice(%Invoice{} = invoice) do
    with :ok <- QuantumBilling.Tax.ensure_gst(invoice),
         true <- QuantumBilling.EInvoice.eligible?(invoice),
         :ok <- ensure_registration_gstin(invoice) do
      enqueue_einvoice(invoice)
    else
      false ->
        {:error, {:einvoice_ineligible, QuantumBilling.EInvoice.not_applicable_message(invoice)}}

      error ->
        error
    end
  end

  # Checked here as well as in the client so the user sees why at once; a
  # failure inside the job only shows as "E-Invoice Failed".
  defp ensure_registration_gstin(invoice) do
    if QuantumBilling.EInvoice.IRPClient.live?() do
      case QuantumBilling.EInvoice.registration_gstin(invoice, Settings.get_organization()) do
        {:ok, _gstin} -> :ok
        {:error, message} -> {:error, {:einvoice_ineligible, message}}
      end
    else
      :ok
    end
  end

  defp enqueue_einvoice(invoice) do
    case %{"invoice_id" => invoice.id} |> EInvoiceWorker.new() |> Oban.insert() do
      {:ok, _job} ->
        # Not via update_invoice/2: a status stamp must not re-take the layout snapshot.
        invoice
        |> Ecto.Changeset.change(%{status: einvoice_status(invoice, "Pending E-Invoice")})
        |> Repo.update()
        |> case do
          {:ok, updated} ->
            broadcast_change(updated, :invoice_changed)
            Audit.log_event(:e_invoice_requested, "Invoice", updated.id, audit_opts(updated))
            {:ok, :queued}

          {:error, changeset} ->
            {:error, changeset}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Registers an invoice with the IRP and stores the IRN, ack details and QR.

  Called by `EInvoiceWorker`. The invoice is validated against the e-invoice
  schema first.
  """
  def generate_einvoice(%Invoice{} = invoice) do
    invoice = Repo.preload(invoice, :items)

    with :ok <- QuantumBilling.EInvoice.validate(invoice, Settings.get_organization()) do
      submit_einvoice(invoice)
    else
      {:error, problems} when is_list(problems) ->
        reason = Enum.join(problems, " ")
        mark_einvoice_failed(invoice, reason)
        {:error, reason}
    end
  end

  defp submit_einvoice(%Invoice{} = invoice) do
    case QuantumBilling.EInvoice.IRPClient.generate_irn(invoice) do
      {:ok,
       %{
         irn: irn,
         ack_no: ack_no,
         ack_date: ack_date,
         signed_qr_code: qr,
         signed_invoice: jwt,
         mode: mode
       }} ->
        invoice
        |> Invoice.einvoice_changeset(%{
          irn: irn,
          ack_number: ack_no,
          ack_date: ack_date,
          signed_qr_code: qr,
          signed_invoice: jwt,
          irn_mode: mode,
          status: einvoice_status(invoice, "E-Invoice Generated")
        })
        |> Repo.update()
        |> case do
          {:ok, invoice} ->
            broadcast_change(invoice, :invoice_changed)
            Webhooks.publish("invoice.e_invoice_generated", invoice.id)

            Audit.log_event(:e_invoice_generated, "Invoice", invoice.id,
              label: invoice.invoice_number,
              details: Map.put(audit_details(invoice), :irn, irn)
            )

            {:ok, Repo.preload(invoice, :items, force: true)}

          {:error, changeset} ->
            {:error, changeset}
        end

      {:error, reason} ->
        mark_einvoice_failed(invoice, reason)
        {:error, reason}
    end
  end

  # A credited invoice is still a supply to register, but stays "Credited":
  # status also says whether anything is owed.
  defp einvoice_status(%Invoice{status: "Credited"}, _stamp), do: "Credited"
  defp einvoice_status(_invoice, stamp), do: stamp

  # Status is not a form field, so it is set directly.
  defp mark_einvoice_failed(invoice, reason) do
    status = einvoice_status(invoice, "E-Invoice Failed")

    with {:ok, failed} <- Repo.update(Ecto.Changeset.change(invoice, status: status)) do
      broadcast_change(failed, :invoice_changed)
      Webhooks.publish("invoice.e_invoice_failed", failed.id)

      Audit.log_event(:e_invoice_failed, "Invoice", failed.id,
        label: failed.invoice_number,
        details:
          Map.put(audit_details(failed), :reason, QuantumBilling.ErrorMessages.text(reason))
      )
    end
  end

  defp audit_details(invoice), do: audit_opts(invoice)[:details]

  @doc """
  Cancels an invoice. It keeps its number and leaves GSTR-1.

  Refused with `:already_cancelled`, `:paid` (needs a credit note), `:credited`
  (its credit notes already reverse it),
  `:irn_registered` or `:live_e_way_bill`. An expired or cancelled e-way
  bill does not block it (`EWayBills.live_bill_for_invoice/1`). `opts` carries
  audit fields.

  A Razorpay payment link is cancelled in the background
  (`QuantumBilling.Workers.PaymentLinkCancelWorker`), so an outage there does
  not hold up the cancellation.
  """
  def cancel_invoice(%Invoice{} = invoice, reason, opts \\ []) when is_binary(reason) do
    cond do
      invoice.status == "Cancelled" ->
        {:error, :already_cancelled}

      invoice.status == "Paid" ->
        {:error, :paid}

      invoice.status == "Credited" ->
        {:error, :credited}

      is_binary(invoice.irn) and not Invoice.demo_irn?(invoice) ->
        {:error, :irn_registered}

      QuantumBilling.EWayBills.live_bill_for_invoice(invoice.id) ->
        {:error, :live_e_way_bill}

      true ->
        with {:ok, cancelled} <- mark_cancelled(invoice) do
          QuantumBilling.Audit.log_event(
            :invoice_cancelled,
            "Invoice",
            cancelled.id,
            opts
            |> Keyword.put(:label, cancelled.invoice_number)
            |> Keyword.put(:details, %{
              "reason" => reason,
              "number" => cancelled.invoice_number
            })
          )

          broadcast_change(cancelled, :invoice_changed)
          Webhooks.publish("invoice.cancelled", cancelled.id)
          {:ok, cancelled}
        end
    end
  end

  @doc """
  Cancels the invoice's IRN, then the invoice: Rule 48(4) of the CGST Rules
  allows cancelling an IRN on the IRP within 24 hours of its acknowledgement.
  After that a credit note is the only way, and this refuses with
  `:statutory_window_expired`.

  `reason_code` is the IRP's ("1" to "4", see `Invoice.irn_cancellation_reasons/0`)
  and `remarks` are required, at most 100 characters. Refused, and nothing is
  sent to the IRP, while the invoice is Paid, Credited, Cancelled or Pending
  E-Invoice, has a credit or debit note, or has an active e-way bill.

  On success the invoice is Cancelled with the IRP's cancellation time, its
  payment link is cancelled, and `invoice.irn_cancelled` and
  `invoice.cancelled` are published. `opts` takes the acting `:user_id`.
  """
  def cancel_e_invoice(%Invoice{} = invoice, reason_code, remarks, opts \\ [])
      when is_binary(reason_code) and is_binary(remarks) do
    reason_code = String.trim(reason_code)
    remarks = String.trim(remarks)

    with :ok <- validate_irn_cancellation(reason_code, remarks),
         {:ok, cancelled} <- cancel_irn_locked(invoice.id, reason_code, remarks) do
      Audit.log_event(
        :invoice_irn_cancelled,
        "Invoice",
        cancelled.id,
        opts
        |> Keyword.take([:user_id, :api_key_id, :ip_address])
        |> Keyword.put(:label, cancelled.invoice_number)
        |> Keyword.put(:details, %{
          "irn" => cancelled.irn,
          "mode" => cancelled.irn_mode,
          "reason" => Invoice.irn_cancellation_label(reason_code),
          "remarks" => remarks,
          "number" => cancelled.invoice_number
        })
      )

      broadcast_change(cancelled, :invoice_changed)
      Webhooks.publish("invoice.irn_cancelled", cancelled.id)
      Webhooks.publish("invoice.cancelled", cancelled.id)
      {:ok, cancelled}
    end
  end

  defp validate_irn_cancellation(reason_code, remarks) do
    cond do
      reason_code not in Invoice.irn_cancellation_reason_codes() ->
        {:error, :invalid_cancellation_reason}

      remarks == "" ->
        {:error, :blank_cancellation_remarks}

      String.length(remarks) > 100 ->
        {:error, :cancellation_remarks_too_long}

      true ->
        :ok
    end
  end

  # The row stays locked from the checks through the IRP call, so a payment,
  # note or e-way bill cannot land in between. The IRP's cancel cannot be
  # undone, so if recording it fails, it is recorded again on its own rather
  # than leaving the IRN cancelled only on the portal.
  defp cancel_irn_locked(id, reason_code, remarks) do
    Repo.transaction(fn ->
      with %Invoice{} = locked <- lock_kept_invoice(id),
           :ok <- check_irn_cancellable(locked),
           {:ok, %{cancel_date: cancelled_at}} <-
             IRPClient.cancel_irn(locked, reason_code, remarks) do
        case record_irn_cancellation(locked, reason_code, remarks, cancelled_at) do
          {:ok, cancelled} -> cancelled
          {:error, _reason} -> Repo.rollback({:irp_cancelled, cancelled_at})
        end
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:error, {:irp_cancelled, cancelled_at}} ->
        record_after_irp(id, reason_code, remarks, cancelled_at)

      result ->
        result
    end
  end

  defp record_after_irp(id, reason_code, remarks, cancelled_at) do
    Repo.transaction(fn ->
      with %Invoice{} = locked <- lock_kept_invoice(id),
           {:ok, cancelled} <- record_irn_cancellation(locked, reason_code, remarks, cancelled_at) do
        cancelled
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, cancelled} ->
        {:ok, cancelled}

      {:error, reason} ->
        Logger.error(
          "[EInvoice] invoice #{id}: the IRP cancelled its IRN at #{cancelled_at}, " <>
            "but recording that failed: #{inspect(reason)}"
        )

        {:error, :irn_cancelled_unrecorded}
    end
  end

  defp lock_kept_invoice(id) do
    Repo.one(from(i in Invoice.kept(), where: i.id == ^id, lock: "FOR UPDATE")) ||
      {:error, :not_found}
  end

  defp check_irn_cancellable(%Invoice{} = invoice) do
    cond do
      invoice.status == "Cancelled" -> {:error, :already_cancelled}
      invoice.status == "Paid" -> {:error, :paid}
      invoice.status == "Credited" -> {:error, :credited}
      invoice.status == "Pending E-Invoice" -> {:error, :pending_einvoice}
      not is_binary(invoice.irn) or invoice.irn == "" -> {:error, :no_irn}
      Invoice.irn_cancelled?(invoice) -> {:error, :already_cancelled}
      has_active_credit_notes?(invoice.id) -> {:error, :has_notes}
      QuantumBilling.EWayBills.live_bill_for_invoice(invoice.id) -> {:error, :live_e_way_bill}
      not Invoice.within_24_hour_irn_window?(invoice) -> {:error, :statutory_window_expired}
      true -> :ok
    end
  end

  defp record_irn_cancellation(%Invoice{} = invoice, reason_code, remarks, cancelled_at) do
    changes = %{
      status: "Cancelled",
      irn_cancelled_at: cancelled_at,
      irn_cancellation_reason: reason_code,
      irn_cancellation_remarks: remarks
    }

    with {:ok, cancelled} <- invoice |> Ecto.Changeset.change(changes) |> Repo.update(),
         {:ok, _job} <- queue_payment_link_cancel(cancelled) do
      {:ok, cancelled}
    end
  end

  defp has_active_credit_notes?(invoice_id) do
    from(n in CreditNote,
      where: n.invoice_id == ^invoice_id and n.status != "Cancelled"
    )
    |> Repo.exists?()
  end

  # Locked and re-read, as Payments.reconcile_payment/3 does, so a payment that
  # lands at the same moment cannot be overwritten by the cancel, or the reverse.
  defp mark_cancelled(%Invoice{id: id}) do
    Repo.transaction(fn ->
      case Repo.one(from(i in Invoice.kept(), where: i.id == ^id, lock: "FOR UPDATE")) do
        %{status: "Paid"} -> Repo.rollback(:paid)
        %{status: "Credited"} -> Repo.rollback(:credited)
        %{status: "Cancelled"} -> Repo.rollback(:already_cancelled)
        nil -> Repo.rollback(:not_found)
        invoice -> cancel_unless_billed(invoice)
      end
    end)
  end

  # Checked again under the invoice lock, which issuing an e-way bill takes
  # too: a bill raised after `cancel_invoice/3`'s first check still blocks it.
  defp cancel_unless_billed(invoice) do
    if QuantumBilling.EWayBills.live_bill_for_invoice(invoice.id),
      do: Repo.rollback(:live_e_way_bill),
      else: cancel_and_queue_link(invoice)
  end

  defp cancel_and_queue_link(invoice) do
    with {:ok, cancelled} <-
           invoice |> Ecto.Changeset.change(status: "Cancelled") |> Repo.update(),
         {:ok, _job} <- queue_payment_link_cancel(cancelled) do
      cancelled
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp queue_payment_link_cancel(%Invoice{razorpay_payment_link_id: link_id} = invoice)
       when is_binary(link_id) and link_id != "" do
    %{"invoice_id" => invoice.id}
    |> QuantumBilling.Workers.PaymentLinkCancelWorker.new()
    |> Oban.insert()
  end

  defp queue_payment_link_cancel(_invoice), do: {:ok, :no_link}

  @doc """
  Moves an invoice to the Bin. Nothing is removed and the number is not reused.

  `opts` may carry `:user_id` for the audit entry.
  """
  def delete_invoice(%Invoice{} = invoice, opts \\ []) do
    invoice
    |> Invoice.bin_changeset()
    |> Repo.update()
    |> announce(:bin_invoice, opts)
  end

  @doc """
  Takes an invoice back out of the Bin.
  """
  def restore_invoice(%Invoice{} = invoice, opts \\ []) do
    invoice
    |> Invoice.restore_changeset()
    |> Repo.update()
    |> announce(:restore_invoice, opts)
  end

  @doc "Deletes a binned invoice for good. Its e-way bills and credit notes cascade."
  def purge_invoice(invoice, opts \\ [])

  def purge_invoice(%Invoice{deleted_at: nil}, _opts), do: {:error, :not_in_bin}

  def purge_invoice(%Invoice{} = invoice, opts) do
    invoice
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.foreign_key_constraint(:id,
      name: :bank_transactions_matched_invoice_id_fkey,
      message: "is matched to a reconciled bank transaction"
    )
    |> Repo.delete()
    |> announce(:purge_invoice, opts)
  end

  defp announce({:ok, invoice} = result, action, opts) do
    Audit.log_event(action, "Invoice", invoice.id,
      user_id: Keyword.get(opts, :user_id),
      label: invoice.invoice_number,
      details: %{
        invoice_number: invoice.invoice_number,
        client_name: invoice.client_name,
        # Whole units, as older entries in the log hold.
        grand_total: div(invoice.grand_total || 0, QuantumBilling.Currency.unit(invoice.currency))
      }
    )

    broadcast_change(invoice, :invoice_changed)
    result
  end

  defp announce({:error, _changeset} = result, _action, _opts), do: result

  defp with_company_snapshot(trusted, organization) do
    Map.merge(trusted, company_snapshot(organization))
  end

  @doc "The issuing company as trusted invoice fields, for the form's live preview."
  def company_snapshot(%Organization{} = organization) do
    %{
      company_name: organization.company_name,
      company_address: organization.address,
      company_gstin: organization.gstin,
      company_state: organization.state
    }
  end

  @doc "The design a new document is issued under: the chosen one, else the default."
  def resolve_template(attrs) do
    case template_id_from(attrs) do
      nil -> Templates.default_template()
      id -> Templates.get_template(id) || Templates.default_template()
    end
  end

  @doc "The template id and frozen layout a new document records for `template`."
  def layout_snapshot(template), do: with_layout_snapshot(%{}, template, nil)

  defp with_layout_snapshot(trusted, %{id: id, layout_xml: xml}, _organization) do
    Map.merge(trusted, %{template_id: id, layout_xml: xml})
  end

  # No design exists yet; freeze the default layout.
  defp with_layout_snapshot(trusted, nil, _organization) do
    Map.merge(trusted, %{template_id: nil, layout_xml: Catalog.classic() |> Layout.to_xml()})
  end

  # Judged by the stored status, so a sent invoice is never re-frozen.
  defp refresh_layout(attrs, %Invoice{status: "Draft"}) do
    with_layout_snapshot(%{}, resolve_template(attrs), Settings.get_organization())
  end

  defp refresh_layout(_attrs, %Invoice{}), do: %{}

  # A sent invoice keeps its design.
  defp drop_layout_unless_draft(attrs, %Invoice{status: "Draft"}), do: attrs

  defp drop_layout_unless_draft(attrs, %Invoice{}),
    do: Map.drop(attrs, ["template_id", :template_id])

  defp template_id_from(attrs) do
    case Map.get(attrs, "template_id", Map.get(attrs, :template_id)) do
      nil ->
        nil

      "" ->
        nil

      id when is_integer(id) ->
        id

      id when is_binary(id) ->
        case Integer.parse(id) do
          {n, ""} -> n
          _other -> nil
        end
    end
  end

  @doc """
  Subscribes the caller to invoice changes.
  """
  def subscribe, do: Events.subscribe(Events.invoices_topic())

  @doc "Subscribes the caller to one invoice's changes (for public pages)."
  def subscribe(invoice_id), do: Events.subscribe(Events.invoice_topic(invoice_id))

  @doc "Broadcasts an invoice change to the list topic and the invoice's own topic."
  def broadcast_change(invoice, event \\ :invoice_changed) do
    Events.broadcast(Events.invoices_topic(), {event, invoice})

    case invoice do
      %{id: id} when not is_nil(id) ->
        Events.broadcast(Events.invoice_topic(id), {event, invoice})

      _no_id ->
        :ok
    end
  end

  defdelegate invoice_types(), to: Invoice
  defdelegate payment_terms(), to: Invoice
end
