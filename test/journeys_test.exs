# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.JourneysTest do
  @moduledoc """
  The semantic manifest of a compiled app, the journeys a change between two
  of them touches, and the declared journeys with the run that proves each.
  """

  # The journeys tests point `config :ash_journeys, :root` at their own lock.
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO

  alias AshAgentTools.Mcp.Tools
  alias AshAgentTools.SemanticManifest
  alias AshAgentTools.Test.Journeys.Runs

  @app :ash_agent_tools
  @member "ash:v0:AshAgentTools.Test.Journeys.Member"
  @surface @member <> "#a2ui/people"
  @deactivate_row @surface <> "/row_actions/people.deactivate"
  @deactivate_journey "ash:v0:AshAgentTools.Test.Journeys.Offboarding#journeys/deactivate_a_person"
  @team "ash:v0:AshAgentTools.Test.Journeys.Team"
  @team_journey "ash:v0:AshAgentTools.Test.Journeys.Teams#journeys/set_up_a_team"

  setup context do
    root = Runs.root(context)
    Application.put_env(:ash_journeys, :root, root)
    on_exit(fn -> Application.delete_env(:ash_journeys, :root) end)
    %{root: root}
  end

  defp manifest, do: SemanticManifest.build(@app)

  defp symbol(document, id), do: Enum.find(document["symbols"], &(&1["id"] == id))

  defp edit(document, id, fun) do
    assert symbol(document, id), "no symbol #{id}"

    Map.update!(document, "symbols", fn symbols ->
      Enum.map(symbols, &if(&1["id"] == id, do: fun.(&1), else: &1))
    end)
  end

  defp write!(root, name, document) do
    path = Path.join(root, name)
    File.write!(path, SemanticManifest.canonical_json(document))
    path
  end

  defp touched(root, old, new) do
    AshAgentTools.journeys_touched(write!(root, "old.json", old), write!(root, "new.json", new))
  end

  describe "the semantic manifest" do
    test "two builds of the same code are the same bytes" do
      first = manifest()
      assert SemanticManifest.canonical_json(first) == SemanticManifest.canonical_json(manifest())
      assert first["manifest_version"] == "0"
      assert first["app"] == "ash_agent_tools"
      assert first["hashes"]["manifest"] == SemanticManifest.digest(Map.delete(first, "hashes"))
      ids = Enum.map(first["symbols"], & &1["id"])
      assert ids == Enum.sort(ids)
    end

    test "each digest covers what RFC §4.4 says it covers" do
      surface = symbol(manifest(), @surface)
      body = Map.delete(surface, "hashes")

      assert surface["hashes"]["content"] == SemanticManifest.digest(body)
      assert surface["hashes"]["shape"] == SemanticManifest.digest(Map.drop(body, ~w(id name)))
      assert surface["hashes"]["content"] =~ ~r/\Asha256:[0-9a-f]{32}\z/
    end

    test "names resources, actions, policies, surfaces, row actions and journeys" do
      document = manifest()

      assert %{"kind" => "resource", "data_layer" => "Ash.DataLayer.Ets"} =
               symbol(document, @member <> "#resource")

      assert %{"kind" => "action", "action_type" => "update", "steps" => [_]} =
               symbol(document, @member <> "#actions/deactivate")

      assert %{"kind" => "policy", "id_stability" => "ordinal", "bypass" => true} =
               symbol(document, "ash:v0:AshAgentTools.Test.Guarded#policies/0")

      surface = symbol(document, @surface)
      assert surface["kind"] == "a2ui_surface"
      assert surface["manifest"]["row_actions"] == ["people.deactivate", "people.activate"]
      assert (@member <> "#actions/read") in surface["references"]

      assert %{"kind" => "a2ui_row_action", "references" => [@member <> "#actions/deactivate"]} =
               symbol(document, @deactivate_row)

      journey = symbol(document, @deactivate_journey)
      assert journey["locales"] == ["en", "fr"]

      assert journey["references"] == [
               @surface,
               @surface <> "/row_actions/people.activate",
               @deactivate_row,
               @member <> "#actions/deactivate",
               @member <> "#resource"
             ]

      assert journey["surfaces"] == [
               %{
                 "id" => "people",
                 "ui" => "AshAgentTools.Test.Journeys.Member",
                 "symbol" => @surface
               }
             ]

      assert %{"references" => [], "surfaces" => [%{"id" => "home", "ui" => nil}]} =
               symbol(
                 document,
                 "ash:v0:AshAgentTools.Test.Journeys.Offboarding#journeys/open_home"
               )
    end

    test "names each field: attributes, relationships, calculations, aggregates" do
      document = manifest()
      post = "ash:v0:AshAgentTools.Test.Post"

      assert %{"kind" => "attribute", "type" => "Ash.Type.Integer", "public" => true} =
               symbol(document, post <> "#attributes/score")

      assert %{"kind" => "relationship", "type" => "belongs_to"} =
               relationship = symbol(document, post <> "#relationships/author")

      assert relationship["destination"] == "AshAgentTools.Test.Author"

      assert %{"kind" => "calculation", "calculation" => %{"expr" => expr}} =
               symbol(document, post <> "#calculations/title_length")

      assert expr =~ "title"

      assert %{
               "kind" => "aggregate",
               "aggregate_kind" => "count",
               "relationship_path" => ["comments"]
             } = symbol(document, post <> "#aggregates/comment_count")
    end

    test "a field's change is a changed symbol, and a default's value is never recorded" do
      document = manifest()
      status = symbol(document, "ash:v0:AshAgentTools.Test.Post#attributes/status")
      refute Map.has_key?(status, "default")
      assert status["has_default"] == true
      id = "ash:v0:AshAgentTools.Test.Post#attributes/title"

      old = Map.new(document["symbols"], &{&1["id"], &1})
      new = Map.update!(old, id, &Map.put(&1, "constraints", [["max_length", 1]]))

      assert %{changed: [%{id: ^id, changed_fields: [%{field: "constraints"}]}]} =
               AshAgentTools.Diff.diff_symbols(old, new)
    end

    test "the manifest diffs against itself to no change", %{root: root} do
      path = write!(root, "m.json", manifest())
      report = AshAgentTools.diff_manifest(path, path)
      assert %{added: 0, removed: 0, changed: 0} = report.summary
    end

    test "mix ash_agent.manifest writes the canonical JSON" do
      output = capture_io(fn -> Mix.Tasks.AshAgent.Manifest.run([]) end)
      assert String.trim(output) == SemanticManifest.canonical_json(manifest())
    end
  end

  describe "the journeys a change touches" do
    test "an edit to the surface a journey acts on names the journey, with the surface", %{
      root: root
    } do
      old = manifest()
      new = edit(old, @surface, &put_in(&1, ["manifest", "title"], "Members"))

      assert %{journeys: [journey]} = touched(root, old, new)
      assert journey.id == "deactivate_a_person"
      assert journey.symbol == @deactivate_journey

      assert journey.reasons == [
               %{symbol: @surface, kind: "a2ui_surface", change: "changed", via: []}
             ]
    end

    test "a relabelled row action, and the action it runs", %{root: root} do
      old = manifest()

      new =
        old
        |> edit(@deactivate_row, &put_in(&1, ["manifest", "label"], "Switch off"))
        |> edit(@member <> "#actions/deactivate", &Map.put(&1, "accept", ["email"]))

      assert %{journeys: [%{id: "deactivate_a_person", reasons: reasons}]} =
               touched(root, old, new)

      assert %{symbol: @deactivate_row, kind: "a2ui_row_action", change: "changed", via: []} in reasons

      assert %{
               symbol: @member <> "#actions/deactivate",
               kind: "action",
               change: "changed",
               via: []
             } in reasons

      assert length(reasons) == 2
    end

    test "another row action drawn on the table the journey shows", %{root: root} do
      old = manifest()
      activate = @surface <> "/row_actions/people.activate"
      new = edit(old, activate, &put_in(&1, ["manifest", "label"], "Switch on"))

      assert %{journeys: [%{id: "deactivate_a_person", reasons: [reason]}]} =
               touched(root, old, new)

      assert reason == %{symbol: activate, kind: "a2ui_row_action", change: "changed", via: []}
    end

    test "an action only the surface runs ties through the surface", %{root: root} do
      old = manifest()
      new = edit(old, @member <> "#actions/read", &Map.put(&1, "steps", ["Some.Preparation"]))

      assert %{journeys: [%{id: "deactivate_a_person", reasons: [reason]}]} =
               touched(root, old, new)

      assert reason == %{
               symbol: @member <> "#actions/read",
               kind: "action",
               change: "changed",
               via: [@surface]
             }
    end

    test "a policy added to the resource a journey's row action runs on", %{root: root} do
      old = manifest()
      policy = @member <> "#policies/0"

      new =
        Map.update!(old, "symbols", fn symbols ->
          [
            %{"id" => policy, "kind" => "policy", "name" => "0", "dsl_path" => ["policies"]}
            | symbols
          ]
        end)

      assert %{journeys: [%{id: "deactivate_a_person", reasons: [reason]}]} =
               touched(root, old, new)

      assert reason == %{
               symbol: policy,
               kind: "policy",
               change: "added",
               via: [@member <> "#resource"]
             }
    end

    test "a change to the action a journey's form submit runs", %{root: root} do
      old = manifest()
      new = edit(old, @team <> "#actions/create", &Map.put(&1, "steps", ["Some.Validation"]))

      assert %{journeys: [%{id: "set_up_a_team", symbol: @team_journey, reasons: [reason]}]} =
               touched(root, old, new)

      assert reason == %{
               symbol: @team <> "#actions/create",
               kind: "action",
               change: "changed",
               via: []
             }
    end

    test "a policy added to the resource a journey's form submit runs on", %{root: root} do
      old = manifest()
      policy = @team <> "#policies/0"

      new =
        Map.update!(old, "symbols", fn symbols ->
          [
            %{"id" => policy, "kind" => "policy", "name" => "0", "dsl_path" => ["policies"]}
            | symbols
          ]
        end)

      assert %{journeys: [%{id: "set_up_a_team", reasons: [reason]}]} = touched(root, old, new)

      assert reason == %{
               symbol: policy,
               kind: "policy",
               change: "added",
               via: [@team <> "#resource"]
             }
    end

    test "a change to the journey itself", %{root: root} do
      old = manifest()
      new = edit(old, @deactivate_journey, &Map.put(&1, "declaration_hash", "other"))

      assert %{journeys: [%{reasons: [reason]}]} = touched(root, old, new)
      assert reason == %{symbol: @deactivate_journey, kind: "journey", change: "changed", via: []}
    end

    test "a change nothing a journey references touches no journey", %{root: root} do
      old = manifest()

      new =
        old
        |> edit(
          "ash:v0:AshAgentTools.Test.Journeys.Ledger#actions/create",
          &Map.put(&1, "accept", [])
        )
        |> edit(@member <> "#actions/activate", &Map.put(&1, "accept", ["email"]))

      report = touched(root, old, new)
      assert report.summary.changed == 2
      assert report.journeys == []

      assert touched(root, old, old).journeys == []
    end

    test "an unknown or unreadable manifest is an error, never no impact", %{root: root} do
      good = write!(root, "good.json", manifest())
      unknown = write!(root, "unknown.json", Map.put(manifest(), "manifest_version", "9"))
      File.write!(Path.join(root, "broken.json"), "{\"symbols\": [")
      no_symbols = write!(root, "none.json", %{"manifest_version" => "0"})

      for {path, message} <- [
            {unknown, "unknown version"},
            {Path.join(root, "broken.json"), "not valid JSON"},
            {no_symbols, "not a semantic manifest"},
            {Path.join(root, "missing.json"), "cannot read"}
          ] do
        assert_raise ArgumentError, ~r/#{message}/, fn ->
          AshAgentTools.journeys_touched(good, path)
        end

        assert_raise ArgumentError, ~r/#{message}/, fn ->
          AshAgentTools.journeys_touched(path, good)
        end
      end
    end
  end

  describe "the declared journeys and their proof" do
    test "a journey with no approved run is not proven, with the reason" do
      assert {:ok, %{journeys: journeys}} = AshAgentTools.journeys()
      assert Enum.map(journeys, & &1.id) == ["deactivate_a_person", "open_home", "set_up_a_team"]

      for journey <- journeys, locale <- journey.locales do
        assert %{not_proven: [_ | _], refusal: :unapproved} = locale
        refute Map.has_key?(locale, :proven)
      end
    end

    test "an approved run proves its journey in its locale, by its commit and run", %{root: root} do
      Runs.approve!(root, "deactivate_a_person", "en", "ci-7")

      assert {:ok, %{journeys: [journey]}} = AshAgentTools.journeys(id: "deactivate_a_person")
      assert journey.surfaces == ["people"]

      assert [%{surface: "people", id: "people.deactivate", action: :deactivate}] =
               journey.row_actions

      assert [en, fr] = journey.locales

      assert %{
               locale: "en",
               proven: %{commit: commit, run_id: "ci-7", locale: "en"},
               title: "Deactivate a person"
             } = en

      assert commit == Runs.commit()
      assert %{locale: "fr", refusal: :unapproved, not_proven: [_ | _]} = fr
    end

    test "a stale lock entry is never reported as proven", %{root: root} do
      Runs.approve!(root, "deactivate_a_person", "en")

      lock_path = AshJourneys.Lock.path(root)
      lock = lock_path |> File.read!() |> Jason.decode!()

      stale =
        update_in(lock, ["journeys", "deactivate_a_person", "en"], fn entry ->
          Map.new(entry, fn
            {"hash", _hash} ->
              {"hash", String.duplicate("a", 64)}

            pair ->
              pair
          end)
        end)

      assert stale != lock
      File.write!(lock_path, Jason.encode!(stale))

      assert {:ok, %{journeys: [journey]}} = AshAgentTools.journeys(id: "deactivate_a_person")
      assert [%{locale: "en", refusal: :stale, not_proven: [_ | _]} = en, _fr] = journey.locales
      refute Map.has_key?(en, :proven)
    end

    test "by surface: the journeys that walk it, none for a registered one no journey walks" do
      assert {:ok, %{journeys: [%{id: "deactivate_a_person"}]}} =
               AshAgentTools.journeys(surface: "people")

      assert {:ok, %{journeys: [%{id: "open_home"}]}} = AshAgentTools.journeys(surface: "home")
      assert {:ok, %{journeys: []}} = AshAgentTools.journeys(surface: "settings")
    end

    test "an unknown surface or journey id answers with did_you_mean" do
      assert {:error, %{error: error, did_you_mean: ["people"]}} =
               AshAgentTools.journeys(surface: "peple")

      assert error =~ "not a surface"

      assert {:error, %{did_you_mean: ["open_home"]}} = AshAgentTools.journeys(id: "open_hom")
    end
  end

  describe "the MCP tools" do
    test "ash_journeys answers as the facade, and refuses an unknown surface" do
      assert {:ok, %{journeys: [%{id: "deactivate_a_person"}]}} =
               Tools.call("ash_journeys", %{"surface" => "people"})

      assert {:error, %{did_you_mean: ["people"]}} =
               Tools.call("ash_journeys", %{"surface" => "peple"})

      assert {:error, %{did_you_mean: ["deactivate_a_person"]}} =
               Tools.call("ash_journeys", %{"id" => "deactivate_a_persn"})
    end

    test "ash_journeys_touched reads manifests in the project root, against the current code" do
      dir = Path.join(File.cwd!(), "tmp/journeys_test_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)

      old = edit(manifest(), @deactivate_row, &put_in(&1, ["manifest", "label"], "Off"))
      path = write!(dir, "old.json", old)
      relative = Path.relative_to(path, File.cwd!())

      assert {:ok, %{journeys: [%{id: "deactivate_a_person", reasons: reasons}], new_file: nil}} =
               Tools.call("ash_journeys_touched", %{"old" => relative})

      assert %{symbol: @deactivate_row, kind: "a2ui_row_action", change: "changed", via: []} in reasons

      assert {:ok, %{journeys: []}} =
               Tools.call("ash_journeys_touched", %{"old" => relative, "new" => relative})

      assert {:error, %{error: "file must be inside the project root" <> _}} =
               Tools.call("ash_journeys_touched", %{"old" => "/etc/hostname"})

      assert {:error, %{error: "a string \"old\" argument is required"}} =
               Tools.call("ash_journeys_touched", %{})
    end
  end

  describe "mix ash_agent.journeys" do
    test "--surface lists the journeys that walk it, as JSON" do
      output = capture_io(fn -> Mix.Tasks.AshAgent.Journeys.run(["--surface", "people"]) end)
      assert %{"journeys" => [%{"id" => "deactivate_a_person"}]} = Jason.decode!(output)
    end

    test "--touched names the journeys a change since a manifest touches", %{root: root} do
      old =
        write!(
          root,
          "old.json",
          edit(manifest(), @surface, &put_in(&1, ["manifest", "title"], "X"))
        )

      output = capture_io(fn -> Mix.Tasks.AshAgent.Journeys.run(["--touched", old]) end)

      assert %{"journeys" => [%{"id" => "deactivate_a_person", "reasons" => [reason]}]} =
               Jason.decode!(output)

      assert reason["symbol"] == @surface
    end
  end
end
