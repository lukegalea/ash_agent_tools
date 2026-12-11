# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.AdrTest do
  use ExUnit.Case, async: true

  alias AshAgentTools.{Adr, DomainMap}

  # A register with the three shapes that make the domain map's ADR links
  # interesting: a proposed record whose procedure is mandatory elsewhere
  # (0070), an amendment that is not supersession (0090 amends 0050), and a
  # full supersession (0072 supersedes 0016).
  @register %{
    "0016-flags-provider.md" => """
    # ADR 0016 — A vendor flag provider

    - **Status:** superseded by [ADR 0072](0072-tenant-flags.md) (2026-11-20)
    - **Date:** 2026-10-01
    """,
    "0050-tokens.md" => """
    # ADR 0050 — Design tokens

    - **Status:** accepted
    - **Date:** 2026-10-12
    """,
    "0070-placement.md" => """
    # ADR 0070 — Upstream-first placement

    - **Status:** proposed
    - **Date:** 2026-11-10

    Adopted downstream as my-host ADR 0069 and AE ADR 0071; see ash_enterprise ADR 0099.
    """,
    "0072-tenant-flags.md" => """
    # ADR 0072 — Tenant flags

    - **Status:** accepted
    - **Date:** 2026-11-20
    - **Supersedes:** [ADR 0016](0016-flags-provider.md)
    """,
    "0090-lit-foundation.md" => """
    # ADR 0090 — A Lit foundation

    - **Status:** accepted, not built (2026-12-01)
    - **Date:** 2026-12-01
    - **Amends:** [ADR 0050](0050-tokens.md) (the "no component library" clause)
    """
  }

  defp register(files \\ @register) do
    dir = Path.join(System.tmp_dir!(), "adr_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    Enum.each(files, fn {name, text} -> File.write!(Path.join(dir, name), text) end)
    on_exit(fn -> File.rm_rf!(dir) end)
    dir
  end

  describe "load/1 and summary/1" do
    test "reads status, family and relations in both directions" do
      summary = register() |> Adr.load() |> Adr.summary() |> Map.new(&{&1["number"], &1})

      assert summary["0016"]["family"] == "superseded"
      assert summary["0016"]["superseded_by"] == "0072"
      assert summary["0072"]["supersedes"] == ["0016"]
      assert summary["0050"]["family"] == "accepted"
      assert summary["0050"]["amended_by"] == ["0090"]
      assert summary["0090"]["amends"] == ["0050"]
      assert summary["0070"]["family"] == "proposed"
      assert summary["0090"]["title"] == "A Lit foundation"
    end

    test "a missing directory is an empty register" do
      assert Adr.load("/nonexistent/adr") == %{}
    end

    test "MADR headings and plain fields read the same way" do
      dir =
        register(%{
          "0001-catalogs.md" => "# 0001. Catalogs\n\n- Status: **Accepted**\n- Date: 2026-11-12\n"
        })

      assert %{"0001" => %{title: "Catalogs", family: "accepted"}} = Adr.load(dir)
      assert Adr.check(dir) == []
    end
  end

  describe "local_refs/1" do
    test "skips references qualified by another register" do
      assert Adr.local_refs(
               "see ADR 0001, (ash_enterprise ADR 0002), AE ADR 0003, upstream ADR 0004"
             ) ==
               ["0001"]

      assert Adr.local_refs("[ADR 0005](x.md) and ADR-0006") == ["0005", "0006"]
    end
  end

  describe "check/2" do
    test "a consistent register has no problems" do
      assert Adr.check(register()) == []
    end

    test "a superseded record must say so, naming its successor" do
      dir =
        register(%{
          @register
          | "0016-flags-provider.md" =>
              "# ADR 0016 — Old\n\n- **Status:** accepted\n- **Date:** 2026-10-01\n"
        })

      assert [problem] = Adr.check(dir)
      assert problem =~ "ADR 0072 supersedes it, so its status must be `superseded by ADR 0072`"
    end

    test "a superseded status without a successor is a problem" do
      dir =
        register(%{
          "0001-a.md" => "# ADR 0001 — A\n\n- **Status:** superseded\n- **Date:** 2026-01-01\n"
        })

      assert [problem] = Adr.check(dir)
      assert problem =~ "must name its successor"
    end

    test "Supersedes and Amends targets must exist" do
      dir =
        register(%{
          "0001-a.md" =>
            "# ADR 0001 — A\n\n- **Status:** accepted\n- **Date:** 2026-01-01\n- **Amends:** ADR 0009\n"
        })

      assert Enum.any?(Adr.check(dir), &(&1 =~ "Amends names ADR 0009, which does not exist"))
    end

    test "the index row's family must match the record" do
      dir =
        register(
          Map.put(@register, "README.md", """
          | ADR | Title | Status |
          |---|---|---|
          | [0016](0016-flags-provider.md) | A vendor flag provider | superseded |
          | [0050](0050-tokens.md) | Design tokens | accepted |
          | [0070](0070-placement.md) | Placement | accepted |
          | [0072](0072-tenant-flags.md) | Tenant flags | accepted |
          | [0090](0090-lit-foundation.md) | A Lit foundation | accepted |
          """)
        )

      assert [problem] = Adr.check(dir)
      assert problem =~ "ADR 0070 index status is `accepted`"
    end

    test "missing headings, status and date lines are problems" do
      dir = register(%{"0001-a.md" => "# Something\n"})
      problems = Adr.check(dir)

      assert Enum.any?(problems, &(&1 =~ "first line must be"))
      assert Enum.any?(problems, &(&1 =~ "no `- **Status:**` line"))
      assert Enum.any?(problems, &(&1 =~ "no `- **Date:**` line"))
    end

    test "unresolved mentions and links are problems; fenced examples are not" do
      dir =
        register(%{
          "0001-a.md" =>
            "# ADR 0001 — A\n\n- **Status:** accepted\n- **Date:** 2026-01-01\n\nSee ADR 0042 and [x](missing.md).\n\n```\nADR 0099\n```\n"
        })

      problems = Adr.check(dir)
      assert Enum.any?(problems, &(&1 =~ "mentions ADR 0042"))
      assert Enum.any?(problems, &(&1 =~ "link to missing.md does not resolve"))
      refute Enum.any?(problems, &(&1 =~ "0099"))
    end

    test "contiguous: true reports gaps" do
      dir = register(Map.take(@register, ["0050-tokens.md", "0070-placement.md"]))
      assert Adr.check(dir) == []
      assert Enum.any?(Adr.check(dir, contiguous: true), &(&1 =~ "ADR 0001 is missing"))
    end
  end

  describe "the domain map's ADR citations" do
    defp data(contexts) do
      %{
        "contexts" =>
          Enum.map(contexts, fn {id, adrs} ->
            %{
              "id" => id,
              "name" => String.capitalize(id),
              "adrs" => adrs,
              "mission" => "m",
              "terms" => [],
              "edges" => []
            }
          end)
      }
    end

    test "current citations pass" do
      adrs = Adr.load(register())

      assert DomainMap.validate_adrs!(
               data([{"flags", [72]}, {"surfaces", [50, 90]}, {"placement", [70]}]),
               adrs
             ) == :ok
    end

    test "a superseded citation names its successor" do
      adrs = Adr.load(register())

      assert_raise Mix.Error,
                   ~r/cites ADR 16, which is superseded by ADR 72; cite what governs now/,
                   fn ->
                     DomainMap.validate_adrs!(data([{"flags", [16]}]), adrs)
                   end
    end

    test "a citation outside the register fails" do
      adrs = Adr.load(register())

      assert_raise Mix.Error, ~r/cites ADR 404, which is not in the register/, fn ->
        DomainMap.validate_adrs!(data([{"flags", [404]}]), adrs)
      end

      assert_raise Mix.Error, ~r/a positive integer/, fn ->
        DomainMap.validate_adrs!(data([{"flags", ["0072"]}]), adrs)
      end
    end

    test "a status written into prose is flagged" do
      prose =
        put_in(data([{"system-one", [48]}])["contexts"], [
          %{
            "id" => "system-one",
            "mission" => "Judgments.",
            "terms" => [
              %{"term" => "Fact", "definition" => "ADR 0048 is accepted and governs it."}
            ],
            "edges" => [
              %{"to" => "compliance", "note" => "Predicates over sets (ADR 0048, proposed)."}
            ]
          }
        ])

      assert [
               {"context \"system-one\" term \"Fact\"", _},
               {"context \"system-one\" edge to \"compliance\"", _}
             ] =
               DomainMap.status_in_prose(prose)

      assert DomainMap.status_in_prose(data([{"x", [1]}])) == []
    end

    test "affected/3 follows amendments and supersession to the citing contexts" do
      adrs = Adr.load(register())
      map = data([{"flags", [72]}, {"surfaces", [50]}, {"placement", [70]}])

      [amend] = DomainMap.affected(map, adrs, ["0090"])
      assert amend["relates_to"] == ["0050"]
      assert [%{"id" => "surfaces", "cites" => [50]}] = amend["contexts"]

      [old] = DomainMap.affected(map, adrs, ["0050"])
      assert old["relates_to"] == ["0090"]
      assert [%{"id" => "surfaces"}] = old["contexts"]

      [flags] = DomainMap.affected(map, adrs, ["0016"])
      assert [%{"id" => "flags", "cites" => [72]}] = flags["contexts"]

      [gone] = DomainMap.affected(map, adrs, ["0404"])
      assert gone["deleted"] and gone["contexts"] == []
    end

    test "the rendered link carries the record's own status" do
      dir = register()

      section = fn adrs ->
        data = %{
          "planes" => [%{"id" => "content", "name" => "Content", "purpose" => "p"}],
          "contexts" => [
            Map.merge(base_context(), %{"adrs" => adrs, "domain" => "AshAgentTools.Test.Domain"})
          ],
          "substrates" => [],
          "adopted" => [],
          "first_party_orgs" => [],
          "vendor_tokens" => []
        }

        data
        |> DomainMap.build_model([AshAgentTools.Test.Domain])
        |> DomainMap.regions(dir, "adr")
        |> Map.fetch!("context:posts")
      end

      assert section.([72]) =~ "[ADR 72](adr/0072-tenant-flags.md) (accepted)"
      assert section.([90]) =~ "[ADR 90](adr/0090-lit-foundation.md) (accepted, not built)"
      assert section.([70]) =~ "(proposed)"
      assert section.([16]) =~ "(superseded → ADR 72)"
    end

    defp base_context do
      %{
        "id" => "posts",
        "name" => "Posts",
        "domain" => nil,
        "plane" => "content",
        "mission" => "Owns the test corpus.",
        "packages" => [],
        "adrs" => [],
        "terms" => [%{"term" => "Post", "definition" => "A written entry."}],
        "edges" => []
      }
    end
  end
end
