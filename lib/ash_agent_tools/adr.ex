# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Adr do
  @moduledoc """
  A host's architecture decision register, read from `docs/adr/`: what each
  record says about itself (number, title, status) and how records relate
  (`Supersedes`, `Amends`, `superseded by`). Pure reads; nothing is written.

  The register is the source of an ADR's status. Everything else that shows a
  status (the domain map, an index row) derives it from here, so a status can
  change in one place.

  ## Record format

      # ADR NNNN — Title

      - **Status:** proposed | accepted … | rejected … | superseded by ADR NNNN …
      - **Date:** YYYY-MM-DD

  The MADR-style `# NNNN. Title` heading and unbolded `- Status:` fields read
  the same way.
      - **Supersedes:** ADR NNNN …        (optional)
      - **Amends:** ADR NNNN …            (optional)

  Only the first word of a status is its *family*; the rest is prose the
  record owns. An `ADR NNNN` qualified by a repository or package name
  (`ash_enterprise ADR 0065`, `AE ADR 0070`, `my-app ADR 0012`) is
  a reference into another register and is not resolved here.
  """

  @families ~w(proposed accepted rejected superseded)

  # Single words that name another register rather than start a sentence.
  @register_words ~w(upstream dogfood host)

  @typedoc "One record. `number` is the four-digit string from the filename."
  @type t :: %{
          number: String.t(),
          file: String.t(),
          title: String.t() | nil,
          heading: String.t(),
          status: String.t() | nil,
          family: String.t() | nil,
          date: String.t() | nil,
          superseded_by: String.t() | nil,
          supersedes: [String.t()],
          amends: [String.t()],
          text: String.t()
        }

  @doc "The status families a record's status may start with."
  def families, do: @families

  @doc """
  Loads every `NNNN-*.md` record under `dir`, keyed by its four-digit number.
  A missing directory is an empty register.
  """
  @spec load(Path.t()) :: %{String.t() => t()}
  def load(dir) do
    dir
    |> files()
    |> Map.new(fn file -> parse(file) |> then(&{&1.number, &1}) end)
  end

  @doc false
  def files(dir) do
    dir
    |> Path.join("[0-9][0-9][0-9][0-9]-*.md")
    |> Path.wildcard()
    |> Enum.sort()
  end

  @doc "Parses one record file."
  @spec parse(Path.t()) :: t()
  def parse(file) do
    text = File.read!(file)
    number = file |> Path.basename() |> binary_part(0, 4)
    heading = text |> String.split("\n", parts: 2) |> hd() |> String.trim_trailing()
    status = field(text, "Status")

    %{
      number: number,
      file: file,
      title: title(heading),
      heading: heading,
      status: status,
      family: family(status),
      date: field(text, "Date"),
      superseded_by: superseded_by(status),
      supersedes: local_refs(field(text, "Supersedes")),
      amends: local_refs(field(text, "Amends")),
      text: text
    }
  end

  @doc """
  The register as plain, JSON-encodable maps, ordered by number, with each
  record's reverse relations (`superseded_by`, `amended_by`) filled in from
  both directions.
  """
  def summary(adrs) do
    amended_by = reverse(adrs, :amends)
    supersedes_rev = reverse(adrs, :supersedes)

    adrs
    |> Map.values()
    |> Enum.sort_by(& &1.number)
    |> Enum.map(fn adr ->
      %{
        "number" => adr.number,
        "title" => adr.title,
        "file" => adr.file,
        "status" => adr.status,
        "family" => adr.family,
        "date" => adr.date,
        "supersedes" => adr.supersedes,
        "superseded_by" =>
          adr.superseded_by || List.first(Map.get(supersedes_rev, adr.number, [])),
        "amends" => adr.amends,
        "amended_by" => Map.get(amended_by, adr.number, [])
      }
    end)
  end

  @doc """
  The numbers of the records that amend or supersede `number`, in order.
  """
  def successors(adrs, number) do
    amended = reverse(adrs, :amends) |> Map.get(number, [])
    superseding = reverse(adrs, :supersedes) |> Map.get(number, [])

    by_status =
      case adrs[number] do
        %{superseded_by: n} when is_binary(n) -> [n]
        _ -> []
      end

    Enum.uniq(by_status ++ superseding ++ amended) |> Enum.sort()
  end

  @doc """
  Every consistency problem in the register under `dir`, as strings. Options:

    * `:contiguous` — numbers run 0001..N with no gaps (a register that never
      reuses or removes a number); default `false`.

  Checks: a unique number per file; the first line is `# ADR NNNN — Title`;
  `Status` and `Date` lines; a status family; a `superseded` status names its
  successor and the successor exists; `Supersedes` and `Amends` targets exist;
  a record named by another's `Supersedes` says it is superseded, by that
  record; an index row per record in `README.md` (when it has index rows) with
  the same family; and every relative `.md` link and unqualified `ADR NNNN`
  mention resolves.
  """
  @spec check(Path.t(), keyword()) :: [String.t()]
  def check(dir, opts \\ []) do
    files = files(dir)
    adrs = Map.new(files, fn file -> parse(file) |> then(&{&1.number, &1}) end)
    numbers = adrs |> Map.keys() |> Enum.sort()

    Enum.concat([
      sequence_errors(dir, files, numbers, Keyword.get(opts, :contiguous, false)),
      Enum.flat_map(numbers, &record_errors(adrs[&1], adrs)),
      index_errors(dir, adrs),
      link_errors(dir, files, adrs)
    ])
  end

  @doc "The first word of a status, lowercased, or `nil`."
  def family(nil), do: nil

  def family(status) do
    case Regex.run(~r/^(\w+)/, String.downcase(status)) do
      [_, word] -> word
      nil -> nil
    end
  end

  @doc """
  The unqualified, in-register ADR numbers a piece of text names, in order of
  first appearance. A number preceded by a repository or package qualifier
  belongs to another register and is left out.
  """
  def local_refs(nil), do: []

  def local_refs(text) do
    ~r/(?:(\S+)\s+)?\[?ADRs?[ -]?(\d{4})\b/
    |> Regex.scan(text)
    |> Enum.reject(fn
      [_, qualifier, _] -> external_qualifier?(qualifier)
      _ -> false
    end)
    |> Enum.map(&List.last/1)
    |> Enum.uniq()
  end

  # `ash_enterprise`, `my-app`, `AE`: a register name, not a word
  # of the sentence. Brackets and backticks are stripped first so a linked or
  # quoted name still counts.
  defp external_qualifier?(qualifier) do
    q = String.replace(qualifier, ~r/^[\[(`*]+|[\])`*,:]+$/, "")

    String.downcase(q) in @register_words or Regex.match?(~r/^[a-z0-9]+(?:[_-][a-z0-9]+)+$/, q) or
      Regex.match?(~r/^[A-Z]{2,4}$/, q)
  end

  # -- parsing ----------------------------------------------------------------

  defp field(text, name) do
    case Regex.run(~r/^- (?:\*\*)?#{name}:(?:\*\*)?\s*(.+)$/m, text) do
      [_, value] -> value |> String.replace("**", "") |> String.trim()
      nil -> nil
    end
  end

  defp title(heading) do
    case Regex.run(~r/^# (?:ADR \d{4}\s*[—–:-]|\d{4}\.)\s*(.+)$/u, heading) do
      [_, title] -> String.trim(title)
      nil -> nil
    end
  end

  defp superseded_by(nil), do: nil

  defp superseded_by(status) do
    with "superseded" <- family(status),
         [_, rest] <- Regex.run(~r/^superseded by\s+(.*)$/is, status),
         [number | _] <- local_refs(first_clause(rest)) do
      number
    else
      _ -> nil
    end
  end

  # The successor is named first; later clauses may cite other records.
  defp first_clause(rest), do: rest |> String.split(~r/[;(]/, parts: 2) |> hd()

  defp reverse(adrs, key) do
    for {number, adr} <- adrs, target <- Map.fetch!(adr, key), reduce: %{} do
      acc -> Map.update(acc, target, [number], &Enum.sort([number | &1]))
    end
  end

  # -- checks -----------------------------------------------------------------

  defp sequence_errors(dir, files, numbers, contiguous?) do
    dupes = Enum.map(files, &(&1 |> Path.basename() |> binary_part(0, 4))) -- numbers

    gaps =
      if contiguous? and numbers != [] do
        Enum.map(1..length(numbers), &pad/1) -- numbers
      else
        []
      end

    Enum.map(Enum.uniq(dupes), &"#{dir}: number #{&1} is used by more than one file") ++
      Enum.map(gaps, &"#{dir}: ADR #{&1} is missing; numbers are never reused or removed")
  end

  defp record_errors(adr, adrs) do
    [
      {is_nil(adr.title),
       "#{adr.file}: first line must be `# ADR #{adr.number} — Title` (or `# #{adr.number}. Title`)"},
      {not is_nil(adr.title) and
         not String.starts_with?(adr.heading, ["# ADR #{adr.number}", "# #{adr.number}."]),
       "#{adr.file}: the heading names a different number than the file"},
      {is_nil(adr.status), "#{adr.file}: no `- **Status:**` line"},
      {is_nil(adr.date), "#{adr.file}: no `- **Date:**` line"},
      {adr.status && adr.family not in @families,
       "#{adr.file}: status must start with one of #{Enum.join(@families, ", ")}, got: #{adr.status}"},
      {adr.family == "superseded" and not names_successor?(adr.status),
       "#{adr.file}: a superseded status must name its successor (`superseded by ADR NNNN`)"},
      {adr.superseded_by && not Map.has_key?(adrs, adr.superseded_by),
       "#{adr.file}: superseded by ADR #{adr.superseded_by}, which does not exist"}
    ]
    |> Enum.filter(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
    |> Enum.concat(relation_errors(adr, adrs))
  end

  defp names_successor?(status) do
    Regex.match?(~r/^superseded by\s+.*ADR[ -]?\d{4}/is, status)
  end

  defp relation_errors(adr, adrs) do
    missing =
      for {key, label} <- [supersedes: "Supersedes", amends: "Amends"],
          target <- Map.fetch!(adr, key),
          not Map.has_key?(adrs, target) do
        "#{adr.file}: #{label} names ADR #{target}, which does not exist"
      end

    unacknowledged =
      for target <- adr.supersedes,
          old = adrs[target],
          old != nil,
          old.superseded_by != adr.number do
        "#{old.file}: ADR #{adr.number} supersedes it, so its status must be `superseded by ADR #{adr.number}`" <>
          " (it is: #{old.status || "missing"})"
      end

    missing ++ unacknowledged
  end

  defp index_rows(dir) do
    readme = Path.join(dir, "README.md")

    if File.exists?(readme) do
      readme
      |> File.read!()
      |> String.split("\n")
      |> Enum.flat_map(fn line ->
        case Regex.run(~r/^\| \[(\d{4})\]\(([^)]+)\) \|.*\| ([^|]+) \|\s*$/, line) do
          [_, number, link, status] -> [{number, link, String.trim(status)}]
          nil -> []
        end
      end)
    else
      []
    end
  end

  defp index_errors(dir, adrs) do
    case index_rows(dir) do
      [] -> []
      index -> index_errors(dir, adrs, index)
    end
  end

  defp index_errors(dir, adrs, index) do
    by_number = Enum.group_by(index, &elem(&1, 0))
    readme = Path.join(dir, "README.md")

    rows =
      adrs
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.flat_map(fn {number, adr} ->
        case Map.get(by_number, number, []) do
          [] ->
            ["#{readme}: no index row for ADR #{number}"]

          [{_, link, status}] ->
            [
              {link != Path.basename(adr.file),
               "#{readme}: ADR #{number} row links #{link}, expected #{Path.basename(adr.file)}"},
              {family(status) != adr.family,
               "#{readme}: ADR #{number} index status is `#{family(status)}`, but #{adr.file} says `#{adr.family}`"}
            ]
            |> Enum.filter(&elem(&1, 0))
            |> Enum.map(&elem(&1, 1))

          _many ->
            ["#{readme}: more than one index row for ADR #{number}"]
        end
      end)

    orphans =
      for {number, _, _} <- index, not Map.has_key?(adrs, number) do
        "#{readme}: index row for ADR #{number}, which has no file"
      end

    rows ++ orphans
  end

  defp link_errors(dir, files, adrs) do
    readme = Path.join(dir, "README.md")
    targets = if File.exists?(readme), do: files ++ [readme], else: files

    Enum.flat_map(targets, fn file ->
      text = File.read!(file)

      links =
        for [_, target] <- Regex.scan(~r/\]\(([^)#\s]+\.md)(?:#[^)]*)?\)/, text),
            not String.starts_with?(target, ["http://", "https://"]),
            not File.exists?(Path.join(Path.dirname(file), target)) do
          "#{file}: link to #{target} does not resolve"
        end

      mentions =
        for number <- local_refs(strip_code(text)),
            not Map.has_key?(adrs, number) do
          "#{file}: mentions ADR #{number}, which does not exist"
        end

      Enum.uniq(links ++ mentions)
    end)
  end

  # Fenced blocks hold format examples (`ADR NNNN`, sample records), not
  # references.
  defp strip_code(text), do: Regex.replace(~r/```.*?```/s, text, "")

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(4, "0")
end
