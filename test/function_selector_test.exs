# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.FunctionSelectorTest do
  use ExUnit.Case, async: false

  alias AshAgentTools.CodeSubjects
  alias AshAgentTools.FunctionSelector
  alias AshAgentTools.SemanticManifest
  alias AshAgentTools.Test.FunctionProbe

  doctest AshAgentTools.FunctionSelector

  @probe "AshAgentTools.Test.FunctionProbe"
  @probe_file "test/support/function_probe.ex"

  # The id grammar hosts validate `ash:v0` ids with.
  @host_grammar ~r|\Aash:v0:[A-Z][A-Za-z0-9_.]*#[^\s#/]+(/[^\s#/]+)*\z|

  defp probe(rest), do: "ash:v0:#{@probe}#function:#{rest}"
  defp error(result), do: with({:error, %{error: code, message: _}} <- result, do: code)

  describe "new/3 and parse/1" do
    test "print and read back the same text, ? and ! and non-ASCII names included" do
      for {name, arity} <- [
            {"register", 2},
            {"ready?", 0},
            {"run!", 1},
            {"_hidden", 0},
            {"__struct__", 1},
            {"été", 1},
            {"wide", 255}
          ] do
        assert {:ok, text} = FunctionSelector.new(@probe, name, arity)
        assert text == probe("#{name}/#{arity}")
        assert text =~ @host_grammar

        assert {:ok, parsed} = FunctionSelector.parse(text)
        assert parsed == %{module: @probe, name: name, arity: arity}
        assert {:ok, ^text} = FunctionSelector.new(parsed.module, parsed.name, parsed.arity)
      end
    end

    test "new/3 takes atoms and strings alike, and does not look the function up" do
      assert FunctionSelector.new(FunctionProbe, :register, 2) ==
               FunctionSelector.new(@probe, "register", 2)

      assert {:ok, "ash:v0:No.Such.Thing#function:nope/9"} =
               FunctionSelector.new("No.Such.Thing", "nope", 9)
    end

    test "new/3 refuses names the grammar cannot carry" do
      for name <-
            ["<~>", "/", "+", :+, "odd name", "", "a/1", "a#b", "Upper", "1a", "a\n"] ++
              ["a?b", "-x-", "a:b", <<255>>, nil, 1] do
        assert error(FunctionSelector.new(@probe, name, 1)) == "invalid_function_name",
               inspect(name)
      end

      for module <-
            [:lists, nil, true, "", "my_app", "My App", "A#b", "A.", ".A", "A..B"] ++
              ["A.b", "Elixir.A", "A\n", :A, <<255>>, 1] do
        assert error(FunctionSelector.new(module, "f", 1)) == "invalid_module", inspect(module)
      end

      for arity <- [-1, 256, "1", 1.0, nil] do
        assert error(FunctionSelector.new(@probe, "f", arity)) == "invalid_arity"
      end
    end

    test "names no module or function can have, by length, are refused" do
      assert {:ok, _} = FunctionSelector.new(String.duplicate("A", 243), "f", 1)
      assert error(FunctionSelector.new(String.duplicate("A", 244), "f", 1)) == "invalid_module"
      assert {:ok, _} = FunctionSelector.new(@probe, String.duplicate("é", 255), 1)

      assert error(FunctionSelector.new(@probe, String.duplicate("a", 256), 1)) ==
               "invalid_function_name"
    end

    test "parse/1 refuses malformed text" do
      for rest <-
            ["", "f", "f/", "/1", "f/x", "f/-1", "f/01", "f/+1", "f/1/2", "f/1\n", "f/ 1"] ++
              ["f/1000"] do
        assert error(FunctionSelector.parse(probe(rest))) == "malformed_function_selector",
               inspect(rest)
      end

      assert error(FunctionSelector.parse(probe("f/256"))) == "invalid_arity"
      assert error(FunctionSelector.parse(probe("<~>/2"))) == "invalid_function_name"
      assert error(FunctionSelector.parse("ash:v0:m#function:f/1")) == "invalid_module"
    end

    test "a DSL id is not a function selector, a section named function or functions included" do
      for id <- ~w(ash:v0:A.B#resource ash:v0:A.B#actions/read ash:v0:A.B#actions/read:1
                   ash:v0:A.B#policies/0 ash:v0:A.B#function/register/2
                   ash:v0:A.B#functions/register/2 ash:v0:A.B#code_interface/create!/2
                   ash:v1:A.B#function:f/1 A.B.f/1) ++ ["", nil, :f] do
        assert error(FunctionSelector.parse(id)) == "not_a_function_selector", inspect(id)
        assert error(FunctionSelector.resolve(id)) == "not_a_function_selector", inspect(id)
      end
    end

    test "no id of the semantic manifest reads as a function selector" do
      ids = Enum.map(SemanticManifest.build(:ash_agent_tools)["symbols"], & &1["id"])
      assert ids != []

      for id <- ids, do: assert(error(FunctionSelector.parse(id)) == "not_a_function_selector")
    end
  end

  describe "resolve/1" do
    test "a public and a private function" do
      assert {:ok, report} = FunctionSelector.resolve(probe("register/2"))
      assert %{module: @probe, name: "register", arity: 2, visibility: :public} = report
      assert report.selector == probe("register/2")
      assert Path.relative_to_cwd(report.source.file) == @probe_file
      assert line(report) =~ "def register(name, role)"

      assert {:ok, report} = FunctionSelector.resolve(probe("normalize/1"))
      assert report.visibility == :private
      assert line(report) =~ "defp normalize(name) when is_atom(name)"
      assert Jason.encode!(report)
    end

    test "several clauses are one symbol, at the first clause" do
      assert {:ok, report} = FunctionSelector.resolve(probe("many/1"))
      assert line(report) =~ "def many(0)"
    end

    test "an arity made by defaults is the defined function" do
      assert {:ok, defined} = FunctionSelector.resolve(probe("with_defaults/3"))
      assert defined.selector == probe("with_defaults/3")

      assert FunctionSelector.resolve(probe("with_defaults/1")) == {:ok, defined}
      assert FunctionSelector.resolve(probe("with_defaults/2")) == {:ok, defined}
      assert error(FunctionSelector.resolve(probe("with_defaults/0"))) == "unknown_function"
      assert error(FunctionSelector.resolve(probe("with_defaults/4"))) == "unknown_function"

      assert {:ok, %{arity: 2, visibility: :private}} =
               FunctionSelector.resolve(probe("private_defaults/1"))
    end

    test "two arities written apart are two symbols" do
      assert {:ok, %{arity: 1}} = FunctionSelector.resolve(probe("overloaded/1"))
      assert {:ok, %{arity: 2}} = FunctionSelector.resolve(probe("overloaded/2"))
    end

    test "names ending in ? and !, and a non-ASCII name" do
      for rest <- ["ready?/0", "run!/1", "été/1"] do
        selector = probe(rest)
        assert {:ok, %{selector: ^selector}} = FunctionSelector.resolve(selector)
      end
    end

    test "every function the code subjects read out of the file resolves to itself" do
      names =
        for %{kind: :function, name_path: @probe <> "." <> function} <-
              CodeSubjects.scan(File.cwd!(), paths: [@probe_file]).subjects,
            [name, arity] = String.split(function, "/"),
            name in ~w(register many with_defaults overloaded normalize private_defaults),
            do: {name, String.to_integer(arity)}

      assert length(names) == 7

      for {name, arity} <- names do
        {:ok, selector} = FunctionSelector.new(@probe, name, arity)
        assert {:ok, %{selector: ^selector}} = FunctionSelector.resolve(selector)
      end
    end

    test "macros are refused, private ones too" do
      assert error(FunctionSelector.resolve(probe("shout/1"))) == "macro"
      assert error(FunctionSelector.resolve(probe("twice/1"))) == "macro"
    end

    test "an unknown module, name or arity is refused and makes no atom" do
      n = System.unique_integer([:positive])
      module = "Nope#{n}.Missing"
      name = "nope_#{n}"

      assert error(FunctionSelector.resolve("ash:v0:#{module}#function:f/1")) == "unknown_module"
      assert error(FunctionSelector.resolve(probe("#{name}/1"))) == "unknown_function"
      assert error(FunctionSelector.resolve(probe("register/3"))) == "unknown_function"
      # one letter short of a function that exists
      assert error(FunctionSelector.resolve(probe("registe/2"))) == "unknown_function"
      # a module is named in full, never by a suffix
      assert error(FunctionSelector.resolve("ash:v0:FunctionProbe#function:register/2")) ==
               "unknown_module"

      # names the compiler adds are not declared by the module
      assert error(FunctionSelector.resolve(probe("module_info/0"))) == "unknown_function"

      assert_raise ArgumentError, fn -> String.to_existing_atom("Elixir." <> module) end
      assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
    end
  end

  describe "resolve/1 on compiled files" do
    setup do
      dir =
        Path.join(System.tmp_dir!(), "function_selector_#{System.unique_integer([:positive])}")

      File.mkdir_p!(dir)
      Code.prepend_path(dir)

      on_exit(fn ->
        Code.delete_path(dir)
        File.rm_rf!(dir)
      end)

      %{dir: dir}
    end

    test "a module nothing has loaded resolves, and so does one whose source is gone", %{dir: dir} do
      module = "Unloaded#{System.unique_integer([:positive])}"
      source = Path.join(dir, "unloaded.ex")
      File.write!(source, "defmodule #{module} do\n  def f, do: g()\n  defp g, do: 1\nend\n")
      assert {_, 0} = System.cmd("elixirc", ["-o", dir, source], stderr_to_stdout: true)
      File.rm!(source)

      assert_raise ArgumentError, fn -> String.to_existing_atom("Elixir." <> module) end

      assert {:ok, report} = FunctionSelector.resolve("ash:v0:#{module}#function:g/0")
      assert report.visibility == :private
      # where it was compiled from; the file itself is not checked
      assert report.source.file == source
      assert report.source.line == 3
    end

    test "a beam without debug info is refused, not guessed at", %{dir: dir} do
      module = "Stripped#{System.unique_integer([:positive])}"
      source = Path.join(dir, "stripped.ex")
      File.write!(source, "defmodule #{module} do\n  def f(a \\\\ 1), do: a\nend\n")
      assert {_, 0} = System.cmd("elixirc", ["-o", dir, source], stderr_to_stdout: true)

      selector = "ash:v0:#{module}#function:f/1"
      path = Path.join(dir, "Elixir.#{module}.beam")
      beam = File.read!(path)
      assert {:ok, %{arity: 1}} = FunctionSelector.resolve(selector)

      {:ok, {_module, stripped}} = :beam_lib.strip(beam)
      File.write!(path, stripped)
      assert error(FunctionSelector.resolve(selector)) == "no_debug_info"

      File.write!(path, "not a beam")
      assert error(FunctionSelector.resolve(selector)) == "no_debug_info"
    end

    test "a module compiled in memory is not answered from an older file", %{dir: dir} do
      module = "Reloaded#{System.unique_integer([:positive])}"
      source = Path.join(dir, "reloaded.ex")
      File.write!(source, "defmodule #{module} do\n  def old, do: 1\nend\n")
      assert {_, 0} = System.cmd("elixirc", ["-o", dir, source], stderr_to_stdout: true)
      assert {:ok, _} = FunctionSelector.resolve("ash:v0:#{module}#function:old/0")

      code = "defmodule #{module} do\n  def new, do: 1\nend"

      # it warns that it redefines the module, which is the point
      {[{loaded, _beam}], _warning} =
        ExUnit.CaptureIO.with_io(:stderr, fn -> Code.compile_string(code) end)

      on_exit(fn ->
        :code.purge(loaded)
        :code.delete(loaded)
      end)

      for name <- ["old", "new"] do
        assert error(FunctionSelector.resolve("ash:v0:#{module}#function:#{name}/0")) ==
                 "no_debug_info"
      end
    end

    test "a file holding another module is not that module", %{dir: dir} do
      File.cp!(:code.which(FunctionProbe), Path.join(dir, "Elixir.Impostor.beam"))

      assert error(FunctionSelector.resolve("ash:v0:Impostor#function:register/2")) ==
               "unknown_module"
    end
  end

  defp line(%{source: %{file: file, line: line}}),
    do: file |> File.read!() |> String.split("\n") |> Enum.at(line - 1)
end
