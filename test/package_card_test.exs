# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.PackageCardTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureIO

  alias AshAgentTools.PackageCard
  alias Mix.Tasks.AshAgent.PackageCard, as: Task

  @moduletag :tmp_dir

  @mix """
  defmodule Demo.MixProject do
    use Mix.Project
    @description \"\"\"
    Rules as data,
    for demos.
    \"\"\"
    def project, do: [app: :demo, version: "0.1.0", description: @description, deps: deps()]

    defp deps do
      [
        {:needed, "~> 1.0"},
        {:extra, github: "o/extra", optional: true},
        {:checked, "~> 1.0", only: [:dev, :test]}
      ]
    end
  end
  """

  @readme "# Demo\n\nBy hand.\n\n" <>
            Enum.map_join(
              PackageCard.region_names(),
              "\n\n",
              &"<!-- package-card:#{&1}:start -->\n<!-- package-card:#{&1}:end -->"
            ) <> "\n"

  defp card do
    %{
      "status" => %{"stage" => "early", "note" => "The API may change."},
      "spectrum" => %{"rung" => "declaration", "note" => "It decides."},
      "links" => %{
        "domain_map" => "https://example.com/map",
        "spectrum" => "https://example.com/s"
      },
      "works_with" =>
        for package <- ~w(needed extra checked elsewhere) do
          %{"package" => package, "enables" => "a|b", "evidence" => "lib/demo.ex"}
        end,
      "surfaces" => [%{"name" => "Demo", "kind" => "DSL", "evidence" => "lib/demo.ex"}],
      "example" => "lib/demo.ex",
      "limits" => ["It never calls a model."]
    }
  end

  defp package(root, card, mix \\ @mix) do
    File.mkdir_p!(Path.join(root, "lib"))
    File.write!(Path.join(root, "lib/demo.ex"), "")
    File.write!(Path.join(root, "README.md"), @readme)
    File.write!(Path.join(root, "package_card.json"), Jason.encode!(card))
    if mix, do: File.write!(Path.join(root, "mix.exs"), mix)
    root
  end

  test "the purpose and how each package arrives come from mix.exs", %{tmp_dir: root} do
    card = root |> package(card()) |> PackageCard.load!()

    assert card["purpose"] == "Rules as data, for demos."

    assert Map.new(card["works_with"], &{&1["package"], &1["arrives"]}) == %{
             "needed" => "required dependency",
             "extra" => "optional dependency",
             "checked" => "development and tests",
             "elsewhere" => "joined by the host, or by the other package"
           }
  end

  test "a description may be concatenated or a function", %{tmp_dir: root} do
    for {written, at} <- Enum.with_index([~s("One " <> "two"), "description()"]) do
      mix = """
      defmodule Demo.MixProject do
        def project, do: [app: :demo, description: #{written}]
        defp description do
          "One two"
        end
      end
      """

      dir = package(Path.join(root, "#{at}"), card(), mix)
      assert PackageCard.load!(dir)["purpose"] == "One two"
    end
  end

  test "the task renders, then agrees with itself, and --check writes nothing", %{tmp_dir: root} do
    package(root, card())
    readme = Path.join(root, "README.md")

    capture_io(:stderr, fn ->
      assert catch_exit(Task.run(["--check", "--root", root])) == {:shutdown, 1}
    end)

    assert File.read!(readme) == @readme

    capture_io(fn -> Task.run(["--root", root]) end)
    text = File.read!(readme)
    assert text =~ "By hand."
    assert text =~ "| `extra` | a\\|b | optional dependency | [code](lib/demo.ex) |"
    assert text =~ "- It never calls a model."

    assert capture_io(fn -> Task.run(["--check", "--root", root]) end) =~ "up to date"
  end

  test "a claim whose evidence is gone fails", %{tmp_dir: root} do
    package(root, card())
    File.rm!(Path.join(root, "lib/demo.ex"))
    assert_raise Mix.Error, ~r/cites lib\/demo.ex/, fn -> PackageCard.load!(root) end
  end

  test "evidence outside the package is refused", %{tmp_dir: root} do
    File.write!(Path.join(root, "secret"), "")
    dir = package(Path.join(root, "pkg"), Map.put(card(), "example", "../secret"))
    assert_raise Mix.Error, ~r/not a file in the package/, fn -> PackageCard.load!(dir) end
  end

  test "a fact another file owns, a missing limit and an unknown key are refused", %{
    tmp_dir: root
  } do
    for {change, message} <- [
          {&Map.put(&1, "purpose", "Again."), ~r/drop "purpose"/},
          {&Map.put(&1, "limits", []), ~r/needs "limits"/},
          {&Map.put(&1, "version", "1"), ~r/Unknown key\(s\) "version"/},
          {&Map.delete(&1, "example"), ~r/needs an "example"/},
          {&put_in(&1["spectrum"]["rung"], "magic"), ~r/spectrum.rung/}
        ] do
      package(root, change.(card()))
      assert_raise Mix.Error, message, fn -> PackageCard.load!(root) end
    end
  end

  test "without a mix.exs the card states the purpose", %{tmp_dir: root} do
    package(root, card(), nil)
    assert_raise Mix.Error, ~r/no mix.exs/, fn -> PackageCard.load!(root) end

    package(root, Map.put(card(), "purpose", "A plugin."), nil)
    assert PackageCard.load!(root)["purpose"] == "A plugin."
  end

  test "a README missing a region is refused" do
    assert_raise Mix.Error, ~r/missing regions: overview/, fn ->
      PackageCard.rewrite("# Demo\n", %{})
    end
  end
end
