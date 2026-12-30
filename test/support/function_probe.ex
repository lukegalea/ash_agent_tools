# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Test.FunctionProbe do
  @moduledoc """
  Plain functions for the function selector: public, private, several clauses,
  defaults, `?` and `!`, a symbolic operator, a quoted name and both macro kinds.
  """

  # Defined first: a private macro must precede its use.
  defmacrop twice(x), do: quote(do: unquote(x) * 2)

  def register(name, role), do: {:ok, normalize(name), role}

  def many(0), do: :zero
  def many(n) when n > 0, do: :positive
  def many(_n), do: :negative

  def with_defaults(a, b \\ 1, c \\ 2), do: private_defaults(a + b + c)

  def overloaded(a), do: a
  def overloaded(a, b), do: {a, b}

  def ready?, do: true
  def run!(x), do: twice(x)

  def été(x), do: x

  def a <~> b, do: {a, b}
  def unquote(:"odd name")(), do: :odd

  defmacro shout(x), do: x

  defp normalize(name) when is_atom(name), do: Atom.to_string(name)
  defp normalize(name), do: name

  defp private_defaults(a, b \\ 3), do: a + b
end
