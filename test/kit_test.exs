# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.KitTest do
  use ExUnit.Case, async: true

  alias AshAgentTools.Kit
  alias AshAgentTools.Kit.{Diagnostics, Edit, Glob, Grep, Read, Shell}

  setup do
    root = Path.join(System.tmp_dir!(), "kit-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(root, "lib/sub"))

    File.write!(
      Path.join(root, "lib/a.ex"),
      "defmodule A do\n  def one, do: 1\n\n  def two, do: 2\nend\n"
    )

    File.write!(Path.join(root, "lib/sub/b.ex"), "defmodule B do\n  def three, do: 3\nend\n")
    File.write!(Path.join(root, "README.md"), "# Title\n\nText one.\n\n## Section\n\nMore.\n")
    File.write!(Path.join(root, ".gitignore"), "ignored/\n")
    File.mkdir_p!(Path.join(root, "ignored"))
    File.write!(Path.join(root, "ignored/x.ex"), "defmodule X do\nend\n")
    {_, 0} = System.cmd("git", ["init", "-q", root])
    {_, 0} = System.cmd("git", ["-C", root, "add", "."])

    {_, 0} =
      System.cmd("git", [
        "-C",
        root,
        "-c",
        "user.email=t@t",
        "-c",
        "user.name=t",
        "commit",
        "-qm",
        "init"
      ])

    on_exit(fn -> File.rm_rf!(root) end)
    {:ok, root: root}
  end

  describe "resolve" do
    test "keeps paths under the root", %{root: root} do
      assert {:ok, _, "lib/a.ex"} = Kit.resolve(root, "lib/a.ex")
      assert {:error, :outside_root} = Kit.resolve(root, "../etc/passwd")
      assert {:error, :outside_root} = Kit.resolve(root, "lib/../../x")
    end

    test "a write never goes through a symlink", %{root: root} do
      File.ln_s!(System.tmp_dir!(), Path.join(root, "link"))
      assert {:error, :through_symlink} = Kit.resolve_for_write(root, "link/evil.txt")
    end
  end

  describe "read" do
    test "numbers lines and pages", %{root: root} do
      assert {:ok, r} = Read.read(root, "lib/a.ex", limit: 2)
      assert r.total_lines == 5
      assert r.content == "1│defmodule A do\n2│  def one, do: 1"
      assert r.next_offset == 3
      assert "sha256:" <> _ = r.digest

      assert {:ok, r2} = Read.read(root, "lib/a.ex", offset: 3)
      assert r2.start_line == 3 and r2.next_offset == nil
    end

    test "outlines a long Elixir file", %{root: root} do
      body = Enum.map_join(1..120, "\n", &"  def f#{&1}, do: #{&1}")
      File.write!(Path.join(root, "lib/long.ex"), "defmodule Long do\n#{body}\nend\n")
      assert {:ok, r} = Read.read(root, "lib/long.ex")
      assert Enum.any?(r.outline, &String.contains?(&1, "module Long"))
      assert Enum.any?(r.outline, &String.contains?(&1, "f119"))
      assert List.last(r.outline) =~ "1 more entries"
    end

    test "outlines Markdown headings" do
      assert ["L1 # T", "L3 ## S"] = Read.outline("x.md", "# T\n\n## S\n")
    end

    test "refuses outside the root and binaries", %{root: root} do
      assert {:error, :outside_root} = Read.read(root, "../x")
      File.write!(Path.join(root, "bin.dat"), <<1, 0, 2>>)
      assert {:error, :binary_file} = Read.read(root, "bin.dat")
      assert {:error, {:not_found, _}} = Read.read(root, "nope.ex")
    end
  end

  describe "grep" do
    test "finds matches grouped by file, never in ignored files", %{root: root} do
      assert {:ok, r} = Grep.grep(root, "defmodule")
      paths = Enum.map(r.files, & &1.path)
      assert "lib/a.ex" in paths and "lib/sub/b.ex" in paths
      refute "ignored/x.ex" in paths
      assert r.engine in ["ripgrep", "git-grep"]
    end

    test "narrows by path and pages", %{root: root} do
      assert {:ok, r} = Grep.grep(root, "def ", path: "lib/a.ex", limit: 1)
      assert [%{path: "lib/a.ex", matches: [%{line: 2}]}] = r.files
      assert r.next_offset == 1
      assert {:ok, r2} = Grep.grep(root, "def ", path: "lib/a.ex", offset: 1, limit: 5)
      assert [%{matches: [%{line: 4}]}] = r2.files
    end

    test "finds untracked files too", %{root: root} do
      File.write!(Path.join(root, "lib/new.ex"), "unique_token_here\n")
      assert {:ok, %{files: [%{path: "lib/new.ex"}]}} = Grep.grep(root, "unique_token_here")
    end
  end

  describe "glob" do
    test "lists by pattern, respecting .gitignore", %{root: root} do
      assert {:ok, %{files: files}} = Glob.glob(root, "**/*.ex")
      assert files == ["lib/a.ex", "lib/sub/b.ex"]
      assert {:error, :outside_root} = Glob.glob(root, "../**")
    end
  end

  describe "edit" do
    test "replaces a unique text and reports the change", %{root: root} do
      {:ok, %{digest: d}} = Read.read(root, "lib/a.ex")

      assert {:ok, r} =
               Edit.edit(root, "lib/a.ex", "def two, do: 2", "def two, do: 22",
                 expected_digest: d
               )

      assert r.replacements == 1 and r.fuzzy == false
      assert r.changed_lines == %{start_line: 4, end_line: 4}
      assert r.diff =~ "-  def two, do: 2"
      assert r.diff =~ "+  def two, do: 22"
      assert File.read!(Path.join(root, "lib/a.ex")) =~ "def two, do: 22"
    end

    test "refuses a stale digest and leaves the file", %{root: root} do
      before = File.read!(Path.join(root, "lib/a.ex"))

      assert {:error, {:stale_file, _}} =
               Edit.edit(root, "lib/a.ex", "1", "9", expected_digest: "sha256:00")

      assert File.read!(Path.join(root, "lib/a.ex")) == before
    end

    test "refuses an ambiguous text unless replace_all", %{root: root} do
      assert {:error, {:ambiguous, 2, [2, 4]}} = Edit.edit(root, "lib/a.ex", "  def ", "  defp ")

      assert {:ok, %{replacements: 2}} =
               Edit.edit(root, "lib/a.ex", "  def ", "  defp ", replace_all: true)
    end

    test "falls back to an indentation-insensitive match", %{root: root} do
      assert {:ok, r} =
               Edit.edit(
                 root,
                 "lib/a.ex",
                 "def one, do: 1\n\ndef two, do: 2",
                 "  def one, do: :one"
               )

      assert r.fuzzy

      assert File.read!(Path.join(root, "lib/a.ex")) ==
               "defmodule A do\n  def one, do: :one\nend\n"
    end

    test "no match explains itself", %{root: root} do
      assert {:error, {:no_match, _}} = Edit.edit(root, "lib/a.ex", "nothing like this", "x")
    end

    test "write creates, and overwrites only with the digest", %{root: root} do
      assert {:ok, %{created: true}} = Edit.write(root, "new/dir/c.ex", "defmodule C do\nend\n")
      assert {:error, {:exists_read_first, _}} = Edit.write(root, "lib/a.ex", "x")
      {:ok, %{digest: d}} = Read.read(root, "lib/a.ex")
      assert {:ok, %{created: false}} = Edit.write(root, "lib/a.ex", "x\n", expected_digest: d)
      assert File.read!(Path.join(root, "lib/a.ex")) == "x\n"
    end

    test "unified diff hunks" do
      diff = Edit.unified_diff("f", ~w(a b c d e f g h i j), ~w(a b c d X f g h i j))
      assert diff =~ "@@ -2,7 +2,7 @@"
      assert diff =~ "-e\n+X"
    end
  end

  describe "shell" do
    test "runs an allowed command", %{root: root} do
      assert {:ok, %{exit_status: 0, output: out}} = Shell.run(root, "git status --short")
      assert is_binary(out)
      assert {:ok, %{exit_status: 0, output: "lib/a.ex"}} = Shell.run(root, "ls lib/a.ex")
    end

    test "keeps a persistent cwd inside the root", %{root: root} do
      assert {:ok, %{cwd: "lib"}} = Shell.run(root, "cd lib")
      assert {:ok, %{output: "a.ex\nsub", cwd: "lib"}} = Shell.run(root, "ls")
      assert {:error, {:outside_root, _}} = Shell.run(root, "cd ../..")
      assert {:ok, %{cwd: "."}} = Shell.run(root, "cd")
    end

    test "refuses shell syntax and commands off the list", %{root: root} do
      assert {:error, {:shell_syntax, _}} = Shell.run(root, "ls | wc -l")
      assert {:error, {:shell_syntax, _}} = Shell.run(root, "ls; rm -rf /")
      assert {:error, {:shell_syntax, _}} = Shell.run(root, "cat $(echo x)")
      assert {:error, {:not_allowed, _}} = Shell.run(root, "rm -rf lib")
      assert {:error, {:not_allowed, _}} = Shell.run(root, "mix run -e 'IO.puts 1'")
      assert {:error, {:not_allowed, _}} = Shell.run(root, "git push origin main")
      assert {:error, {:not_allowed, _}} = Shell.run(root, "git branch -D main")
      assert {:error, {:not_allowed, _}} = Shell.run(root, "find . -delete")
      assert {:ok, _} = Shell.run(root, "grep -rn 'def |x' lib")
    end

    test "caps long output and keeps it as an artifact", %{root: root} do
      File.write!(Path.join(root, "big.txt"), Enum.map_join(1..500, "\n", &"line #{&1}"))
      assert {:ok, r} = Shell.run(root, "cat big.txt")
      assert r.truncated and r.total_lines == 500
      assert r.output =~ "line 1\n"
      assert r.output =~ "line 500"
      assert r.output =~ "lines elided"
      assert {:ok, %{total_lines: 500}} = Read.read(root, r.art)
      {status, 0} = System.cmd("git", ["-C", root, "status", "--porcelain"])
      refute status =~ ".harness"
    end
  end

  describe "diagnostics" do
    test "parses warnings and errors with locations" do
      out = """
          warning: variable "x" is unused (if the variable is not meant to be used, prefix it with an underscore)
          │
        3 │     x = 1
          │     ~
          │
          └─ lib/a.ex:3:5: A.one/0

      warning: AshDecisions.Foo.bar/1 is undefined (module AshDecisions.Foo is not available)
      └─ deps/ash_agent_tools/lib/x.ex:9:3

      error: undefined function nope/0 (expected A to define such a function)
      └─ lib/b.ex:7:5: B.two/0

      ** (CompileError) lib/c.ex:2: cannot compile module C
      ** (CompileError) lib/d.ex: cannot compile module D (errors have been logged)
      """

      ds = Diagnostics.parse(out, "harness")
      assert %{severity: "warning", file: "harness/lib/a.ex", line: 3} = Enum.at(ds, 0)
      assert %{file: "harness/deps/ash_agent_tools/lib/x.ex"} = Enum.at(ds, 1)
      assert %{severity: "error", file: "harness/lib/b.ex", line: 7} = Enum.at(ds, 2)

      assert %{
               severity: "error",
               file: "harness/lib/c.ex",
               line: 2,
               message: "CompileError: cannot compile module C"
             } = Enum.at(ds, 3)

      assert %{severity: "error", file: "harness/lib/d.ex", line: nil} = Enum.at(ds, 4)
    end
  end
end
