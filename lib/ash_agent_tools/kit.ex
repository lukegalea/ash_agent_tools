# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Kit do
  @moduledoc """
  The coding kit: the workspace tools an agent needs to change a codebase,
  as pure functions over an explicit workspace `root`.

  The package declares no governed actions here (it does not depend on
  `ash_agent`): a host wraps each function in an action with its effects
  declaration and passes the run's workspace root. Every function returns
  `{:ok, map}` or `{:error, reason}` and never raises on bad input.

  | Function | Tool |
  |---|---|
  | `AshAgentTools.Kit.Read.read/3` | ranged read with outline; `art:` handles |
  | `AshAgentTools.Kit.Grep.grep/3` | ripgrep (git grep fallback), grouped, paged |
  | `AshAgentTools.Kit.Glob.glob/3` | file listing by glob pattern |
  | `AshAgentTools.Kit.Edit.edit/5` | exact replace, whitespace-tolerant fallback, digest guard, diff |
  | `AshAgentTools.Kit.Edit.write/4` | create or (read-first) overwrite |
  | `AshAgentTools.Kit.Shell.run/3` | allow-listed commands, persistent cwd, capped output + `art:` |
  | `AshAgentTools.Kit.Diagnostics.run/2` | compile diagnostics, new or touched files only |

  Shell execution follows the package rule: `System.cmd/3` on `/bin/sh -c`,
  with a shell `timeout` inside the command (no port spawn specs).
  """

  @doc """
  Resolves `path` (relative to `root`, or absolute inside it) to
  `{:ok, absolute, relative}`, or `{:error, :outside_root}`. Lexical: `..`
  is normalized before the check.
  """
  @spec resolve(String.t(), String.t()) ::
          {:ok, String.t(), String.t()} | {:error, :outside_root | :empty_path}
  def resolve(_root, path) when path in [nil, ""], do: {:error, :empty_path}

  def resolve(root, path) when is_binary(root) and is_binary(path) do
    base = Path.expand(root)
    abs = Path.expand(path, base)

    if abs == base or String.starts_with?(abs, base <> "/"),
      do: {:ok, abs, Path.relative_to(abs, base)},
      else: {:error, :outside_root}
  end

  @doc """
  Like `resolve/2`, for a write: additionally refuses a path any of whose
  existing components (below `root`) is a symlink, so a write can never
  leave the root through a link (a worktree's `vendor/` links point outside).
  """
  @spec resolve_for_write(String.t(), String.t()) ::
          {:ok, String.t(), String.t()} | {:error, atom()}
  def resolve_for_write(root, path) do
    with {:ok, abs, rel} <- resolve(root, path) do
      base = Path.expand(root)

      linked =
        rel
        |> Path.split()
        |> Enum.scan(&Path.join(&2, &1))
        |> Enum.any?(fn part ->
          match?({:ok, %File.Stat{type: :symlink}}, File.lstat(Path.join(base, part)))
        end)

      if linked, do: {:error, :through_symlink}, else: {:ok, abs, rel}
    end
  end

  @doc "The content digest a read returns and an edit checks: `sha256:<hex>`."
  @spec digest(binary()) :: String.t()
  def digest(content) when is_binary(content),
    do: "sha256:" <> Base.encode16(:crypto.hash(:sha256, content), case: :lower)

  @doc false
  # Runs `command` (already shell-quoted) under `/bin/sh -c` in `cwd`, capped
  # by `timeout_s`. Returns `{exit_status, output}`; 124 is a timeout. Never
  # raises: a spawn failure is `{127, message}`.
  @spec sh(String.t(), String.t(), pos_integer(), [{String.t(), String.t()}]) ::
          {non_neg_integer(), String.t()}
  def sh(cwd, command, timeout_s, env \\ []) do
    full = "cd #{shq(cwd)} && timeout -k 10 #{timeout_s} sh -c #{shq(command)} 2>&1"

    try do
      {out, code} = System.cmd("/bin/sh", ["-c", full], env: env)
      {code, out}
    rescue
      e -> {127, "spawn failed: " <> Exception.message(e)}
    catch
      kind, reason -> {127, "spawn failed: #{kind}: #{inspect(reason)}"}
    end
  end

  @doc false
  @spec shq(String.t()) :: String.t()
  def shq(word), do: "'" <> String.replace(word, "'", "'\\''") <> "'"

  @doc false
  # Hidden per-workspace state (shell cwd, artifacts) lives under
  # `<root>/.harness/`, which is added to the repository's info/exclude so it
  # never shows as a change.
  @spec state_dir(String.t(), String.t()) :: String.t()
  def state_dir(root, sub) do
    dir = Path.join([Path.expand(root), ".harness", sub])
    File.mkdir_p!(dir)
    exclude_state(root)
    dir
  end

  defp exclude_state(root) do
    case System.cmd("git", ["-C", root, "rev-parse", "--git-path", "info/exclude"],
           stderr_to_stdout: true
         ) do
      {path, 0} ->
        file = Path.expand(String.trim(path), root)
        current = if File.exists?(file), do: File.read!(file), else: ""

        unless String.contains?(current, "/.harness/") do
          File.mkdir_p!(Path.dirname(file))
          File.write!(file, String.trim_trailing(current) <> "\n/.harness/\n")
        end

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end
end
