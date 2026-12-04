# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Kit.Rewrite do
  @moduledoc """
  Codemods by AST pattern (`ExAST`): `pattern` and `replacement` are plain
  Elixir, where variables capture and `_` is a wildcard
  (`IO.inspect(expr, _)` → `Logger.debug(inspect(expr))`).

  **Preview first.** `dry_run` (the default) writes nothing and returns
  the match count per file plus sample diffs; a second call with
  `dry_run: false` applies the same plan. Overlapping matches are skipped
  and counted. Applied rewrites go through `AshAgentTools.Kit.Validate`
  (format, compile gate, revert of every touched file on a new error).
  """

  alias AshAgentTools.Kit
  alias AshAgentTools.Kit.{Edit, Validate}

  # Called through a variable: ex_ast is optional, so a host without it
  # compiles this module without undefined-module warnings.
  @rewriter ExAST.Rewriter

  @default_paths ["lib/**/*.ex", "test/**/*.exs"]
  @max_files 500
  @sample_diffs 5

  @doc """
  Plans (and with `dry_run: false` applies) `pattern` → `replacement`.

  Options: `:paths` (root-relative files or globs, default
  `#{inspect(@default_paths)}`), `:dry_run` (default true), `:inside` /
  `:not_inside` (ExAST ancestor patterns), `:format`, `:check`.
  """
  @spec rewrite(String.t(), String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def rewrite(root, pattern, replacement, opts \\ [])

  def rewrite(root, pattern, replacement, opts)
      when is_binary(pattern) and pattern != "" and is_binary(replacement) do
    if Code.ensure_loaded?(@rewriter) do
      dry_run = Keyword.get(opts, :dry_run, true)

      with {:ok, files} <- files(root, opts[:paths] || @default_paths),
           {:ok, plans} <- plan_all(root, files, pattern, replacement, opts) do
        if dry_run, do: {:ok, preview(plans)}, else: apply_all(root, plans, opts)
      end
    else
      {:error, {:rewrite_unavailable, "codemods need the ex_ast package"}}
    end
  end

  def rewrite(_root, _pattern, _replacement, _opts), do: {:error, :bad_arguments}

  defp files(root, paths) do
    base = Path.expand(root)

    found =
      paths
      |> List.wrap()
      |> Enum.flat_map(fn p ->
        case Kit.resolve(root, p) do
          {:ok, abs, _} -> if File.regular?(abs), do: [abs], else: Path.wildcard(abs)
          {:error, _} -> []
        end
      end)
      |> Enum.filter(&(Path.extname(&1) in [".ex", ".exs"]))
      |> Enum.reject(&String.contains?(&1, ["/deps/", "/_build/", "/.harness/"]))
      |> Enum.uniq()
      |> Enum.map(&Path.relative_to(&1, base))
      |> Enum.reject(&match?({:error, _}, Kit.resolve_for_write(root, &1)))

    cond do
      found == [] -> {:error, {:no_files, "no Elixir files match #{inspect(paths)}"}}
      length(found) > @max_files -> {:error, {:too_many_files, length(found), @max_files}}
      true -> {:ok, found}
    end
  end

  defp plan_all(root, files, pattern, replacement, opts) do
    where = Keyword.take(opts, [:inside, :not_inside])
    base = Path.expand(root)

    try do
      plans =
        Enum.flat_map(files, fn rel ->
          source = File.read!(Path.join(base, rel))
          rewriter = @rewriter
          plan = rewriter.plan(source, pattern, replacement, where)

          case plan.replacements do
            [] ->
              []

            _ ->
              after_text = rewriter.apply(source, plan, on_conflict: :skip)
              [%{rel: rel, before: source, after: after_text, plan: plan}]
          end
        end)

      {:ok, plans}
    rescue
      e -> {:error, {:bad_pattern, Exception.message(e)}}
    end
  end

  defp preview(plans) do
    %{
      dry_run: true,
      matches: Enum.sum(Enum.map(plans, &length(&1.plan.replacements))),
      conflicts: Enum.sum(Enum.map(plans, &length(&1.plan.conflicts))),
      files: Enum.map(plans, &%{path: &1.rel, matches: length(&1.plan.replacements)}),
      samples:
        plans
        |> Enum.take(@sample_diffs)
        |> Enum.map(fn p ->
          Edit.unified_diff(p.rel, String.split(p.before, "\n"), String.split(p.after, "\n"))
        end),
      next: "call again with dry_run: false to apply"
    }
  end

  defp apply_all(_root, [], _opts), do: {:error, {:no_match, "the pattern matches nothing"}}

  defp apply_all(root, plans, opts) do
    base = Path.expand(root)
    Enum.each(plans, fn p -> Edit.atomic_write(Path.join(base, p.rel), p.after) end)
    before = Map.new(plans, &{&1.rel, &1.before})

    with {:ok, checked} <- Validate.after_write(root, before, opts) do
      {:ok,
       %{
         dry_run: false,
         matches: Enum.sum(Enum.map(plans, &length(&1.plan.replacements))),
         conflicts: Enum.sum(Enum.map(plans, &length(&1.plan.conflicts))),
         files:
           Enum.map(plans, fn p ->
             final = Map.fetch!(checked.texts, p.rel)
             %{path: p.rel, matches: length(p.plan.replacements), digest: Kit.digest(final)}
           end),
         samples:
           plans
           |> Enum.take(@sample_diffs)
           |> Enum.map(fn p ->
             final = Map.fetch!(checked.texts, p.rel)
             Edit.unified_diff(p.rel, String.split(p.before, "\n"), String.split(final, "\n"))
           end),
         format: checked.format,
         diagnostics: checked.diagnostics
       }}
    end
  end
end
