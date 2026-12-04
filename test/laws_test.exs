# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.LawsTest do
  use ExUnit.Case, async: true

  doctest AshAgentTools.Laws

  alias AshAgentTools.Laws

  @categories ~w(live_view ecto oban security otp elixir verification style)a

  describe "laws/0 — the registry" do
    test "codifies all 26 iron laws with unique zero-padded ids" do
      laws = Laws.laws()

      assert length(laws) == 26
      assert Enum.map(laws, & &1.id) == Enum.uniq(Enum.map(laws, & &1.id))
      assert Enum.all?(laws, &(&1.id =~ ~r/^\d{2}$/))
    end

    test "categories mirror the canonical grouping (6/6/3/3/2/4/1/1)" do
      counts = Enum.frequencies_by(Laws.laws(), & &1.category)

      assert counts == %{
               live_view: 6,
               ecto: 6,
               oban: 3,
               security: 3,
               otp: 2,
               elixir: 4,
               verification: 1,
               style: 1
             }
    end

    test "every law is documented and categorized" do
      for law <- Laws.laws() do
        assert law.category in @categories
        assert is_binary(law.title) and law.title != ""
        assert is_binary(law.summary) and law.summary != ""
        assert is_list(law.detectors)
      end
    end

    test "detector shapes are internally consistent" do
      for law <- Laws.laws(),
          det <- law.detectors do
        assert det.tier in Laws.tiers()
        assert is_binary(det.hint) and det.hint != ""

        case det.kind do
          :line -> assert is_struct(det.pattern, Regex)
          :mount -> assert is_struct(det.pattern, Regex)
          :window -> assert is_struct(det.pattern, Regex) and is_integer(det.window)
          :file -> assert is_list(det.all) and is_list(det.none)
          :ast -> assert is_function(det.check, 2)
          :span -> assert is_function(det.scan, 1)
        end
      end
    end
  end

  describe "judge/2 — line detectors" do
    test "flags String.to_atom as a definite security violation with line and hint" do
      source = """
      defmodule Bad do
        def build(input) do
          String.to_atom(input)
        end
      end
      """

      report = Laws.judge(source)
      assert [violation] = Enum.filter(report.violations, &(&1.law == "10"))
      assert %{tier: :definite, line: 3, category: :security} = violation
      assert violation.text == "String.to_atom(input)"
      assert violation.hint =~ "to_existing_atom"
    end

    test "flags :erlang.binary_to_atom as definite #10" do
      report = Laws.judge(":erlang.binary_to_atom(input, :utf8)")
      assert Enum.any?(report.violations, &(&1.law == "10" and &1.tier == :definite))
    end

    test "judge/2 — line detectors flags List.to_atom as a definite #10" do
      source = """
      defmodule Bad do
        def build(chars) do
          List.to_atom(chars)
        end
      end
      """

      report = Laws.judge(source)
      assert [violation] = Enum.filter(report.violations, &(&1.law == "10"))
      assert %{tier: :definite, category: :security, line: 3} = violation
      assert violation.hint =~ "List.to_existing_atom"
    end

    test "judge/2 — line detectors flags :erlang.list_to_atom as a definite #10" do
      report = Laws.judge(":erlang.list_to_atom(chars)")
      assert [violation] = Enum.filter(report.violations, &(&1.law == "10"))
      assert violation.tier == :definite
      assert violation.category == :security
      assert violation.hint =~ "list_to_existing_atom"
    end

    test "raw(literal) is clean; raw(variable) is a definite #12" do
      literal = Laws.judge(~s|raw("<p>static</p>")|)
      refute Enum.any?(literal.violations, &(&1.law == "12"))

      dynamic = Laws.judge("raw(@comment.body)")
      assert [violation] = Enum.filter(dynamic.violations, &(&1.law == "12"))
      assert violation.tier == :definite
    end

    test "money-named float fields are a definite #04" do
      attribute = Laws.judge("attribute :price, :float")
      assert Enum.any?(attribute.violations, &(&1.law == "04" and &1.tier == :definite))

      migration = Laws.judge("add :total_amount, :float, null: false")
      assert Enum.any?(migration.violations, &(&1.law == "04" and &1.tier == :definite))
    end

    test "non-money floats are clean" do
      report = Laws.judge("attribute :ratio, :float")
      assert report.violations == []
    end

    test "unpinned fragment interpolation is a definite #05" do
      report = Laws.judge(~S|where: fragment("? = ?::text", p.name, ^"#{name}")|)

      assert Enum.any?(report.violations, &(&1.law == "05" and &1.tier == :definite))
    end

    test "a join: continued by on: on the next line is clean (#15)" do
      clean = """
      from u in User,
        join: p in Post,
        on: p.author_id == u.id,
        select: u.name
      """

      assert Laws.judge(clean).violations == []

      cross = """
      from u in User,
        join: p in ^subquery,
        select: u.name
      """

      assert Enum.any?(Laws.judge(cross).violations, &(&1.law == "15" and &1.tier == :likely))
    end

    test "cast_assoc is a review-tier #17 hit" do
      report = Laws.judge("cast_assoc(:comments, with: &Changesets.comment/2)", min_tier: :review)
      assert [violation] = Enum.filter(report.violations, &(&1.law == "17"))
      assert violation.tier == :review
    end

    test "Task.start outside supervision is a likely #14; spawn is review #13" do
      report = Laws.judge("Task.start(fn -> :ok end)")
      assert Enum.any?(report.violations, &(&1.law == "14" and &1.tier == :likely))

      report = Laws.judge("spawn(fn -> :ok end)", min_tier: :review)
      assert Enum.any?(report.violations, &(&1.law == "13" and &1.tier == :review))
    end

    test "assign_new is a likely #21 hit" do
      report = Laws.judge("assign_new(socket, :posts, fn -> [] end)")
      assert Enum.any?(report.violations, &(&1.law == "21" and &1.tier == :likely))
    end
  end

  describe "judge/2 — #10 atoms built by interpolation" do
    defp law_10(source, opts \\ []) do
      source
      |> Laws.judge(Keyword.merge([laws: ["10"], min_tier: :review], opts))
      |> Map.fetch!(:violations)
    end

    test "an interpolated quoted atom is a definite #10" do
      for source <- [
            ~S|key = :"#{x}"|,
            ~S|key = :"prefix_#{x}"|,
            ~S|key = :"#{x}_suffix"|,
            ~S|key = :'#{x}'|,
            ~S|key = :'prefix_#{x}'|,
            ~S|apply(mod, :"handle_#{event}", [])|,
            ~S|Module.concat([:"Elixir.#{name}"])|
          ] do
        assert [violation] = law_10(source), "expected a #10 hit in #{source}"
        assert %{tier: :definite, category: :security, line: 1} = violation
        assert violation.hint =~ "String.to_existing_atom/1"
        assert violation.hint =~ "allow-list"
        assert violation.hint =~ "string"
      end
    end

    test "an interpolated quoted key in a keyword list or map is a likely #10" do
      for source <- [
            ~S|opts = ["#{x}": 1]|,
            ~S|opts = ["prefix_#{x}": 1, other: 2]|,
            ~S|map = %{"#{x}": 1}|,
            ~S|call(a, "#{x}": 1)|,
            ~S|  "#{x}": value,|
          ] do
        assert [violation] = law_10(source), "expected a #10 hit in #{source}"
        assert %{tier: :likely, category: :security} = violation
        assert violation.hint =~ "String.to_existing_atom/1"
      end
    end

    test "quoted atoms without interpolation are clean" do
      for source <- [
            ~S|key = :"foo-bar"|,
            ~S|mod = :"Elixir.Foo"|,
            ~S|key = :'foo bar'|,
            ~S|opts = ["foo-bar": 1]|,
            ~S|key = :"\#{not_interpolated}"|,
            ~S|x = :"a" <> "#{b}"|
          ] do
        assert law_10(source) == [], "expected no #10 hit in #{source}"
      end
    end

    test "interpolation in an ordinary string or sigil is clean" do
      for source <- [
            ~S|s = "#{x}"|,
            ~S|s = "prefix_#{x}"|,
            ~S|s = "#{a}: #{b}"|,
            ~S|IO.puts("#{k}: #{v}")|,
            ~S|s = "key:" <> "#{x}"|,
            ~S|s = "#{a}" <> ": " <> b|,
            ~S|s = ~s(#{x})|,
            ~S|s = ~s(prefix: #{x})|,
            ~S|s = ~S(#{x})|,
            ~S|s = "say :\"#{x}\""|,
            ~S|label = "count: #{n}"|,
            ~S|opts = [key: "#{x}"]|,
            ~S|m = %{"#{x}" => 1}|,
            ~S|body = ~s({"dsn":"#{dsn}"})|,
            ~S|assert out =~ ~s("ref":"#{ref}")|,
            ~S|msg = "The request #{status}#{if code, do: ": " <> code, else: ""}."|,
            ~S|where = " at #{name}#{if error, do: ": " <> error}"|
          ] do
        assert law_10(source) == [], "expected no #10 hit in #{source}"
      end
    end

    test "is judged on the added lines of a diff, at the diff's line number" do
      diff = ~S"""
      diff --git a/lib/x.ex b/lib/x.ex
      --- a/lib/x.ex
      +++ b/lib/x.ex
      @@ -1,3 +1,4 @@
      -old = :"#{removed}"
       ctx = :"#{context}"
      +new = :"handle_#{event}"
      +opts = ["#{key}": 1]
      +clean = "#{x}"
      """

      assert [
               %{line: 7, tier: :definite, file: "lib/x.ex"},
               %{line: 8, tier: :likely, file: "lib/x.ex"}
             ] = law_10(diff, diff?: true)
    end

    test "a comment that mentions the form is blanked by ignore_comments" do
      source = ~S"""
      # never write :"#{x}" here
      def f(x), do: :"#{x}"
      def g(x), do: :'#{x}' # nor ["#{x}": 1]
      """

      assert Enum.map(law_10(source), & &1.line) == [1, 2, 3, 3]
      assert Enum.map(law_10(source, ignore_comments: true), & &1.line) == [2, 3]
    end

    test "mix ash_agent.laws --diff --ignore-comments judges only added code" do
      diff = ~S"""
      diff --git a/lib/x.ex b/lib/x.ex
      --- a/lib/x.ex
      +++ b/lib/x.ex
      @@ -1,1 +1,3 @@
      +# a note about :"#{x}"
      +key = :"#{x}" # and ["#{y}": 1]
      +clean = "#{x}"
      """

      path = Path.join(System.tmp_dir!(), "law10-#{System.unique_integer([:positive])}.diff")
      File.write!(path, diff)
      on_exit(fn -> File.rm(path) end)

      run = fn args ->
        ExUnit.CaptureIO.capture_io(fn ->
          Mix.Tasks.AshAgent.Laws.run([path, "--law", "10" | args])
        end)
        |> Jason.decode!()
        |> Map.fetch!("violations")
        |> Enum.map(&{&1["line"], &1["tier"]})
      end

      assert run.(["--diff"]) == [{5, "definite"}, {6, "definite"}, {6, "likely"}]
      assert run.(["--diff", "--ignore-comments"]) == [{6, "definite"}]
    end
  end

  describe "judge/2 — #10 interpolated ~w(...)a sigils" do
    defp sigil_10(source, opts \\ []) do
      Laws.judge(source, Keyword.merge([laws: ["10"], min_tier: :review], opts))
    end

    test "an interpolated ~w sigil with the a modifier is a definite #10, for every delimiter" do
      sources = [
        ~S"names = ~w(a #{x} b)a",
        ~S"names = ~w[a #{x} b]a",
        ~S"names = ~w{a #{x} b}a",
        ~S"names = ~w<a #{x} b>a",
        ~S"names = ~w|a #{x} b|a",
        ~S"names = ~w/a #{x} b/a",
        ~S|names = ~w"a #{x} b"a|,
        ~S|names = ~w'a #{x} b'a|,
        ~S"names = ~w(#{prefix}_one #{prefix}_two)a",
        ~S"names = ~w(a #{f(x)} b)a",
        ~S"names = ~w{#{%{k: x}.k}}a",
        ~S|names = ~w[#{Map.get(m, "]")}]a|,
        ~S"names = ~w(a\) #{x})a",
        ~S"fun(~w(#{x})a, other)"
      ]

      for source <- sources do
        assert [violation] = sigil_10(source).violations, "expected a #10 hit in #{source}"
        assert %{tier: :definite, category: :security, line: 1} = violation
        assert violation.hint =~ "~w(...)a"
        assert violation.hint =~ "String.to_existing_atom/1"
      end
    end

    test "a multi-line or heredoc sigil is reported on the line it opens on" do
      paren = ~S"""
      x = 1
      names = ~w(
        alpha
        #{prefix}_beta
      )a
      """

      dq_heredoc = ~S'''
      names = ~w"""
      alpha
      #{prefix}_beta
      """a
      '''

      sq_heredoc = ~S"""
      x = 1
      names = ~w'''
        #{prefix}_beta
        '''a
      """

      assert [%{line: 2, text: "names = ~w("}] = sigil_10(paren).violations
      assert [%{line: 1}] = sigil_10(dq_heredoc).violations
      assert [%{line: 2}] = sigil_10(sq_heredoc).violations
    end

    test "~W, a ~w sigil without interpolation, and other modifiers are clean" do
      sources = [
        ~S"names = ~W(a #{x} b)a",
        ~S"names = ~w(foo bar)a",
        ~S"names = ~w(a #{x} b)",
        ~S"names = ~w(a #{x} b)s",
        ~S"names = ~w(a #{x} b)c",
        ~S"names = ~w(a \#{x} b)a",
        ~S|names = ~w(foo bar)a ++ ["#{x}"]|,
        ~S"s = ~s(#{x})",
        ~S"names = ~w(#{x})abc"
      ]

      for source <- sources do
        assert sigil_10(source).violations == [], "expected no #10 hit in #{source}"
      end

      multi = ~S"""
      names = ~w(
        alpha
        beta
      )a
      other = ~w(#{x})
      """

      assert sigil_10(multi).violations == []
    end

    test "a marked compile-time sigil is not a hit, and is listed under marked" do
      source = ~S"""
      # law-10: compile-time — the prefix is a module attribute
      @names ~w(#{@prefix}_one #{@prefix}_two)a

      @more ~w(#{@prefix}_three)a # law-10: compile-time — the prefix is a module attribute
      """

      report = sigil_10(source)
      assert report.violations == []

      assert [
               %{line: 2, tier: :definite, reason: "the prefix is a module attribute"},
               %{line: 4, tier: :definite}
             ] = report.marked

      short = ~S"""
      # law-10: compile-time — fixed
      @names ~w(#{@prefix}_one)a
      """

      assert [%{line: 2, hint: hint}] = sigil_10(short).violations
      assert hint =~ "reason"
    end

    test "files under a test/ path are exempt" do
      source = ~S"names = ~w(#{x})a"

      assert sigil_10(source, file: "test/x_test.exs").violations == []
      assert sigil_10(source, file: "apps/a/test/support/x.ex").violations == []
      assert [%{file: "lib/x.ex"}] = sigil_10(source, file: "lib/x.ex").violations
    end

    test "in diff mode a sigil is judged on the hunk's new side when one of its lines was added" do
      diff = ~S"""
      diff --git a/lib/x.ex b/lib/x.ex
      --- a/lib/x.ex
      +++ b/lib/x.ex
      @@ -1,6 +1,8 @@
      -old = ~w(#{removed})a
       names = ~w(
         alpha
      +  #{prefix}_beta
       )a
       same = ~w(#{unchanged})a
      +added = ~w[#{x}]a
      +clean = ~w(#{x})
      diff --git a/test/x_test.exs b/test/x_test.exs
      --- a/test/x_test.exs
      +++ b/test/x_test.exs
      @@ -1,1 +1,1 @@
      +names = ~w(#{x})a
      """

      assert [
               %{line: 6, text: "names = ~w(", file: "lib/x.ex"},
               %{line: 11, file: "lib/x.ex"}
             ] = sigil_10(diff, diff?: true).violations
    end

    test "mix ash_agent.laws --diff reports an added sigil and honours a marker above it" do
      diff = ~S"""
      diff --git a/lib/x.ex b/lib/x.ex
      --- a/lib/x.ex
      +++ b/lib/x.ex
      @@ -1,1 +1,4 @@
      +names = ~w(#{x})a
      +# law-10: compile-time — the prefix is a module attribute
      +@names ~w(#{@prefix}_one)a
      +clean = ~W(#{x})a
      """

      path =
        Path.join(System.tmp_dir!(), "law10-sigil-#{System.unique_integer([:positive])}.diff")

      File.write!(path, diff)
      on_exit(fn -> File.rm(path) end)

      out =
        ExUnit.CaptureIO.capture_io(fn ->
          Mix.Tasks.AshAgent.Laws.run([path, "--law", "10", "--diff"])
        end)
        |> Jason.decode!()

      assert [%{"line" => 5, "tier" => "definite"}] = out["violations"]
      assert [%{"line" => 7}] = out["marked"]
    end
  end

  describe "judge/2 — #10 compile-time marker" do
    defp judge_10(source, opts \\ []) do
      Laws.judge(source, Keyword.merge([laws: ["10"], min_tier: :review], opts))
    end

    defp run_laws_task(args) do
      ExUnit.CaptureIO.capture_io(fn -> Mix.Tasks.AshAgent.Laws.run(args) end)
      |> Jason.decode!()
    end

    defp temp_file(name, content) do
      dir = Path.join(System.tmp_dir!(), "law10-#{System.unique_integer([:positive])}")
      path = Path.join(dir, name)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, content)
      on_exit(fn -> File.rm_rf(dir) end)
      path
    end

    test "a marked interpolated atom is not a hit, and is listed under marked" do
      for {source, tier, reason} <- [
            {~S|def name(q), do: :"check_#{q}" # law-10: compile-time — named after a declared question|,
             :definite, "named after a declared question"},
            {~S|@pool for i <- 0..255, do: :"slot_#{i}" # law-10: compile-time - a fixed pool of 256|,
             :definite, "a fixed pool of 256"},
            {~S|key = :'#{name}' # law-10: compile-time: the macro argument is a literal|,
             :definite, "the macro argument is a literal"},
            {~S|opts = ["#{field}": 1] # law-10: compile-time – fields come from the DSL|,
             :likely, "fields come from the DSL"}
          ] do
        report = judge_10(source)
        assert report.violations == [], "expected #{source} to be marked"
        assert report.clean?
        assert report.counts == %{definite: 0, likely: 0, review: 0}

        assert [%{law: "10", tier: ^tier, line: 1, file: nil, reason: ^reason} = marked] =
                 report.marked

        assert marked.text =~ "law-10: compile-time"
      end
    end

    test "a clean report has no marked hits" do
      assert judge_10("x = 1").marked == []
    end

    test "a marker without a reason of at least three words is a hit that asks for one" do
      for source <- [
            ~S|k = :"#{x}" # law-10: compile-time|,
            ~S|k = :"#{x}" # law-10: compile-time —|,
            ~S|k = :"#{x}" # law-10: compile-time — |,
            ~S|k = :"#{x}" # law-10: compile-time — pool|,
            ~S|k = :"#{x}" # law-10: compile-time - fixed pool|,
            ~S|k = :"#{x}" # law-10: compile-time because this is fine|,
            ~S|k = :"#{x}" # law-10 compile time — the names are declared|,
            ~S|opts = ["#{x}": 1] # law-10: compile-time —|
          ] do
        report = judge_10(source)
        assert [violation] = report.violations, "expected #{source} to stay a hit"
        assert violation.hint =~ "reason", "expected a reason hint for #{source}"
        assert violation.hint =~ "# law-10: compile-time —"
        assert report.marked == []
      end
    end

    test "a marker never excuses the String.to_atom family" do
      for call <- [
            "String.to_atom(x)",
            "List.to_atom(x)",
            ":erlang.list_to_atom(x)",
            ":erlang.binary_to_atom(x, :utf8)"
          ] do
        source = "k = #{call} # law-10: compile-time — a fixed table of names"
        report = judge_10(source)
        assert [%{tier: :definite} = violation] = report.violations, "expected a hit in #{source}"
        assert violation.hint =~ "_existing_atom"
        assert report.marked == []
      end

      mixed = ~S|{String.to_atom(a), :"#{b}"} # law-10: compile-time — b is a declared name|
      report = judge_10(mixed)
      assert [%{hint: hint}] = report.violations
      assert hint =~ "String.to_atom/1"
      assert [%{line: 1}] = report.marked
    end

    test "a marker on the comment-only line directly above suppresses the hit" do
      source = ~S"""
      # law-10: compile-time — named after a declared question
      def name(q), do: :"check_#{q}"

        # law-10: compile-time – fields come from the DSL
        opts = ["#{field}": 1]
      """

      for opts <- [[], [ignore_comments: true]] do
        report = judge_10(source, opts)
        assert report.violations == [], "expected a clean report with #{inspect(opts)}"
        assert report.counts == %{definite: 0, likely: 0, review: 0}

        assert [
                 %{line: 2, tier: :definite, reason: "named after a declared question"},
                 %{line: 5, tier: :likely, reason: "fields come from the DSL"}
               ] = report.marked
      end
    end

    test "a marker above covers only the next line, and nothing may sit between them" do
      source = ~S"""
      # law-10: compile-time — named after a declared question
      def name(q), do: :"check_#{q}"
      def other(q), do: :"other_#{q}"
      # law-10: compile-time — two lines above the hit
      # an unrelated comment
      a = :"a_#{x}"
      # law-10: compile-time — a blank line follows it

      b = :"b_#{x}"
      # law-10: compile-time — a code line follows it
      x = 1
      c = :"c_#{x}"
      d = :"d_#{x}"
      # law-10: compile-time — the marker is below the hit
      """

      for opts <- [[], [ignore_comments: true]] do
        report = judge_10(source, opts)
        assert Enum.map(report.violations, & &1.line) == [3, 6, 9, 12, 13]
        assert Enum.all?(report.violations, &(not (&1.hint =~ "reason")))
        assert [%{line: 2}] = report.marked
      end
    end

    test "a trailing marker on a code line covers that line, not the next" do
      source = ~S"""
      def name(q), do: :"check_#{q}" # law-10: compile-time — named after a declared question
      def other(q), do: :"other_#{q}"
      """

      for opts <- [[], [ignore_comments: true]] do
        report = judge_10(source, opts)
        assert [%{line: 2}] = report.violations
        assert [%{line: 1, reason: "named after a declared question"}] = report.marked
      end
    end

    test "a marker above without a reason of three words is a hit that asks for one" do
      source = ~S"""
      # law-10: compile-time — pool
      k = :"#{x}"
        # law-10: compile-time
        opts = ["#{x}": 1]
      """

      for opts <- [[], [ignore_comments: true]] do
        report = judge_10(source, opts)
        assert [%{line: 2, hint: hint2}, %{line: 4, hint: hint4}] = report.violations
        assert hint2 =~ "reason" and hint4 =~ "reason"
        assert hint2 =~ "# law-10: compile-time —"
        assert report.marked == []
      end
    end

    test "a same-line marker still holds once mix format has moved it above the code" do
      source = ~S"""
      defmodule X do
        def name(q), do: :"check_#{q}" # law-10: compile-time — named after a declared question
        @opts ["#{field}": 1] # law-10: compile-time – fields come from the DSL
        def other(q), do: :"other_#{q}"
      end
      """

      formatted = source |> Code.format_string!() |> IO.iodata_to_binary()

      # The formatter extracts every trailing comment to the line above.
      assert formatted =~
               ~r/^\s*# law-10: compile-time — named after a declared question\n\s*def name/m

      refute formatted =~ ~r/do: :"check_#\{q\}"[ \t]*#/

      for opts <- [[], [ignore_comments: true], [file: "lib/x.ex"]] do
        report = judge_10(formatted, opts)
        assert [%{text: ~S|def other(q), do: :"other_#{q}"|}] = report.violations

        assert [
                 %{reason: "named after a declared question"},
                 %{reason: "fields come from the DSL"}
               ] = report.marked
      end
    end

    test "in diff mode a marker above may be a context line or an added line" do
      diff = ~S"""
      diff --git a/lib/x.ex b/lib/x.ex
      --- a/lib/x.ex
      +++ b/lib/x.ex
      @@ -1,6 +1,12 @@
       # law-10: compile-time — the marker is context
      +key = :"#{x}"
      +# law-10: compile-time — the marker is added
      +other = :"#{y}"
       # law-10: compile-time — the old line is replaced
      -old = :"#{v}"
      +new = :"#{v}"
       # law-10: compile-time — pool
      +short = :"#{s}"
      +# law-10: compile-time — a blank line follows it
      +
      +gap = :"#{g}"
      +# law-10: compile-time — the end of a hunk
      @@ -20,1 +26,1 @@
      +first = :"#{f}"
      """

      for opts <- [[diff?: true], [diff?: true, ignore_comments: true]] do
        report = judge_10(diff, opts)

        assert [%{line: 13, hint: hint}, %{line: 16}, %{line: 19}] = report.violations
        assert hint =~ "reason"

        assert [
                 %{line: 6, file: "lib/x.ex", reason: "the marker is context"},
                 %{line: 8, reason: "the marker is added"},
                 %{line: 11, reason: "the old line is replaced"}
               ] = report.marked
      end

      path = temp_file("above.diff", diff)
      out = run_laws_task([path, "--law", "10", "--diff", "--ignore-comments"])
      assert Enum.map(out["violations"], & &1["line"]) == [13, 16, 19]
      assert Enum.map(out["marked"], & &1["line"]) == [6, 8, 11]
    end

    test "the marker is read from the raw line under ignore_comments" do
      source = ~S"""
      def name(q), do: :"check_#{q}" # law-10: compile-time — named after a declared question
      def bad(q), do: :"bad_#{q}" # law-10: compile-time
      """

      report = judge_10(source, ignore_comments: true)
      assert [%{line: 2, hint: hint}] = report.violations
      assert hint =~ "reason"
      assert [%{line: 1, reason: "named after a declared question"}] = report.marked
    end

    test "the marker works in diff mode, with and without ignore_comments" do
      diff = ~S"""
      diff --git a/lib/x.ex b/lib/x.ex
      --- a/lib/x.ex
      +++ b/lib/x.ex
      @@ -1,1 +1,3 @@
      +key = :"#{x}" # law-10: compile-time — the macro builds the name
      +bad = :"#{y}" # law-10: compile-time — x
      +other = :"#{z}"
      """

      for opts <- [[diff?: true], [diff?: true, ignore_comments: true]] do
        report = judge_10(diff, opts)
        assert [%{line: 6, hint: hint}, %{line: 7}] = report.violations
        assert hint =~ "reason"

        assert [%{line: 5, file: "lib/x.ex", reason: "the macro builds the name"}] =
                 report.marked
      end

      path = temp_file("x.diff", diff)
      out = run_laws_task([path, "--law", "10", "--diff", "--ignore-comments"])
      assert Enum.map(out["violations"], & &1["line"]) == [6, 7]
      assert [%{"line" => 5, "reason" => "the macro builds the name"}] = out["marked"]
    end

    test "files under a test/ path are exempt from the interpolated-atom detectors" do
      source = ~S"""
      key = :"#{x}"
      opts = ["#{x}": 1]
      """

      for file <- [
            "test/x_test.exs",
            "./test/x_test.exs",
            "foo/test/x_test.exs",
            "test/support/fixtures.ex",
            "apps/a/test/b/c_test.exs",
            "/abs/path/test/x_test.exs"
          ] do
        assert judge_10(source, file: file).violations == [], "expected #{file} to be exempt"
      end

      for file <- [
            "lib/x.ex",
            "lib/contest/x.ex",
            "lib/test_helpers.ex",
            "testing/x.ex",
            "lib/test.ex"
          ] do
        assert [%{tier: :definite}, %{tier: :likely}] = judge_10(source, file: file).violations,
               "expected #{file} not to be exempt"
      end
    end

    test "String.to_atom in a test file is still a hit" do
      assert [%{tier: :definite}] =
               judge_10("k = String.to_atom(x)", file: "test/x_test.exs").violations
    end

    test "in diff mode the exemption follows each hunk's +++ path" do
      diff = ~S"""
      diff --git a/test/x_test.exs b/test/x_test.exs
      --- a/test/x_test.exs
      +++ b/test/x_test.exs
      @@ -1,1 +1,2 @@
      +key = :"#{x}"
      +bad = String.to_atom(x)
      diff --git a/lib/x.ex b/lib/x.ex
      --- a/lib/x.ex
      +++ b/lib/x.ex
      @@ -1,1 +1,1 @@
      +key = :"#{x}"
      """

      assert [
               %{line: 6, file: "test/x_test.exs", hint: hint},
               %{line: 11, file: "lib/x.ex"}
             ] = judge_10(diff, diff?: true).violations

      assert hint =~ "String.to_atom/1"
    end

    test "a snippet has no path, so it is not exempt" do
      assert [%{tier: :definite}] = judge_10(~S|key = :"#{x}"|).violations

      out = run_laws_task(["--code", ~S|key = :"#{x}"|, "--law", "10"])
      assert [%{"tier" => "definite"}] = out["violations"]
    end

    test "mix ash_agent.laws exempts a test file and lists marked hits per file" do
      test_file = temp_file("test/x_test.exs", ~S|key = :"#{x}"| <> "\n")

      lib_file =
        temp_file(
          "lib/x.ex",
          ~S|key = :"#{x}" # law-10: compile-time — the macro builds the name| <> "\n"
        )

      out = run_laws_task([test_file, lib_file, "--law", "10"])
      assert out["clean?"]
      assert [test_report, lib_report] = out["sources"]
      assert test_report["violations"] == [] and test_report["marked"] == []
      assert [%{"line" => 1}] = lib_report["marked"]
    end
  end

  describe "judge/2 — mount block detectors" do
    @live_view """
    defmodule MyApp.PostLive do
      use MyAppWeb, :live_view

      def mount(_params, _session, socket) do
        posts = Repo.all(Post)
        {:ok, assign(socket, posts: posts)}
      end

      def render(assigns) do
        ~H"-posts"
      end
    end
    """

    test "Repo.all inside mount is a definite #01 at the query's line" do
      report = Laws.judge(@live_view)
      assert [violation] = Enum.filter(report.violations, &(&1.law == "01"))
      assert violation.tier == :definite
      assert violation.text == "posts = Repo.all(Post)"
    end

    test "the same query outside mount is not flagged as #01" do
      source = """
      defmodule MyApp.Posts do
        def list, do: Repo.all(Post)
      end
      """

      assert Laws.judge(source).violations == []
    end

    test "unguarded PubSub.subscribe in mount is a definite #03" do
      source = """
      def mount(_params, _session, socket) do
        Phoenix.PubSub.subscribe(MyApp.PubSub, "posts")
        {:ok, socket}
      end
      """

      assert Enum.any?(Laws.judge(source).violations, &(&1.law == "03" and &1.tier == :definite))
    end

    test "connected?-guarded subscribe in mount is clean (#03)" do
      source = """
      def mount(_params, _session, socket) do
        socket =
          if connected?(socket) do
            Phoenix.PubSub.subscribe(MyApp.PubSub, "posts")
            socket
          end

        {:ok, socket}
      end
      """

      assert Laws.judge(source).violations == []
    end

    test "starting a process in mount is a likely #13" do
      source = """
      def mount(_params, _session, socket) do
        {:ok, _} = GenServer.start_link(MyApp.Watcher, :ok)
        {:ok, socket}
      end
      """

      assert Enum.any?(Laws.judge(source).violations, &(&1.law == "13" and &1.tier == :likely))
    end
  end

  describe "judge/2 — window detectors" do
    test "Oban.Worker without unique is a likely #07" do
      source = """
      defmodule MyApp.Workers.Sync do
        use Oban.Worker,
          queue: :sync,
          max_attempts: 5

        @impl true
        def perform(%Oban.Job{}), do: :ok
      end
      """

      assert [violation] = Enum.filter(Laws.judge(source).violations, &(&1.law == "07"))
      assert violation.tier == :likely
    end

    test "Oban.Worker with unique is clean (#07)" do
      source = """
      defmodule MyApp.Workers.Sync do
        use Oban.Worker,
          queue: :sync,
          unique: [period: 300]

        @impl true
        def perform(%Oban.Job{}), do: :ok
      end
      """

      assert Laws.judge(source).violations == []
    end

    test "unique: on the same line as use Oban.Worker is clean (#07)" do
      source = """
      defmodule MyApp.Workers.Drain do
        use Oban.Worker, queue: :ledger, max_attempts: 10, unique: [period: 30]

        @impl true
        def perform(%Oban.Job{}), do: :ok
      end
      """

      assert Laws.judge(source).violations == []
    end

    test "unique: on the last line of the window is clean (#07)" do
      # `window: 12` reaches 12 lines past the anchor: 11 option lines, then
      # `unique:` as the twelfth.
      options = Enum.map_join(1..11, "\n", &"    opt_#{&1}: #{&1}")

      source = """
      defmodule MyApp.Workers.Sync do
        use Oban.Worker,
      #{options}
          unique: [period: 300]

        @impl true
        def perform(%Oban.Job{}), do: :ok
      end
      """

      assert Laws.judge(source).violations == []
    end
  end

  describe "judge/2 — file detectors" do
    test "handle_event with no Ash.can? in the file is a likely #11" do
      source = """
      defmodule MyApp.AdminLive do
        def handle_event("delete", %{"id" => id}, socket) do
          {:noreply, socket}
        end
      end
      """

      assert [violation] = Enum.filter(Laws.judge(source).violations, &(&1.law == "11"))
      assert violation.tier == :likely
    end

    test "an Ash.can? anywhere in the file cleans #11" do
      source = """
      defmodule MyApp.AdminLive do
        def handle_event("delete", %{"id" => id}, socket) do
          if Ash.can?({Post, :destroy}, socket.assigns.current_scope) do
            :ok
          end

          {:noreply, socket}
        end
      end
      """

      assert Laws.judge(source).violations == []
    end

    test "an AshA2ui.LiveRenderer with an actor_fn cleans #11" do
      source = """
      defmodule MyApp.OrdersLive do
        use AshA2ui.LiveRenderer,
          ui: MyApp.OrdersUI,
          deep_link: true,
          actor_fn: &__MODULE__.actor/1,
          tenant_fn: &__MODULE__.tenant/1

        def handle_event("a2ui:message", message, socket) do
          super("a2ui:message", message, socket)
        end
      end
      """

      assert Laws.judge(source).violations == []
    end

    test "an AshA2ui.LiveRenderer with no actor_fn is still a likely #11" do
      source = """
      defmodule MyApp.OrdersLive do
        use AshA2ui.LiveRenderer, ui: MyApp.OrdersUI

        def handle_event("a2ui:message", message, socket) do
          super("a2ui:message", message, socket)
        end
      end
      """

      assert [violation] = Enum.filter(Laws.judge(source).violations, &(&1.law == "11"))
      assert violation.tier == :likely
    end

    test "File.read! without @external_resource is a review #16" do
      source = "def terms, do: File.read!(\"priv/terms.md\")"
      report = Laws.judge(source, min_tier: :review)

      assert [violation] = Enum.filter(report.violations, &(&1.law == "16"))
      assert violation.tier == :review
    end

    test "hidden inputs alongside inputs_for keep #19 clean" do
      clean = """
      <.inputs_for :let={f} field={@form[:meta]}>
        <.input type="hidden" field={f[:id]} />
        <.input field={f[:note]} />
      </.inputs_for>
      """

      assert Laws.judge(clean, min_tier: :review).violations == []

      naked = """
      <.inputs_for :let={f} field={@form[:meta]}>
        <.input field={f[:note]} />
      </.inputs_for>
      """

      assert Enum.any?(
               Laws.judge(naked, min_tier: :review).violations,
               &(&1.law == "19" and &1.tier == :review)
             )
    end
  end

  describe "judge/2 — filtering and report shape" do
    @review_only "cast_assoc(:comments)"
    @mixed """
    cast_assoc(:comments)
    x = String.to_atom(input)
    """

    test "default min_tier (:likely) hides review hits but counts them" do
      report = Laws.judge(@review_only)

      assert report.violations == []
      assert report.clean? == true
      assert report.counts == %{definite: 0, likely: 0, review: 1}
    end

    test "min_tier: :review surfaces everything" do
      report = Laws.judge(@review_only, min_tier: :review)
      assert length(report.violations) == 1
      assert report.clean? == false
    end

    test "min_tier: :definite leaves only definite hits" do
      report = Laws.judge(@mixed, min_tier: :definite)
      assert Enum.map(report.violations, & &1.law) == ["10"]

      # counts still cover every tier regardless of the floor
      assert report.counts == %{definite: 1, likely: 0, review: 1}
    end

    test "laws: restricts the judgement; unknown ids raise with the valid ids" do
      report = Laws.judge(@mixed, laws: ["10"])
      assert Enum.map(report.violations, & &1.law) == ["10"]
      assert report.laws_checked == 1

      assert_raise ArgumentError, ~r/unknown law id\(s\)/, fn ->
        Laws.judge("x", laws: ["99"])
      end
    end

    test "clean source reports clean? with zero counts" do
      report = Laws.judge("def ok, do: :ok", min_tier: :review)

      assert %{violations: [], counts: %{definite: 0, likely: 0, review: 0}, clean?: true} =
               report
    end

    test "the report is JSON-encodable" do
      report = Laws.judge(@mixed, file: "lib/bad.ex", min_tier: :review)

      json = Jason.encode!(report)
      decoded = Jason.decode!(json)

      assert decoded["source"] == "lib/bad.ex"
      # sorted by line: cast_assoc (line 1), String.to_atom (line 2)
      assert Enum.map(decoded["violations"], & &1["law"]) == ["17", "10"]
      assert decoded["counts"] == %{"definite" => 1, "likely" => 0, "review" => 1}
    end

    test "violations are sorted by line" do
      source = """
      defmodule M do
        def a, do: String.to_atom(x)
        def b, do: String.to_atom(y)
      end
      """

      lines = Laws.judge(source).violations |> Enum.map(& &1.line)
      assert lines == Enum.sort(lines)
    end

    test "laws_without_detectors lists the selected behavior-only laws" do
      all = Laws.judge("x").laws_without_detectors
      assert %{} = Map.new(all, &{&1.id, &1.name})
      assert {"22", "verify-before-claiming-done"} in Enum.map(all, &{&1.id, &1.name})

      # a restricted selection only lists its own gaps
      restricted = Laws.judge("x", laws: ["10"]).laws_without_detectors
      assert restricted == []
    end
  end

  describe "judge/2 — diff mode" do
    @diff """
    diff --git a/lib/ok.ex b/lib/ok.ex
    --- a/lib/ok.ex
    +++ b/lib/ok.ex
    @@ -1,3 +1,3 @@
    -old = String.to_atom(input)
    +new = String.upcase(input)
    context = Repo.all(Post)
    """
    @bad_diff """
    diff --git a/lib/bad.ex b/lib/bad.ex
    --- a/lib/bad.ex
    +++ b/lib/bad.ex
    @@ -1,2 +1,3 @@
    +x = String.to_atom(input)
     y = Repo.all(Post)
    """

    test "only added lines are judged; removed and context lines are ignored" do
      report = Laws.judge(@diff, diff?: true)
      assert report.violations == []
    end

    test "added violations are reported at their diff line number" do
      report = Laws.judge(@bad_diff, diff?: true)
      assert [violation] = report.violations
      assert violation.law == "10"
      assert violation.line == 5
    end

    test "whole-file detectors are skipped in diff mode" do
      # the +hunk alone would trigger #10 but never the file-level #01;
      # and a diff full of +context lines must not run file detectors
      source = """
      +++ b/lib/x.ex
      +def handle_event("delete", _, socket), do: :ok
      """

      report = Laws.judge(source, diff?: true)
      assert report.violations == []
    end
  end
end
