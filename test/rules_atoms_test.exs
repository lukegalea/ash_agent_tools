# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.RulesAtomsTest do
  # Not async: the atom-count assertion reads a VM-wide counter, and a sync
  # module runs after every async one has finished.
  use ExUnit.Case, async: false

  test "evaluating a bundle document with 100 fresh names creates no atoms" do
    # Once to load every module evaluation passes through: loading a module adds
    # its own atoms, which is not what this measures.
    evaluate_fresh(fresh_names(1))

    # The atom count is VM-wide, and another process (the test formatter, the
    # logger) can load a module mid-measurement. Evaluation that made atoms would
    # add them on every attempt, so one clean attempt out of three is proof.
    attempts =
      for _attempt <- 1..3 do
        names = fresh_names(100)
        path = bundle_document!(names)

        try do
          before = :erlang.system_info(:atom_count)
          report = evaluate(path, names)
          delta = :erlang.system_info(:atom_count) - before

          assert report.overall == :noncompliant
          assert length(report.requirements) == 100

          for name <- names do
            assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
          end

          delta
        after
          File.rm(path)
        end
      end

    assert 0 in attempts, "atom count grew on every attempt: #{inspect(attempts)}"
  end

  defp fresh_names(count),
    do: for(_ <- 1..count, do: "fresh_#{System.unique_integer([:positive])}")

  defp evaluate_fresh(names) do
    path = bundle_document!(names)

    try do
      evaluate(path, names)
    after
      File.rm(path)
    end
  end

  # Every fact's subject, predicate and `:atom` value is the fresh name, given
  # as JSON spells them.
  defp evaluate(path, names) do
    AshAgentTools.evaluate_rules(
      path,
      Enum.map(names, &%{"subject" => &1, "predicate" => &1, "value" => &1})
    )
  end

  # One `:atom` fact and one rule per name. The fact name, its one_of value,
  # the rule's subject, variable name and literal value are all that name, so
  # the rule fires only when the variable joins the subject to the fact.
  defp bundle_document!(names) do
    path =
      Path.join(
        System.tmp_dir!(),
        "ash_agent_tools_fresh_bundle_#{System.unique_integer([:positive])}.json"
      )

    document = %{
      "revision" => "1",
      "combining" => "deny_overrides",
      "fact_schema" => Enum.map(names, &%{"name" => &1, "type" => "atom", "one_of" => [&1]}),
      "rules" =>
        Enum.map(names, fn name ->
          %{
            "id" => name,
            "name" => name,
            "revision" => "1",
            "severity" => "low",
            "applicability" => [
              %{"op" => "has", "subject" => name, "name" => name, "value" => name}
            ],
            "failure_conditions" => [
              %{"op" => "has", "subject" => %{"var" => name}, "name" => name, "value" => name}
            ],
            "outcome" => %{"outcome" => "noncompliant", "gap" => name}
          }
        end)
    }

    File.write!(path, Jason.encode!(document))
    path
  end
end
