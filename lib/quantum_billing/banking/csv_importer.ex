defmodule QuantumBilling.Banking.CsvImporter do
  @moduledoc """
  Parses and validates CSV bank statements into normalized transaction attributes
  compatible with `QuantumBilling.Banking.create_statement_with_transactions/5`.

  Design invariants:
  - Enforces file-size (`max_bytes/0`) and data-row (`max_rows/0`) limits before
    persisting anything.
  - Parses CSV strictly (RFC 4180 quoting, unclosed-quote detection, consistent
    column width) so malformed rows are rejected rather than silently truncated.
  - Requires an explicit column mapping for `transaction_date`, `description`,
    `debit`, `credit`, and `currency` (`reference` is optional).
  - Converts decimal amounts to integer minor units using exact integer
    arithmetic against `QuantumBilling.Currency.exponent/1` (zero floats, no
    silent rounding).
  - Collects row-level validation errors and rejects the entire import if any
    row is invalid (no partial imports).
  """

  alias QuantumBilling.Banking
  alias QuantumBilling.Banking.BankStatement
  alias QuantumBilling.Currency
  alias QuantumBilling.Spreadsheet

  @required_fields ~w(transaction_date description debit credit currency)a
  @optional_fields ~w(reference)a
  @all_fields @required_fields ++ @optional_fields
  @allowed_mapping_keys @all_fields ++ Enum.map(@all_fields, &Atom.to_string/1)
  @max_error_rows 50
  @max_bigint_amount 9_223_372_036_854_775_807

  @months %{
    "jan" => 1,
    "feb" => 2,
    "mar" => 3,
    "apr" => 4,
    "may" => 5,
    "jun" => 6,
    "jul" => 7,
    "aug" => 8,
    "sep" => 9,
    "oct" => 10,
    "nov" => 11,
    "dec" => 12
  }

  @type column_ref :: String.t() | non_neg_integer()
  @type column_mapping :: %{optional(atom() | String.t()) => column_ref()}

  @doc "Maximum accepted CSV byte size."
  def max_bytes, do: Spreadsheet.max_bytes()

  @doc "Maximum accepted CSV data row count (excluding header)."
  def max_rows, do: Spreadsheet.max_rows()

  @doc "Required fields in a column mapping."
  def required_fields, do: @required_fields

  @doc """
  Reads CSV headers and up to 5 sample rows for column-mapping UIs.
  """
  @spec parse_headers(binary(), keyword()) :: {:ok, map()} | {:error, map()}
  def parse_headers(csv_bytes, opts \\ []) when is_binary(csv_bytes) do
    with {:ok, %{headers: headers, rows: rows}} <- parse_csv_table(csv_bytes, opts) do
      sample_rows =
        rows
        |> Enum.take(5)
        |> Enum.map(fn {_row_num, cells} -> cells end)

      {:ok, %{headers: headers, sample_rows: sample_rows, total_rows: length(rows)}}
    end
  end

  @doc """
  Parses and validates `csv_bytes` using `column_mapping`.

  Options:
  - `:max_bytes` — overrides `max_bytes/0`
  - `:max_rows` — overrides `max_rows/0`
  - `:date_format` — `:auto` (default), `:iso8601`, `:dmy`, or `:mdy`
  - `:expected_currency` — if given (e.g., from statement attrs), every row's
    currency must match it after normalization.
  """
  @spec parse(binary(), column_mapping(), keyword()) :: {:ok, map()} | {:error, map()}
  def parse(csv_bytes, column_mapping, opts \\ [])
      when is_binary(csv_bytes) and is_map(column_mapping) do
    date_format = Keyword.get(opts, :date_format, :auto)

    with {:ok, expected_currency} <-
           normalize_expected_currency(Keyword.get(opts, :expected_currency)),
         :ok <- validate_expected_currency(expected_currency),
         {:ok, %{headers: headers, rows: rows}} <- parse_csv_table(csv_bytes, opts),
         {:ok, resolved_mapping} <- resolve_mapping(column_mapping, headers),
         {:ok, transactions, statement_currency} <-
           validate_rows(rows, resolved_mapping, length(headers), date_format, expected_currency) do
      {:ok,
       %{
         headers: headers,
         transactions: transactions,
         total_rows: length(transactions),
         currency: statement_currency,
         file_fingerprint: BankStatement.file_fingerprint(csv_bytes)
       }}
    end
  end

  @doc """
  Parses, validates, and atomically persists a CSV bank statement and its
  transactions via `Banking.create_statement_with_transactions/5`.
  """
  @spec import(
          QuantumBilling.Accounts.Scope.t(),
          binary(),
          map(),
          column_mapping(),
          keyword()
        ) ::
          {:ok, BankStatement.t()} | {:error, term()}
  def import(scope, csv_bytes, statement_attrs, column_mapping, opts \\ [])
      when is_binary(csv_bytes) and is_map(statement_attrs) and is_map(column_mapping) do
    with :ok <- Banking.authorize_owner(scope) do
      {parse_opts, import_opts} =
        Keyword.split(opts, [:max_bytes, :max_rows, :date_format, :expected_currency])

      explicit_currency =
        Map.get(statement_attrs, :currency) || Map.get(statement_attrs, "currency")

      parse_opts =
        Keyword.put_new(parse_opts, :expected_currency, explicit_currency)

      with {:ok, parsed} <- parse(csv_bytes, column_mapping, parse_opts) do
        stmt_attrs =
          if explicit_currency in [nil, ""] do
            put_currency(statement_attrs, parsed.currency)
          else
            statement_attrs
          end

        trusted = %{file_fingerprint: parsed.file_fingerprint}

        Banking.create_statement_with_transactions(
          scope,
          stmt_attrs,
          parsed.transactions,
          trusted,
          import_opts
        )
      end
    end
  end

  defp put_currency(attrs, currency) do
    if Enum.any?(Map.keys(attrs), &is_binary/1) do
      Map.put(attrs, "currency", currency)
    else
      Map.put(attrs, :currency, currency)
    end
  end

  # ── CSV Parsing ────────────────────────────────────────────────────────────

  defp parse_csv_table(csv_bytes, opts) do
    limit_bytes = Keyword.get(opts, :max_bytes, max_bytes())
    limit_rows = Keyword.get(opts, :max_rows, max_rows())

    cond do
      byte_size(csv_bytes) == 0 ->
        {:error, %{type: :empty_file, message: "The CSV file is empty."}}

      byte_size(csv_bytes) > limit_bytes ->
        {:error,
         %{
           type: :file_too_large,
           message: "The CSV file exceeds the #{limit_bytes} byte limit."
         }}

      true ->
        with {:ok, text} <- decode_text(csv_bytes),
             {:ok, raw_rows} <- strict_parse_csv(text) do
          build_table(raw_rows, limit_rows)
        end
    end
  end

  defp decode_text(<<0xEF, 0xBB, 0xBF, rest::binary>>), do: decode_text(rest)

  defp decode_text(<<0xFF, 0xFE, rest::binary>>),
    do: convert_unicode(rest, {:utf16, :little})

  defp decode_text(<<0xFE, 0xFF, rest::binary>>),
    do: convert_unicode(rest, {:utf16, :big})

  defp decode_text(binary) do
    if String.valid?(binary) do
      {:ok, binary}
    else
      {:error,
       %{
         type: :invalid_encoding,
         message: "The CSV file must be valid UTF-8 or UTF-16 text."
       }}
    end
  end

  defp convert_unicode(binary, encoding) do
    case :unicode.characters_to_binary(binary, encoding) do
      converted when is_binary(converted) ->
        {:ok, converted}

      _error ->
        {:error,
         %{
           type: :invalid_encoding,
           message: "The CSV file could not be decoded as valid Unicode text."
         }}
    end
  end

  defp strict_parse_csv(text) do
    if String.trim(text) == "" do
      {:error, %{type: :empty_file, message: "The CSV file is empty."}}
    else
      sep = sniff_separator(text)
      csv(text, sep, :start, [], [], [], 1, 1)
    end
  end

  defp sniff_separator(text) do
    counts = count_header_delimiters(text, false, %{?, => 0, ?; => 0, ?\t => 0})

    [?,, ?;, ?\t]
    |> Enum.max_by(&Map.fetch!(counts, &1))
  end

  defp count_header_delimiters(<<?", ?", rest::binary>>, true, counts),
    do: count_header_delimiters(rest, true, counts)

  defp count_header_delimiters(<<?", rest::binary>>, in_quote?, counts),
    do: count_header_delimiters(rest, not in_quote?, counts)

  defp count_header_delimiters(<<byte, _rest::binary>>, false, counts)
       when byte in [?\n, ?\r],
       do: counts

  defp count_header_delimiters(<<byte, rest::binary>>, false, counts)
       when byte in [?,, ?;, ?\t],
       do: count_header_delimiters(rest, false, Map.update!(counts, byte, &(&1 + 1)))

  defp count_header_delimiters(<<_byte, rest::binary>>, in_quote?, counts),
    do: count_header_delimiters(rest, in_quote?, counts)

  defp count_header_delimiters(<<>>, _in_quote?, counts), do: counts

  # Strict RFC 4180 state machine:
  # - :start  -> beginning of a field
  # - :plain  -> inside an unquoted field
  # - :quoted -> inside a quoted field (started at `quote_row`)
  # - :closed -> immediately after closing quote; only separator, newline, or EOF allowed
  defp csv(<<?", ?", rest::binary>>, sep, :quoted, field, row, rows, line, quote_row),
    do: csv(rest, sep, :quoted, [?" | field], row, rows, line, quote_row)

  defp csv(<<?", rest::binary>>, sep, :quoted, field, row, rows, line, _quote_row),
    do: csv(rest, sep, :closed, field, row, rows, line, line)

  defp csv(<<?\r, ?\n, rest::binary>>, sep, :quoted, field, row, rows, line, quote_row),
    do: csv(rest, sep, :quoted, [?\n, ?\r | field], row, rows, line + 1, quote_row)

  defp csv(<<byte, rest::binary>>, sep, :quoted, field, row, rows, line, quote_row)
       when byte in [?\n, ?\r],
       do: csv(rest, sep, :quoted, [byte | field], row, rows, line + 1, quote_row)

  defp csv(<<byte, rest::binary>>, sep, :quoted, field, row, rows, line, quote_row),
    do: csv(rest, sep, :quoted, [byte | field], row, rows, line, quote_row)

  defp csv(<<?", rest::binary>>, sep, :start, field, row, rows, line, _quote_row),
    do: csv(rest, sep, :quoted, field, row, rows, line, line)

  defp csv(<<?", _rest::binary>>, _sep, _state, _field, _row, _rows, line, _quote_row) do
    {:error,
     %{
       type: :malformed_csv,
       row: line,
       message: "Unexpected quote character on row #{line}."
     }}
  end

  defp csv(<<sep, rest::binary>>, sep, _state, field, row, rows, line, quote_row),
    do: csv(rest, sep, :start, [], [cell(field) | row], rows, line, quote_row)

  defp csv(<<?\r, ?\n, rest::binary>>, sep, _state, field, row, rows, line, _quote_row),
    do: csv(rest, sep, :start, [], [], [{line, end_row(field, row)} | rows], line + 1, line + 1)

  defp csv(<<byte, rest::binary>>, sep, _state, field, row, rows, line, _quote_row)
       when byte in [?\n, ?\r],
       do:
         csv(rest, sep, :start, [], [], [{line, end_row(field, row)} | rows], line + 1, line + 1)

  defp csv(<<_byte, _rest::binary>>, _sep, :closed, _field, _row, _rows, line, _quote_row) do
    {:error,
     %{
       type: :malformed_csv,
       row: line,
       message: "Unexpected character after closing quote on row #{line}."
     }}
  end

  defp csv(<<byte, rest::binary>>, sep, _plain, field, row, rows, line, quote_row),
    do: csv(rest, sep, :plain, [byte | field], row, rows, line, quote_row)

  defp csv(<<>>, _sep, :quoted, _field, _row, _rows, _line, quote_row) do
    {:error,
     %{
       type: :malformed_csv,
       row: quote_row,
       message: "Unclosed quoted field starting on row #{quote_row}."
     }}
  end

  defp csv(<<>>, _sep, _state, [], [], rows, _line, _quote_row),
    do: {:ok, Enum.reverse(rows)}

  defp csv(<<>>, _sep, _state, field, row, rows, line, _quote_row),
    do: {:ok, Enum.reverse([{line, end_row(field, row)} | rows])}

  defp cell(field), do: field |> Enum.reverse() |> IO.iodata_to_binary() |> String.trim()
  defp end_row(field, row), do: Enum.reverse([cell(field) | row])

  defp build_table(raw_rows, limit_rows) do
    non_blank_rows =
      Enum.reject(raw_rows, fn {_line, cells} -> Enum.all?(cells, &(&1 == "")) end)

    case non_blank_rows do
      [] ->
        {:error, %{type: :empty_file, message: "The CSV file is empty."}}

      [{_header_line, _headers}] ->
        {:error,
         %{type: :no_data_rows, message: "The CSV file has a header row but no transactions."}}

      [{_header_line, headers} | data_rows] when length(data_rows) > limit_rows ->
        _ = headers

        {:error,
         %{
           type: :too_many_rows,
           message:
             "The CSV file has #{length(data_rows)} rows, exceeding the #{limit_rows} row limit."
         }}

      [{_header_line, headers} | data_rows] ->
        {:ok, %{headers: Enum.map(headers, &clean_text/1), rows: data_rows}}
    end
  end

  # ── Column Mapping ─────────────────────────────────────────────────────────

  defp resolve_mapping(column_mapping, headers) do
    unknown =
      column_mapping
      |> Map.keys()
      |> Enum.reject(&(&1 in @allowed_mapping_keys))

    if unknown != [] do
      {:error,
       %{
         type: :invalid_mapping,
         unknown: unknown,
         message: "Unknown column mapping key(s): #{Enum.map_join(unknown, ", ", &to_string/1)}."
       }}
    else
      normalized_mapping = normalize_mapping_keys(column_mapping)

      missing =
        Enum.filter(@required_fields, fn field ->
          case Map.get(normalized_mapping, field) do
            nil -> true
            "" -> true
            _ -> false
          end
        end)

      if missing != [] do
        {:error,
         %{
           type: :invalid_mapping,
           missing: missing,
           message: "Missing required column mapping for: #{Enum.join(missing, ", ")}."
         }}
      else
        resolve_columns(normalized_mapping, headers)
      end
    end
  end

  defp normalize_mapping_keys(mapping) do
    Enum.reduce(@all_fields, %{}, fn field, acc ->
      val = Map.get(mapping, field) || Map.get(mapping, Atom.to_string(field))
      if val in [nil, ""], do: acc, else: Map.put(acc, field, val)
    end)
  end

  defp resolve_columns(mapping, headers) do
    header_count = length(headers)

    {resolved, errors} =
      Enum.reduce(mapping, {%{}, []}, fn {field, ref}, {acc, errs} ->
        case find_column_index(ref, headers, header_count) do
          {:ok, idx} -> {Map.put(acc, field, idx), errs}
          {:error, msg} -> {acc, ["#{field}: #{msg}" | errs]}
        end
      end)

    cond do
      errors != [] ->
        {:error,
         %{
           type: :invalid_mapping,
           message: errors |> Enum.reverse() |> Enum.join("; ")
         }}

      duplicate_column_assignments?(resolved) ->
        {:error,
         %{
           type: :invalid_mapping,
           message: "Each mapped field must point to a distinct CSV column."
         }}

      true ->
        {:ok, resolved}
    end
  end

  defp find_column_index(idx, _headers, header_count)
       when is_integer(idx) and idx >= 0 and idx < header_count do
    {:ok, idx}
  end

  defp find_column_index(idx, _headers, _header_count) when is_integer(idx) do
    {:error, "column index #{idx} is out of bounds"}
  end

  defp find_column_index(name, headers, _header_count) when is_binary(name) do
    target = name |> clean_text() |> String.downcase()

    matches =
      headers
      |> Enum.with_index()
      |> Enum.filter(fn {h, _idx} -> String.downcase(String.trim(h)) == target end)

    case matches do
      [{_h, idx}] -> {:ok, idx}
      [] -> {:error, "column #{inspect(name)} was not found in CSV headers"}
      _many -> {:error, "column #{inspect(name)} is ambiguous (appears multiple times)"}
    end
  end

  defp find_column_index(other, _headers, _header_count) do
    {:error, "invalid column reference #{inspect(other)}"}
  end

  defp duplicate_column_assignments?(resolved) do
    indices = Map.values(resolved)
    length(indices) != length(Enum.uniq(indices))
  end

  # ── Row Validation & Conversion ────────────────────────────────────────────

  defp validate_rows(rows, mapping, expected_width, date_format, expected_currency) do
    {transactions, errors, inferred_currency} =
      Enum.reduce(rows, {[], [], expected_currency}, fn {row_num, cells},
                                                        {txs, errs, active_currency} ->
        if length(cells) != expected_width do
          err = %{
            row: row_num,
            field: :row,
            message: "Row #{row_num} has #{length(cells)} columns, expected #{expected_width}."
          }

          {txs, [err | errs], active_currency}
        else
          case validate_row(row_num, cells, mapping, date_format, active_currency) do
            {:ok, tx} ->
              {[tx | txs], errs, active_currency || tx.currency}

            {:error, row_errs, detected_currency} ->
              {txs, Enum.reverse(row_errs) ++ errs, active_currency || detected_currency}
          end
        end
      end)

    case Enum.reverse(errors) do
      [] ->
        {:ok, Enum.reverse(transactions), inferred_currency}

      all_errors ->
        capped = Enum.take(all_errors, @max_error_rows)

        {:error,
         %{
           type: :invalid_rows,
           errors: capped,
           total_errors: length(all_errors),
           message: format_row_errors(capped, length(all_errors))
         }}
    end
  end

  defp validate_row(row_num, cells, mapping, date_format, expected_currency) do
    raw_date = Enum.at(cells, mapping.transaction_date, "")
    raw_desc = Enum.at(cells, mapping.description, "")
    raw_debit = Enum.at(cells, mapping.debit, "")
    raw_credit = Enum.at(cells, mapping.credit, "")
    raw_currency = Enum.at(cells, mapping.currency, "")

    raw_ref =
      if Map.has_key?(mapping, :reference), do: Enum.at(cells, mapping.reference, ""), else: ""

    errors = []

    {date_val, errors} =
      case parse_date(raw_date, date_format) do
        {:ok, date} -> {date, errors}
        {:error, msg} -> {nil, [%{row: row_num, field: :transaction_date, message: msg} | errors]}
      end

    {desc_val, errors} =
      case normalize_description(raw_desc) do
        {:ok, desc} -> {desc, errors}
        {:error, msg} -> {nil, [%{row: row_num, field: :description, message: msg} | errors]}
      end

    {ref_val, errors} =
      case normalize_reference(raw_ref) do
        {:ok, ref} -> {ref, errors}
        {:error, msg} -> {nil, [%{row: row_num, field: :reference, message: msg} | errors]}
      end

    {currency_val, errors} =
      case parse_currency(raw_currency, expected_currency) do
        {:ok, code} -> {code, errors}
        {:error, msg} -> {nil, [%{row: row_num, field: :currency, message: msg} | errors]}
      end

    {amount_val, direction_val, errors} =
      if currency_val do
        case parse_debit_credit(raw_debit, raw_credit, currency_val) do
          {:ok, amount, direction} ->
            {amount, direction, errors}

          {:error, field, msg} ->
            {nil, nil, [%{row: row_num, field: field, message: msg} | errors]}
        end
      else
        {nil, nil, errors}
      end

    if errors == [] do
      {:ok,
       %{
         transaction_date: date_val,
         description: desc_val,
         reference: ref_val,
         amount: amount_val,
         direction: direction_val,
         currency: currency_val
       }}
    else
      {:error, Enum.reverse(errors), currency_val}
    end
  end

  # ── Field Parsers ──────────────────────────────────────────────────────────

  defp parse_date("", _format), do: {:error, "Transaction date is required."}

  defp parse_date(raw, format) do
    trimmed = String.trim(raw)

    case try_parse_date(trimmed, format) do
      {:ok, date} -> {:ok, date}
      :error -> {:error, "Invalid transaction date #{inspect(trimmed)}."}
    end
  end

  defp try_parse_date(str, :iso8601), do: parse_iso_date(str)
  defp try_parse_date(str, :dmy), do: parse_dmy_date(str)
  defp try_parse_date(str, :mdy), do: parse_mdy_date(str)

  defp try_parse_date(str, :auto) do
    with :error <- parse_iso_date(str),
         :error <- parse_dmy_date(str) do
      parse_named_month_date(str)
    end
  end

  defp parse_iso_date(str) do
    case Regex.run(~r/^(\d{4})[-\/](\d{2})[-\/](\d{2})$/, str) do
      [_, y, m, d] -> build_date(y, m, d)
      _ -> :error
    end
  end

  defp parse_dmy_date(str) do
    case Regex.run(~r/^(\d{2})[-\/](\d{2})[-\/](\d{4})$/, str) do
      [_, d, m, y] -> build_date(y, m, d)
      _ -> :error
    end
  end

  defp parse_mdy_date(str) do
    case Regex.run(~r/^(\d{2})[-\/](\d{2})[-\/](\d{4})$/, str) do
      [_, m, d, y] -> build_date(y, m, d)
      _ -> :error
    end
  end

  defp parse_named_month_date(str) do
    case Regex.run(~r/^(\d{1,2})[-\s]([A-Za-z]{3})[-\s](\d{4})$/, str) do
      [_, d, mon, y] ->
        case Map.get(@months, String.downcase(mon)) do
          nil -> :error
          m -> build_date(String.to_integer(y), m, String.to_integer(d))
        end

      _ ->
        :error
    end
  end

  defp build_date(y, m, d) when is_binary(y),
    do: build_date(String.to_integer(y), String.to_integer(m), String.to_integer(d))

  defp build_date(y, m, d) do
    case Date.new(y, m, d) do
      {:ok, date} -> {:ok, date}
      {:error, _} -> :error
    end
  end

  defp normalize_expected_currency(nil), do: {:ok, nil}
  defp normalize_expected_currency(""), do: {:ok, nil}

  defp normalize_expected_currency(code) when is_binary(code) do
    case String.trim(code) do
      "" -> {:ok, nil}
      trimmed -> {:ok, String.upcase(trimmed)}
    end
  end

  defp normalize_expected_currency(other) do
    {:error,
     %{type: :invalid_currency, message: "Unsupported statement currency #{inspect(other)}."}}
  end

  defp validate_expected_currency(nil), do: :ok

  defp validate_expected_currency(code) do
    if Currency.supported?(code) do
      :ok
    else
      {:error,
       %{type: :invalid_currency, message: "Unsupported statement currency #{inspect(code)}."}}
    end
  end

  defp parse_currency(raw, expected_currency) do
    code = raw |> String.trim() |> String.upcase()

    cond do
      code == "" ->
        {:error, "Currency is required."}

      not Currency.supported?(code) ->
        {:error, "Unsupported currency #{inspect(code)}."}

      expected_currency && code != expected_currency ->
        {:error, "Currency #{code} does not match statement currency #{expected_currency}."}

      true ->
        {:ok, code}
    end
  end

  defp parse_debit_credit(raw_debit, raw_credit, currency) do
    with {:ok, debit} <- parse_cell_amount(raw_debit, :debit, currency),
         {:ok, credit} <- parse_cell_amount(raw_credit, :credit, currency) do
      cond do
        debit > 0 and credit > 0 ->
          {:error, :amount, "Row cannot have both positive debit and positive credit amounts."}

        debit == 0 and credit == 0 ->
          {:error, :amount, "Row must have a positive debit or credit amount."}

        credit > 0 ->
          {:ok, credit, "credit"}

        debit > 0 ->
          {:ok, debit, "debit"}
      end
    end
  end

  # Exact string-to-minor-unit integer conversion; never uses floating-point math.
  defp parse_cell_amount(raw, field, currency) do
    cleaned = raw |> String.trim() |> String.replace(",", "")

    cond do
      cleaned == "" ->
        {:ok, 0}

      String.starts_with?(cleaned, "-") or
          (String.starts_with?(cleaned, "(") and String.ends_with?(cleaned, ")")) ->
        {:error, field, "Amount #{inspect(raw)} cannot be negative."}

      not Regex.match?(~r/^\d+(?:\.\d+)?$/, cleaned) ->
        {:error, field, "Malformed amount #{inspect(raw)}."}

      true ->
        exponent = Currency.exponent(currency)
        unit = Integer.pow(10, exponent)

        minor =
          case String.split(cleaned, ".", parts: 2) do
            [whole] ->
              {:ok, String.to_integer(whole) * unit}

            [whole, frac] when byte_size(frac) <= exponent ->
              padded = String.pad_trailing(frac, exponent, "0")
              {:ok, String.to_integer(whole) * unit + String.to_integer(padded)}

            [_whole, _frac] ->
              {:error, field,
               "Amount #{inspect(raw)} exceeds #{exponent} decimal places for #{currency}."}
          end

        case minor do
          {:ok, value} when value > @max_bigint_amount ->
            {:error, field, "Amount #{inspect(raw)} exceeds the maximum supported amount."}

          other ->
            other
        end
    end
  end

  defp normalize_description(raw) do
    cleaned = clean_text(raw)

    if cleaned == "" do
      {:error, "Description is required."}
    else
      {:ok, cleaned}
    end
  end

  defp normalize_reference(raw) do
    case clean_text(raw) do
      "" ->
        {:ok, nil}

      ref when byte_size(ref) > 255 ->
        {:error, "Reference exceeds 255 characters."}

      ref ->
        {:ok, ref}
    end
  end

  defp clean_text(raw) do
    raw
    |> String.replace(~r/[\x00-\x1F\x7F]/u, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp format_row_errors(errors, total) do
    summary =
      errors
      |> Enum.take(5)
      |> Enum.map_join("; ", fn err -> "Row #{err.row} (#{err.field}): #{err.message}" end)

    if total > 5 do
      "#{summary} (and #{total - 5} more error(s))"
    else
      summary
    end
  end
end
