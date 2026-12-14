defmodule QuantumBilling.Settings.DocumentCounter do
  @moduledoc "Tenant counters and number rendering for financial-year document series."

  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]

  alias QuantumBilling.Compliance
  alias QuantumBilling.Repo
  alias QuantumBilling.Settings.Organization

  @series ~w(invoice credit debit quotation)
  @settings %{
    "invoice" => {:invoice_prefix, :invoice_next_number, "INV"},
    "credit" => {:credit_note_prefix, :credit_note_next_number, "CN"},
    "debit" => {:debit_note_prefix, :debit_note_next_number, "DN"},
    "quotation" => {:quotation_prefix, :quotation_next_number, "QT"}
  }
  @year_tokens ["{FY}", "{FYYY}"]
  @token_pattern ~r/\{(?:FY|FYYY|YY|MM)\}/

  schema "document_counters" do
    field :series, :string
    field :period_key, :string
    field :next_number, :integer, default: 1
  end

  @doc "The key for the document's financial year, or all for a fixed series."
  def period_key(prefix, %Date{} = date) do
    if String.contains?(prefix, @year_tokens) do
      financial_period(date)
    else
      "all"
    end
  end

  def valid_prefix?(prefix) do
    replaced = Regex.replace(@token_pattern, prefix, "1")

    Regex.match?(~r/\A[A-Za-z1-9][A-Za-z0-9\/-]*\z/, replaced) and
      (replaced != prefix or String.length(prefix) <= 12)
  end

  defp financial_period(date) do
    {start, finish} = Compliance.financial_year(date)
    "#{start.year}-#{two_digits(rem(finish.year, 100))}"
  end

  @doc "Returns the next number without reserving it."
  def preview(organization, series, date) do
    {prefix, legacy_next, _field} = series_settings(organization, series)
    period = period_key(prefix, date)

    next =
      if period == "all" do
        legacy_next
      else
        Repo.one(
          from counter in __MODULE__,
            where: counter.series == ^series and counter.period_key == ^period,
            select: counter.next_number
        ) || 1
      end

    render(prefix, date, next, organization.invoice_number_padding)
  end

  @doc "Reserves a number while the caller holds the organization lock."
  def issue(organization, series, date) do
    unless Repo.in_transaction?(), do: raise(ArgumentError, "allocation requires a transaction")

    {prefix, legacy_next, field} = series_settings(organization, series)
    period = period_key(prefix, date)
    initial = if period == "all", do: legacy_next, else: 1

    with {:ok, number, next} <-
           allocate_for_period(
             series,
             period,
             prefix,
             date,
             organization.invoice_number_padding,
             initial
           ) do
      # Preserve the editable legacy counter and keep the all-period row in step.
      if period == "all" do
        organization |> change(%{field => next}) |> Repo.insert_or_update!()
      end

      {:ok, number, period}
    end
  end

  @doc "Keeps legacy settings edits and their all-period counters in the same transaction."
  def sync_legacy(changes) do
    rows =
      for {series, {_prefix, field, _default}} <- @settings,
          {:ok, next} <- [Map.fetch(changes, field)] do
        %{series: series, period_key: "all", next_number: next}
      end

    Repo.insert_all(__MODULE__, rows,
      on_conflict: {:replace, [:next_number]},
      conflict_target: [:series, :period_key]
    )
  end

  def assign_next(
        %Ecto.Changeset{valid?: true} = changeset,
        organization,
        series,
        date_field,
        number_field
      ) do
    case issue(organization, series, get_field(changeset, date_field)) do
      {:ok, number, period} ->
        change(changeset, %{number_field => number, numbering_period: period})

      {:error, :invalid_document_number} ->
        add_error(changeset, number_field, "would exceed the numbering limit; check Settings")
    end
  end

  def assign_next(changeset, _organization, _series, _date_field, _number_field), do: changeset

  @doc "Refuses a date edit that would put a numbered document in a different period."
  def keep_numbering_period(changeset, date_field) do
    with period when period not in [nil, "all"] <- get_field(changeset, :numbering_period),
         {:ok, %Date{} = date} <- fetch_change(changeset, date_field),
         false <- financial_period(date) == period do
      add_error(
        changeset,
        date_field,
        "cannot move a numbered document to another financial year"
      )
    else
      _ -> changeset
    end
  end

  defp series_settings(organization, series) do
    {prefix, field, default} = Map.fetch!(@settings, series)
    {Map.get(organization, prefix) || default, Map.get(organization, field) || 1, field}
  end

  @doc "Rebuilds missing counters from restored documents without lowering saved counters."
  def restore_missing(data, organization) do
    documents = [
      {"invoice", "invoice_number", data["invoices"] || []},
      {"quotation", "number", data["quotations"] || []},
      {"credit", "note_number",
       Enum.filter(data["credit_notes"] || [], &(&1["note_type"] == "Credit"))},
      {"debit", "note_number",
       Enum.filter(data["credit_notes"] || [], &(&1["note_type"] == "Debit"))}
    ]

    counters =
      for {series, field, rows} <- documents,
          row <- rows,
          [number] <- [Regex.run(~r/\d+\z/, row[field] || "")],
          period = row["numbering_period"] || "all",
          reduce: %{} do
        acc ->
          Map.update(
            acc,
            {series, period},
            String.to_integer(number) + 1,
            &max(&1, String.to_integer(number) + 1)
          )
      end

    rows =
      Enum.map(counters, fn {{series, period}, next} ->
        {_prefix, legacy_next, _field} = series_settings(organization, series)
        next = if period == "all", do: max(next, legacy_next), else: next
        %{series: series, period_key: period, next_number: next}
      end)

    {count, missing} =
      Repo.insert_all(__MODULE__, rows,
        on_conflict: :nothing,
        conflict_target: [:series, :period_key],
        returning: [:series, :period_key, :next_number]
      )

    legacy =
      for %{series: series, period_key: "all", next_number: next} <- missing || [], into: %{} do
        {_prefix, _legacy_next, field} = series_settings(organization, series)
        {field, next}
      end

    if map_size(legacy) > 0, do: organization |> change(legacy) |> Repo.insert_or_update!()
    count
  end

  @doc "Renders the number and checks GST's document-number format and length."
  def render(prefix, %Date{} = date, number, padding)
      when is_binary(prefix) and is_integer(number) and number > 0 and
             (is_nil(padding) or (is_integer(padding) and padding >= 0)) do
    document_number = render_candidate(prefix, date, number, padding)

    if Compliance.document_number_valid?(document_number),
      do: {:ok, document_number},
      else: {:error, :invalid_document_number}
  end

  def render(_prefix, _date, _number, _padding), do: {:error, :invalid_document_number}

  def render_candidate(prefix, date, number, padding) do
    {start, finish} = Compliance.financial_year(date)
    first = two_digits(rem(start.year, 100))
    last = two_digits(rem(finish.year, 100))

    tokens = %{
      "{FY}" => "#{first}-#{last}",
      "{FYYY}" => "#{start.year}-#{last}",
      "{YY}" => two_digits(rem(date.year, 100)),
      "{MM}" => two_digits(date.month)
    }

    rendered = Regex.replace(@token_pattern, prefix, &Map.fetch!(tokens, &1))

    if rendered != prefix and String.ends_with?(rendered, ["/", "-"]) do
      rendered <> String.pad_leading(Integer.to_string(number), padding || 0, "0")
    else
      Organization.document_number(rendered, number, padding)
    end
  end

  @doc """
  Advances a financial-year counter in the caller's transaction.

  The issuer must take its organization lock first and roll back its transaction
  if issuing the document fails. Fixed series still use the organization counter.
  """
  def allocate(series, prefix, %Date{} = date, padding) when series in @series do
    unless Repo.in_transaction?(), do: raise(ArgumentError, "allocation requires a transaction")

    case period_key(prefix, date) do
      "all" ->
        {:error, :legacy_series}

      period ->
        with {:ok, number, _next} <-
               allocate_for_period(series, period, prefix, date, padding, 1),
             do: {:ok, number, period}
    end
  end

  defp allocate_for_period(series, period, prefix, date, padding, initial) do
    Repo.insert_all(
      __MODULE__,
      [%{series: series, period_key: period, next_number: initial}],
      on_conflict: :nothing,
      conflict_target: [:series, :period_key]
    )

    counter =
      Repo.one!(
        from counter in __MODULE__,
          where: counter.series == ^series and counter.period_key == ^period,
          lock: "FOR UPDATE"
      )

    case render(prefix, date, counter.next_number, padding) do
      {:ok, number} ->
        next = counter.next_number + 1

        counter
        |> change(next_number: next)
        |> Repo.update!()

        {:ok, number, next}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp two_digits(value), do: value |> Integer.to_string() |> String.pad_leading(2, "0")
end
