# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.FunctionSelector do
  @moduledoc """
  The `ash:v0` id of a plain function, public or private:

      ash:v0:<Module>#function:<name>/<arity>

  The other `ash:v0` ids name DSL declarations (`AshAgentTools.SemanticManifest`)
  and their path starts with the name of a DSL section, an identifier. The `:`
  in `function:` keeps this form apart from all of them, from a section named
  `function` or `functions` too. The semantic manifest lists no functions.

    * **Module** is the full name, without `Elixir.`. A suffix does not match.
    * **Name** is an identifier, with its `?` or `!`. A symbolic operator
      (`<~>`) or a quoted name (`:"odd name"`) has no selector and is refused.
    * **Arity** is the arity the function is defined with. All clauses of a
      name and arity are one symbol. `def f(a, b \\\\ 1)` is `f/2`; `f/1`, which
      the default makes, resolves to `f/2`.
    * Public or private is not part of the text, so making a function private
      does not rename it. `resolve/1` reports it.
    * Macros have no selector: `resolve/1` refuses them.

  Refusals are `{:error, %{error: code, message: message}}`. A miss is never
  answered with a near match, and no text given here is made into an atom.
  """

  alias AshAgentTools.Source

  @prefix "ash:v0:"
  @marker "#function:"

  @module_name ~r/\A(?!Elixir\.)[A-Z][A-Za-z0-9_]*(\.[A-Z][A-Za-z0-9_]*)*\z/
  # `Elixir.<Module>.beam` must be a file name, and an atom has 255 characters.
  @max_module_name 243
  @max_function_name 255
  # An Elixir identifier: starts with a lowercase or caseless letter or `_`.
  @function_name ~r/\A[\p{Ll}\p{Lm}\p{Lo}\p{Nl}_][\p{L}\p{Nl}\p{Mn}\p{Mc}\p{Nd}\p{Pc}]*[?!]?\z/u
  @function ~r|\A(?<name>[^/]+)/(?<arity>0\|[1-9][0-9]{0,2})\z|u

  @type refusal :: %{error: String.t(), message: String.t()}
  @type parsed :: %{module: String.t(), name: String.t(), arity: arity()}
  @type report :: %{
          selector: String.t(),
          module: String.t(),
          name: String.t(),
          arity: arity(),
          visibility: :public | :private,
          source: Source.location() | nil
        }

  @doc """
  The selector of a function, from what an edit of it knows: the module, the
  name and the defined arity, as atoms or strings.

  It only writes the text. The function need not exist or be loaded, so a caller
  that passes an arity a default makes gets the text for that arity.

  Refuses with `invalid_module`, `invalid_function_name` or `invalid_arity`.

  ## Examples

      iex> AshAgentTools.FunctionSelector.new(MyApp.Accounts, :register, 2)
      {:ok, "ash:v0:MyApp.Accounts#function:register/2"}

      iex> {:error, refusal} = AshAgentTools.FunctionSelector.new("MyApp.Accounts", "<~>", 2)
      iex> refusal.error
      "invalid_function_name"

  """
  @spec new(module() | String.t(), atom() | String.t(), arity()) ::
          {:ok, String.t()} | {:error, refusal()}
  def new(module, name, arity) do
    with {:ok, module} <- module_name(module),
         {:ok, name} <- function_name(name),
         {:ok, arity} <- arity(arity) do
      {:ok, "#{@prefix}#{module}#{@marker}#{name}/#{arity}"}
    end
  end

  @doc """
  Reads a function selector into its module, name (both strings) and arity.
  `new/3` of the three is the same text.

  Refuses with `not_a_function_selector` (another `ash:v0` id, or no id),
  `malformed_function_selector`, or a code of `new/3`.

  ## Examples

      iex> AshAgentTools.FunctionSelector.parse("ash:v0:MyApp.Accounts#function:register/2")
      {:ok, %{module: "MyApp.Accounts", name: "register", arity: 2}}

      iex> {:error, refusal} = AshAgentTools.FunctionSelector.parse("ash:v0:MyApp.User#actions/read")
      iex> refusal.error
      "not_a_function_selector"

  """
  @spec parse(term()) :: {:ok, parsed()} | {:error, refusal()}
  def parse(@prefix <> rest = selector) do
    with [module, function] <- String.split(rest, @marker, parts: 2),
         {:ok, name, arity} <- split_function(function, selector),
         {:ok, module} <- module_name(module),
         {:ok, name} <- function_name(name),
         {:ok, arity} <- arity(arity) do
      {:ok, %{module: module, name: name, arity: arity}}
    else
      {:error, refusal} -> {:error, refusal}
      [_no_marker] -> not_a_function_selector(selector)
    end
  end

  def parse(other), do: not_a_function_selector(other)

  @doc """
  The function a selector names, read from the debug info of its module's
  compiled file. That lists private functions, which `Code.fetch_docs/1` and
  `__info__/1` do not. The module is not loaded for it.

  Returns `{:ok, report}`: the `selector` with the defined arity, `module`,
  `name`, `arity`, `visibility` (`:public` or `:private`) and `source`, the file
  and line of its first clause when it was compiled. The source file is not read:
  a function whose file is gone or has changed still resolves, to where it was. A
  function a macro wrote (`use GenServer`) has the place that called the macro.

  Refuses, besides the codes of `parse/1`, with:

    * `unknown_module` — no such module is loaded or on the code path
    * `unknown_function` — the module defines no function of that name and arity
    * `macro` — it defines a macro of that name and arity
    * `no_debug_info` — the module exists but its definitions cannot be read: a
      stripped release, a build with debug info off, or a module compiled in
      memory. Nothing is known about the function then, not that it is missing.
  """
  @spec resolve(term()) :: {:ok, report()} | {:error, refusal()}
  def resolve(selector) do
    with {:ok, parsed} <- parse(selector),
         {:ok, beam} <- compiled_file(parsed.module),
         {:ok, compiled} <- debug_info(beam, parsed.module),
         {:ok, definition} <- definition(compiled.definitions, parsed) do
      report(definition, parsed, compiled)
    end
  end

  # -- the text ----------------------------------------------------------------

  defp split_function(function, selector) do
    case String.valid?(function) && Regex.named_captures(@function, function) do
      %{"name" => name, "arity" => arity} ->
        {:ok, name, String.to_integer(arity)}

      _no_match ->
        refuse(
          "malformed_function_selector",
          "expected #{@prefix}<Module>#{@marker}<name>/<arity>, got: #{inspect(selector)}"
        )
    end
  end

  defp not_a_function_selector(value) do
    refuse(
      "not_a_function_selector",
      "a function selector is #{@prefix}<Module>#{@marker}<name>/<arity>, got: #{inspect(value)}"
    )
  end

  defp module_name(module) when is_atom(module) do
    case Atom.to_string(module) do
      "Elixir." <> name -> module_name(name)
      _not_an_alias -> invalid_module(module)
    end
  end

  defp module_name(module) when is_binary(module) do
    if byte_size(module) <= @max_module_name and Regex.match?(@module_name, module),
      do: {:ok, module},
      else: invalid_module(module)
  end

  defp module_name(module), do: invalid_module(module)

  defp invalid_module(module),
    do: refuse("invalid_module", "expected a full Elixir module name, got: #{inspect(module)}")

  defp function_name(name) when is_atom(name) and not is_nil(name),
    do: name |> Atom.to_string() |> function_name()

  defp function_name(name) when is_binary(name) do
    if String.valid?(name) and String.length(name) <= @max_function_name and
         Regex.match?(@function_name, name),
       do: {:ok, name},
       else: invalid_function_name(name)
  end

  defp function_name(name), do: invalid_function_name(name)

  defp invalid_function_name(name) do
    refuse(
      "invalid_function_name",
      "expected an identifier, with ? or ! at most at its end; symbolic operators and " <>
        "quoted names have no selector. Got: #{inspect(name)}"
    )
  end

  defp arity(arity) when is_integer(arity) and arity in 0..255, do: {:ok, arity}

  defp arity(arity),
    do: refuse("invalid_arity", "expected an integer from 0 to 255, got: #{inspect(arity)}")

  # -- the compiled module -----------------------------------------------------

  # The file of the module as it is loaded, so that a module compiled in memory
  # is not answered from an older file on disk. The name is compared as a string:
  # a module that is not loaded may have no atom yet.
  defp compiled_file(name) do
    case Enum.find(:code.all_loaded(), fn {module, _} ->
           Atom.to_string(module) == "Elixir." <> name
         end) do
      {_module, [_ | _] = path} -> {:ok, path}
      {_module, :cover_compiled} -> file_on_path(name)
      {_module, _in_memory} -> no_debug_info(name)
      nil -> file_on_path(name)
    end
  end

  defp file_on_path(name) do
    case :code.where_is_file(~c"Elixir.#{name}.beam") do
      :non_existing -> unknown_module(name)
      path -> {:ok, path}
    end
  end

  defp unknown_module(name),
    do: refuse("unknown_module", "no module #{name} is loaded or on the code path")

  defp debug_info(beam, name) do
    with {:ok, {module, [debug_info: {:debug_info_v1, backend, data}]}} <-
           :beam_lib.chunks(beam, [:debug_info]),
         # a file system that ignores case finds the file of another module
         {:module, true} <- {:module, Atom.to_string(module) == "Elixir." <> name},
         {:ok, %{definitions: _} = compiled} <-
           backend.debug_info(:elixir_v1, module, data, []) do
      {:ok, compiled}
    else
      {:module, false} -> unknown_module(name)
      _unreadable -> no_debug_info(name)
    end
  end

  defp no_debug_info(name) do
    refuse(
      "no_debug_info",
      "#{name} exists, but no compiled file with debug info says what it defines"
    )
  end

  # The compiler records `f/1` of `def f(a, b \\ 1)` as a definition of its own,
  # and on `f/2` how many arities below it are such defaults.
  defp definition(definitions, %{name: name, arity: arity} = parsed) do
    found =
      Enum.find(definitions, fn {{defined, defined_arity}, _kind, meta, _clauses} ->
        arity in (defined_arity - Keyword.get(meta, :defaults, 0))..defined_arity and
          Atom.to_string(defined) == name
      end)

    label = "#{parsed.module}.#{name}/#{arity}"

    case found do
      {_, kind, _, _} when kind in [:def, :defp] -> {:ok, found}
      {_, _macro, _, _} -> refuse("macro", "#{label} is a macro; macros have no selector")
      nil -> refuse("unknown_function", "no function #{label} is defined")
    end
  end

  defp report({{_name, arity}, kind, meta, _clauses}, %{module: module, name: name}, compiled) do
    with {:ok, selector} <- new(module, name, arity) do
      {:ok,
       %{
         selector: selector,
         module: module,
         name: name,
         arity: arity,
         visibility: if(kind == :def, do: :public, else: :private),
         source:
           meta |> Keyword.take([:line, :column]) |> Map.new() |> Map.put(:file, compiled.file)
       }}
    end
  end

  defp refuse(code, message), do: {:error, %{error: code, message: message}}
end
