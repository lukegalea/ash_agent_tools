# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Kit.Diagnostics do
  @moduledoc """
  Compile diagnostics that matter to the change at hand.

  Runs `mix compile --all-warnings` in the workspace's Mix project (in its
  own VM, through the shell: never `Code.compile_file/1` in the caller's
  VM), parses every warning and error, and splits them:

  - **errors**: always reported, wherever they are;
  - **new warnings**: those in files the workspace changed (`git status`:
    modified, added or untracked, relative to `HEAD`, plus any files the
    caller names in `:touched`);
  - **standing warnings**: everything else, counted, not listed: the
    baseline the change did not cause. Warnings located in `deps/` or
    `vendor/` are always standing.
  """

  alias AshAgentTools.Kit

  @timeout_s 900
  @max_listed 40
  @header ~r/^\s*(warning|error):\s?(.*)$/
  @location ~r/└─\s+(\S+?):(\d+)(?::(\d+))?(?::|\s|$)/
  @raised ~r/^\*\* \((\w+(?:\.\w+)*Error)\)\s+(\S+?\.exs?)(?::(\d+))?(?::\d+)?:\s*(.*)$/

  @doc """
  Options: `:project` (the Mix project's directory relative to the root,
  default `"."`), `:touched` (extra root-relative paths to treat as
  changed), `:env`, `:timeout` (seconds).

  Returns `ok` (no errors and no new warnings), `exit_status`, `errors`,
  `new_warnings` (each `%{severity, message, file, line}`, `file` relative
  to the root), `standing_warnings` (a count) and `touched` (the files
  considered changed).
  """
  @spec run(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def run(root, opts \\ []) do
    project = Keyword.get(opts, :project, ".")

    with {:ok, abs, _rel} <- Kit.resolve(root, project) do
      timeout = opts[:timeout] || @timeout_s
      {code, out} = Kit.sh(abs, "mix compile --all-warnings", timeout, opts[:env] || [])
      touched = touched(root) ++ List.wrap(opts[:touched])
      {:ok, classify(parse(out, project), code, touched, out)}
    end
  end

  @doc false
  # Public for tests: diagnostics parsed from compiler output, with `file`
  # made relative to the root (`project` prefixed).
  @spec parse(String.t(), String.t()) :: [map()]
  def parse(output, project \\ ".") do
    lines = String.split(output, ~r/\r?\n/)

    {done, current} = Enum.reduce(lines, {[], nil}, &step/2)

    done
    |> flush(current)
    |> Enum.reverse()
    |> Enum.map(fn d -> %{d | file: rooted(d.file, project)} end)
    |> Enum.uniq()
  end

  defp step(line, {done, current}) do
    header = Regex.run(@header, line)
    raised = Regex.run(@raised, String.trim(line))
    located = current && current.file == nil && Regex.run(@location, line)

    cond do
      header ->
        [_, severity, message] = header

        {flush(done, current),
         %{severity: severity, message: String.trim(message), file: nil, line: nil}}

      raised ->
        {[raised_diagnostic(raised) | flush(done, current)], nil}

      located ->
        [_, file, n | _] = located
        {done, %{current | file: file, line: String.to_integer(n)}}

      awaiting_message?(current, line) ->
        {done, %{current | message: String.trim(line)}}

      true ->
        {done, current}
    end
  end

  defp raised_diagnostic([_, kind, file, n, message]) do
    %{
      severity: "error",
      message: String.trim("#{kind}: #{message}"),
      file: file,
      line: if(n == "", do: nil, else: String.to_integer(n))
    }
  end

  defp awaiting_message?(nil, _line), do: false

  defp awaiting_message?(current, line),
    do: current.file == nil and current.message == "" and String.trim(line) != ""

  defp flush(done, nil), do: done
  defp flush(done, d), do: [d | done]

  defp rooted(nil, _project), do: nil
  defp rooted(file, project) when project in [".", ""], do: Path.relative(file)

  defp rooted(file, project) do
    if Path.type(file) == :absolute, do: file, else: Path.join(project, file)
  end

  defp classify(diagnostics, code, touched, output) do
    touched_set = MapSet.new(touched)
    {errors, warnings} = Enum.split_with(diagnostics, &(&1.severity == "error"))

    {new, standing} =
      Enum.split_with(warnings, fn d ->
        d.file != nil and not vendor?(d.file) and MapSet.member?(touched_set, d.file)
      end)

    report = %{
      ok: errors == [] and new == [] and code == 0,
      exit_status: code,
      errors: Enum.take(errors, @max_listed),
      new_warnings: Enum.take(new, @max_listed),
      standing_warnings: length(standing),
      touched: touched
    }

    # A failed compile that printed no parseable error: show its tail.
    if code != 0 and errors == [],
      do:
        Map.put(report, :tail, output |> String.split("\n") |> Enum.take(-30) |> Enum.join("\n")),
      else: report
  end

  defp vendor?(file), do: String.contains?("/" <> file, ["/deps/", "/vendor/", "/_build/"])

  # Root-relative paths changed against HEAD: modified, added, renamed (new
  # name) and untracked.
  defp touched(root) do
    case System.cmd("git", ["-C", root, "status", "--porcelain", "--untracked-files=all"],
           stderr_to_stdout: true
         ) do
      {out, 0} ->
        out
        |> String.split("\n", trim: true)
        |> Enum.map(fn line ->
          path = String.slice(line, 3..-1//1)
          path |> String.split(" -> ") |> List.last() |> String.trim("\"")
        end)

      _ ->
        []
    end
  rescue
    _ -> []
  end
end
