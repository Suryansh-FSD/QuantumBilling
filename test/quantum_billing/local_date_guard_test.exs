defmodule QuantumBilling.LocalDateGuardTest do
  # Business dates must come from `QuantumBilling.Compliance.local_date/0`, which
  # follows the organization's timezone. `Date.utc_today/0` gives the UTC day,
  # which is a different calendar day for part of every day in India.
  use ExUnit.Case, async: true

  # Files that may call `Date.utc_today/0` on purpose, with the reason.
  @allowed %{}

  test "lib/ reads business dates from Compliance.local_date/0, not Date.utc_today/0" do
    offenders =
      "lib/**/*.{ex,exs,heex}"
      |> Path.wildcard()
      |> Enum.reject(&Map.has_key?(@allowed, &1))
      |> Enum.flat_map(fn path ->
        path
        |> File.read!()
        |> String.split("\n")
        |> Enum.with_index(1)
        |> Enum.filter(fn {line, _} -> line =~ ~r/\bDate\.utc_today\b/ end)
        |> Enum.map(fn {line, number} -> "#{path}:#{number}: #{String.trim(line)}" end)
      end)

    assert offenders == [],
           """
           Use QuantumBilling.Compliance.local_date/0 instead of Date.utc_today/0, \
           or add the file to @allowed in this test with a reason:

           #{Enum.join(offenders, "\n")}
           """
  end
end
