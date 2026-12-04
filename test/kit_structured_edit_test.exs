# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.KitStructuredEditTest do
  use ExUnit.Case, async: true

  alias AshAgentTools.Kit
  alias AshAgentTools.Kit.{Json, Markdown, Rewrite, Symbol}

  @source """
  defmodule Demo.Ops do
    @moduledoc "Operations."

    @timeout 5_000

    @doc "Lists files."
    def list_files(root, opts) do
      {root, opts}
    end

    # one clause per shape
    def size(nil), do: 0
    def size(list), do: length(list)

    defmodule Inner do
      @timeout 1
      def x, do: @timeout
    end
  end
  """

  setup do
    root = Path.join(System.tmp_dir!(), "kit-sx-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(root, "lib"))
    File.write!(Path.join(root, "lib/ops.ex"), @source)
    on_exit(fn -> File.rm_rf!(root) end)
    {:ok, root: root}
  end

  defp read(root, rel), do: File.read!(Path.join(root, rel))

  describe "symbol: locate" do
    test "functions, docs, moduledoc and attributes by name path" do
      assert {:ok, %{kind: :function, start_line: 7, end_line: 9}} =
               Symbol.locate(@source, "lib/ops.ex", "Demo.Ops.list_files/2")

      assert {:ok, %{kind: :function, start_line: 11, end_line: 13}} =
               Symbol.locate(@source, "lib/ops.ex", "Demo.Ops.size/1")

      assert {:ok, %{kind: :doc, start_line: 6, end_line: 6}} =
               Symbol.locate(@source, "lib/ops.ex", "Demo.Ops.list_files/2@doc")

      assert {:ok, %{kind: :attribute, start_line: 2}} =
               Symbol.locate(@source, "lib/ops.ex", "Demo.Ops@moduledoc")

      # the module's own @timeout, not the nested module's
      assert {:ok, %{kind: :attribute, start_line: 4, indent: "  "}} =
               Symbol.locate(@source, "lib/ops.ex", "Demo.Ops@timeout")

      assert {:ok, %{start_line: 16}} =
               Symbol.locate(@source, "lib/ops.ex", "Demo.Ops.Inner@timeout")
    end

    test "an unknown symbol suggests near names" do
      assert {:error, {:symbol_not_found, _, suggestions}} =
               Symbol.locate(@source, "lib/ops.ex", "Demo.Ops.list_file/2")

      assert "Demo.Ops.list_files/2" in suggestions
    end
  end

  describe "symbol: edit (no Mix project, so no format/compile gate)" do
    test "replaces every clause, re-indenting column-0 text", %{root: root} do
      new = "def size(list), do: Enum.count(list)"

      assert {:ok, report} = Symbol.edit(root, "lib/ops.ex", "Demo.Ops.size/1", new)
      assert report.kind == :function
      assert report.diff =~ "+  def size(list), do: Enum.count(list)"
      text = read(root, "lib/ops.ex")
      assert text =~ "\n  def size(list), do: Enum.count(list)\n"
      refute text =~ "def size(nil)"
      refute text =~ "one clause per shape"
    end

    test "replaces a @doc and deletes a function", %{root: root} do
      assert {:ok, _} =
               Symbol.edit(
                 root,
                 "lib/ops.ex",
                 "Demo.Ops.list_files/2@doc",
                 ~s(@doc "Lists them.")
               )

      assert read(root, "lib/ops.ex") =~ ~s(  @doc "Lists them."\n  def list_files)

      assert {:ok, _} = Symbol.edit(root, "lib/ops.ex", "Demo.Ops.size/1", nil, mode: "delete")
      refute read(root, "lib/ops.ex") =~ "def size"
      refute read(root, "lib/ops.ex") =~ "\n\n\n"
    end

    test "inserts after a function", %{root: root} do
      assert {:ok, _} =
               Symbol.edit(root, "lib/ops.ex", "Demo.Ops.list_files/2", "def other, do: :ok",
                 mode: :insert_after
               )

      assert read(root, "lib/ops.ex") =~ "    {root, opts}\n  end\n\n  def other, do: :ok\n"
    end

    test "a result that does not parse writes nothing", %{root: root} do
      assert {:error, {:syntax_error, msg}} =
               Symbol.edit(root, "lib/ops.ex", "Demo.Ops.size/1", "def size(list) do")

      assert msg =~ "nothing was written"
      assert read(root, "lib/ops.ex") == @source
    end

    test "a stale digest is refused", %{root: root} do
      assert {:error, {:stale_file, _}} =
               Symbol.edit(root, "lib/ops.ex", "Demo.Ops.size/1", "def size(_), do: 0",
                 expected_digest: "sha256:00"
               )

      assert {:ok, _} =
               Symbol.edit(root, "lib/ops.ex", "Demo.Ops.size/1", "def size(_), do: 0",
                 expected_digest: Kit.digest(@source)
               )
    end
  end

  describe "symbol: edit in a Mix project (format + compile gate)" do
    setup %{root: root} do
      File.write!(Path.join(root, "mix.exs"), """
      defmodule Demo.MixProject do
        use Mix.Project
        def project, do: [app: :demo, version: "0.1.0", deps: []]
      end
      """)

      File.write!(Path.join(root, ".formatter.exs"), ~s([inputs: ["lib/**/*.ex"]]\n))
      :ok
    end

    @tag timeout: 180_000
    test "formats the file, and reverts an edit that breaks compilation", %{root: root} do
      assert {:ok, report} =
               Symbol.edit(
                 root,
                 "lib/ops.ex",
                 "Demo.Ops.size/1",
                 "def size(list),do:   length( list )"
               )

      assert report.format == :formatted
      # `ok` is false: the unused @timeout is a new warning in a touched file
      assert report.diagnostics.errors == []
      assert Enum.any?(report.diagnostics.new_warnings, &(&1.file == "lib/ops.ex"))
      assert read(root, "lib/ops.ex") =~ "  def size(list), do: length(list)\n"
      good = read(root, "lib/ops.ex")

      assert {:error, {:compile_errors, [error | _]}} =
               Symbol.edit(
                 root,
                 "lib/ops.ex",
                 "Demo.Ops.size/1",
                 "def size(list), do: undefined_var + list"
               )

      assert error.file == "lib/ops.ex"
      assert read(root, "lib/ops.ex") == good
    end
  end

  describe "markdown sections" do
    @doc_md """
    # Guide

    Intro.

    ## Setup

    Install it.

    ### Postgres

    Run pg.

    ## Usage

    Use it.

    ```sh
    # not a heading
    ```
    """

    setup %{root: root} do
      File.write!(Path.join(root, "GUIDE.md"), @doc_md)
      :ok
    end

    test "replace keeps the heading and drops the subtree", %{root: root} do
      assert {:ok, r} = Markdown.edit_section(root, "GUIDE.md", "Guide > Setup", "New setup.")
      assert r.section == "Guide > Setup"
      text = read(root, "GUIDE.md")
      assert text =~ "## Setup\n\nNew setup.\n\n## Usage"
      refute text =~ "Postgres"
    end

    test "append, prepend and a unique title", %{root: root} do
      assert {:ok, _} =
               Markdown.edit_section(root, "GUIDE.md", "Postgres", "Then migrate.", mode: :append)

      assert read(root, "GUIDE.md") =~ "Run pg.\n\nThen migrate.\n\n## Usage"

      assert {:ok, _} =
               Markdown.edit_section(root, "GUIDE.md", "Usage", "First:", mode: "prepend")

      assert read(root, "GUIDE.md") =~ "## Usage\n\nFirst:\n\nUse it."
    end

    test "insert_after adds a sibling; delete removes the subtree", %{root: root} do
      assert {:ok, _} =
               Markdown.edit_section(root, "GUIDE.md", "Guide > Setup", "## Deploy\n\nShip it.",
                 mode: :insert_after
               )

      text = read(root, "GUIDE.md")
      assert text =~ "Run pg.\n\n## Deploy\n\nShip it.\n\n## Usage"

      assert {:ok, _} =
               Markdown.edit_section(root, "GUIDE.md", "Guide > Setup", nil, mode: :delete)

      text = read(root, "GUIDE.md")
      refute text =~ "Setup"
      refute text =~ "Postgres"
      assert text =~ "Intro.\n\n## Deploy"
    end

    test "content that would close the section is refused", %{root: root} do
      assert {:error, {:heading_too_shallow, _}} =
               Markdown.edit_section(root, "GUIDE.md", "Guide > Setup", "## Sneaky\n\ntext")

      assert read(root, "GUIDE.md") == @doc_md
      assert {:ok, _} = Markdown.edit_section(root, "GUIDE.md", "Guide > Setup", "### Sub\n\nok")
    end

    test "unknown and ambiguous sections", %{root: root} do
      assert {:error, {:section_not_found, "Nope", paths}} =
               Markdown.edit_section(root, "GUIDE.md", "Nope", "x")

      assert "Guide > Setup > Postgres" in paths
      File.write!(Path.join(root, "two.md"), "# A\n\n## X\n\n# B\n\n## X\n")

      assert {:error, {:ambiguous_section, "X", ["A > X", "B > X"]}} =
               Markdown.edit_section(root, "two.md", "X", "y")

      assert {:ok, _} = Markdown.edit_section(root, "two.md", "B > X", "y")
    end
  end

  describe "json pointer edits" do
    setup %{root: root} do
      File.write!(
        Path.join(root, "conf.json"),
        ~s({\n    "name": "x",\n    "list": [1, 2],\n    "nested": {"a": 1}\n}\n)
      )

      File.write!(
        Path.join(root, "schema.json"),
        ~s({"type": "object", "properties": {"name": {"type": "string"}}, "required": ["name"]})
      )

      :ok
    end

    test "set and delete keep key order and indentation", %{root: root} do
      ops = [
        %{"op" => "set", "pointer" => "/nested/b", "value" => %{"z" => 1, "y" => 2}},
        %{"op" => "set", "pointer" => "/list/-", "value" => 3},
        %{op: "delete", pointer: "/list/0"},
        %{"op" => "set", "pointer" => "/a~1b", "value" => true}
      ]

      assert {:ok, r} = Json.edit(root, "conf.json", ops)
      assert r.operations == 4
      text = read(root, "conf.json")
      assert text =~ ~s(\n    "name": "x",\n)
      assert String.ends_with?(text, "}\n")

      assert %{
               "list" => [2, 3],
               "nested" => %{"a" => 1, "b" => %{"y" => 2, "z" => 1}},
               "a/b" => true
             } =
               Jason.decode!(text)

      assert [{"name", _}, {"list", _}, {"nested", _}, {"a/b", _}] =
               Jason.decode!(text, objects: :ordered_objects).values
    end

    test "a failing operation applies none", %{root: root} do
      before = read(root, "conf.json")

      assert {:error, {:operation_failed, 1, _}} =
               Json.edit(root, "conf.json", [
                 %{"op" => "set", "pointer" => "/name", "value" => "y"},
                 %{"op" => "delete", "pointer" => "/missing/x"}
               ])

      assert read(root, "conf.json") == before
    end

    test "the schema check refuses a violation", %{root: root} do
      before = read(root, "conf.json")

      assert {:error, {:schema_violation, _}} =
               Json.edit(root, "conf.json", [%{"op" => "delete", "pointer" => "/name"}],
                 schema: "schema.json"
               )

      assert read(root, "conf.json") == before

      assert {:ok, _} =
               Json.edit(
                 root,
                 "conf.json",
                 [%{"op" => "set", "pointer" => "/name", "value" => "z"}],
                 schema: "schema.json"
               )
    end
  end

  describe "rewrite (codemods)" do
    test "previews, then applies", %{root: root} do
      File.write!(Path.join(root, "lib/dbg.ex"), """
      defmodule Demo.Dbg do
        def a(x), do: IO.inspect(x, label: "a")
        def b(y), do: IO.inspect(y, label: "b")
      end
      """)

      assert {:ok, preview} =
               Rewrite.rewrite(root, "IO.inspect(expr, _)", "dbg(expr)", paths: ["lib/**/*.ex"])

      assert preview.dry_run
      assert preview.matches == 2
      assert [%{path: "lib/dbg.ex", matches: 2}] = preview.files
      assert [sample] = preview.samples
      assert sample =~ "+  def a(x), do: dbg(x)"
      assert read(root, "lib/dbg.ex") =~ "IO.inspect"

      assert {:ok, applied} =
               Rewrite.rewrite(root, "IO.inspect(expr, _)", "dbg(expr)",
                 paths: ["lib/dbg.ex"],
                 dry_run: false
               )

      refute applied.dry_run
      refute read(root, "lib/dbg.ex") =~ "IO.inspect"
      assert read(root, "lib/dbg.ex") =~ "def b(y), do: dbg(y)"
    end

    test "no files and no matches", %{root: root} do
      assert {:error, {:no_files, _}} = Rewrite.rewrite(root, "x", "y", paths: ["nope/*.ex"])
      assert {:ok, %{matches: 0}} = Rewrite.rewrite(root, "IO.puts(_)", "x", paths: ["lib/*.ex"])

      assert {:error, {:no_match, _}} =
               Rewrite.rewrite(root, "IO.puts(_)", "x", paths: ["lib/*.ex"], dry_run: false)
    end
  end
end
