# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Kit.Shell do
  @moduledoc """
  A scoped shell for a workspace: allow-listed commands, a persistent
  working directory inside the root, capped output with the full output
  kept as an artifact (`art:<id>`, readable with `AshAgentTools.Kit.Read`).

  **What runs.** One command per call, no shell syntax: pipes, redirection,
  `;`, `&&`, backgrounding, substitution and globs are refused (the output
  is already captured and capped; use `grep`/`glob` for searching). The
  first word must be on the allow-list, and for `mix` and `git` so must the
  subcommand:

  - `mix`: compile, test, format, ash.codegen, deps.get, deps.tree, xref, help
  - `git`: status, diff, log, show, blame, ls-files, grep, rev-parse, branch (listing)
  - reads: ls, cat, head, tail, wc, pwd, find (no -exec/-delete), rg, grep, sort, uniq,
    diff, stat, file, tree, du

  `cd <dir>` changes the persistent directory (kept in `<root>/.harness/shell/cwd`).

  **Output.** The head (40 lines) and tail (120 lines) are returned;
  anything between is elided, and the whole output is saved as an artifact
  whose handle is in the result.
  """

  alias AshAgentTools.Kit

  @head 40
  @tail 120
  @line_chars 1000
  @default_timeout 600
  @max_timeout 1800

  @mix ~w(compile test format ash.codegen deps.get deps.tree xref help)
  @git ~w(status diff log show blame ls-files grep rev-parse branch)
  @reads ~w(ls cat head tail wc pwd find rg grep sort uniq diff stat file tree du)
  @find_banned ~w(-exec -execdir -ok -okdir -delete -fprint -fprint0 -fprintf -fls)
  @meta ~r/[;&|<>`$\\\n*?]|\(|\)/

  @doc """
  Runs `command` in the workspace. Options: `:timeout` (seconds, default
  #{@default_timeout}, at most #{@max_timeout}), `:env` (extra environment,
  `[{name, value}]`).

  Returns `command`, `cwd` (relative to the root), `exit_status`, `output`
  and, when the output was cut, `truncated: true` plus `art` (the handle of
  the full output).
  """
  @spec run(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def run(root, command, opts \\ [])
  def run(_root, command, _opts) when command in [nil, ""], do: {:error, :empty_command}

  def run(root, command, opts) do
    with :ok <- no_meta(command),
         {:ok, argv} <- split(command),
         {:ok, cwd_rel} <- current_cwd(root) do
      case argv do
        ["cd"] -> set_cwd(root, ".")
        ["cd", dir] -> set_cwd(root, Path.join(cwd_rel, dir))
        _ -> exec(root, cwd_rel, argv, opts)
      end
    end
  end

  defp no_meta(command) do
    # Quoted text may carry any character; check outside quotes only.
    unquoted = Regex.replace(~r/'[^']*'|"[^"]*"/, command, "")

    if Regex.match?(@meta, unquoted),
      do:
        {:error,
         {:shell_syntax,
          "one plain command per call: no pipes, redirection, ;, &&, $, globs or subshells (output is captured and capped already; use grep/glob tools to search)"}},
      else: :ok
  end

  defp split(command) do
    case OptionParser.split(command) do
      [] -> {:error, :empty_command}
      argv -> check(argv)
    end
  rescue
    _ -> {:error, {:shell_syntax, "could not parse the command"}}
  end

  defp check(["cd" | rest] = argv) when length(rest) <= 1, do: {:ok, argv}

  defp check(["mix", sub | _] = argv) do
    if sub in @mix, do: {:ok, argv}, else: refuse("mix #{sub}", "mix " <> Enum.join(@mix, "|"))
  end

  defp check(["git", sub | rest] = argv) do
    cond do
      sub not in @git ->
        refuse("git #{sub}", "git " <> Enum.join(@git, "|"))

      sub == "branch" and Enum.any?(rest, &(not String.starts_with?(&1, "-"))) ->
        refuse("git branch #{Enum.join(rest, " ")}", "git branch (listing flags only)")

      sub == "branch" and
          Enum.any?(rest, &(&1 in ~w(-d -D -m -M -c -C --delete --move --copy -f --force))) ->
        refuse("git branch #{Enum.join(rest, " ")}", "git branch (listing flags only)")

      true ->
        {:ok, argv}
    end
  end

  defp check(["find" | rest] = argv) do
    if Enum.any?(rest, &(&1 in @find_banned)),
      do: refuse("find with an action", "find without -exec/-delete"),
      else: {:ok, argv}
  end

  defp check([cmd | _] = argv) do
    if cmd in @reads,
      do: {:ok, argv},
      else: refuse(cmd, "mix, git, cd, " <> Enum.join(@reads, ", "))
  end

  defp refuse(what, allowed),
    do: {:error, {:not_allowed, "#{what} is not on the allow-list (allowed: #{allowed})"}}

  # --- cwd ----------------------------------------------------------------------

  defp cwd_file(root), do: Path.join(Kit.state_dir(root, "shell"), "cwd")

  defp current_cwd(root) do
    rel =
      case File.read(cwd_file(root)) do
        {:ok, text} -> String.trim(text)
        _ -> "."
      end

    case Kit.resolve(root, if(rel == "", do: ".", else: rel)) do
      {:ok, abs, rel} -> if File.dir?(abs), do: {:ok, rel_or_dot(rel)}, else: {:ok, "."}
      _ -> {:ok, "."}
    end
  end

  defp set_cwd(root, dir) do
    case Kit.resolve(root, dir) do
      {:ok, abs, rel} ->
        if File.dir?(abs) do
          File.write!(cwd_file(root), rel_or_dot(rel))
          {:ok, %{command: "cd #{dir}", cwd: rel_or_dot(rel), exit_status: 0, output: ""}}
        else
          {:error, {:not_a_directory, dir}}
        end

      {:error, _} ->
        {:error, {:outside_root, dir}}
    end
  end

  defp rel_or_dot(""), do: "."
  defp rel_or_dot(rel), do: rel

  # --- exec ---------------------------------------------------------------------

  defp exec(root, cwd_rel, argv, opts) do
    timeout = (opts[:timeout] || @default_timeout) |> min(@max_timeout) |> max(1)
    cwd = Path.join(Path.expand(root), cwd_rel)
    words = Enum.map_join(argv, " ", &Kit.shq/1)
    {code, out} = Kit.sh(cwd, words, timeout, opts[:env] || [])
    lines = String.split(out, "\n")
    lines = if List.last(lines) == "", do: Enum.drop(lines, -1), else: lines
    total = length(lines)

    base = %{
      command: Enum.join(argv, " "),
      cwd: cwd_rel,
      exit_status: code,
      timed_out: code == 124
    }

    if total <= @head + @tail and Enum.all?(lines, &(String.length(&1) <= @line_chars)) do
      {:ok, Map.put(base, :output, Enum.join(lines, "\n"))}
    else
      id = artifact(root, out)
      elided = max(total - @head - @tail, 0)

      shown =
        if elided > 0,
          do:
            Enum.take(lines, @head) ++
              ["… [#{elided} lines elided; full output: read art:#{id}]"] ++
              Enum.take(lines, -@tail),
          else: lines

      shown = Enum.map(shown, &clip/1)

      {:ok,
       Map.merge(base, %{
         output: Enum.join(shown, "\n"),
         truncated: true,
         total_lines: total,
         art: "art:" <> id
       })}
    end
  end

  defp clip(line) do
    if String.length(line) > @line_chars,
      do: String.slice(line, 0, @line_chars) <> " …[cut]",
      else: line
  end

  defp artifact(root, out) do
    id =
      "sh-" <>
        (:crypto.hash(:sha256, [out, Integer.to_string(System.unique_integer())])
         |> Base.encode16(case: :lower)
         |> binary_part(0, 12))

    File.write!(Path.join(Kit.state_dir(root, "art"), id <> ".log"), out)
    id
  end
end
