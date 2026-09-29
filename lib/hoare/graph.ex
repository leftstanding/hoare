defmodule Hoare.Graph do
  @moduledoc """
  The graph a list of transition modules declares: states as vertices, each
  transition an edge from every state it leaves to the one it reaches.

  The list is explicit, kept wherever the record's transitions are known.
  Assert on `edges/1` so a change to the graph is a deliberate diff, or paste
  `to_mermaid/1` into the docs. `leaving/2` and `entering/2` ask a single
  state for its edges, so a test can name a sink (`leaving/2` is empty) or an
  unreachable state (`entering/2` is empty).

  `candidates/2` and `available/3` ask the same of a record rather than a
  state: what it could take now. The record must carry the preloads of every
  transition asked about.
  """

  alias Hoare.State
  alias Hoare.Store

  @type edge :: {from :: module(), via :: module(), to :: module()}

  @spec edges([module()]) :: [edge()]
  def edges(transitions) do
    for via <- transitions,
        %{from: from, to: to} = via.transition(),
        state <- from,
        do: {state, via, to}
  end

  @doc "The states the transitions name, in first-seen order."
  @spec states([module()]) :: [module()]
  def states(transitions) do
    transitions
    |> edges()
    |> Enum.flat_map(fn {from, _via, to} -> [from, to] end)
    |> Enum.uniq()
  end

  @doc "The transitions that leave `state`."
  @spec leaving([module()], module()) :: [module()]
  def leaving(transitions, state) do
    for({^state, via, _to} <- edges(transitions), do: via) |> Enum.uniq()
  end

  @doc "The transitions that reach `state`."
  @spec entering([module()], module()) :: [module()]
  def entering(transitions, state) do
    for({_from, via, ^state} <- edges(transitions), do: via) |> Enum.uniq()
  end

  @doc """
  The transitions whose `from` the record is in, by tag and properties; guards are not run.

  What to offer before the caller has what the guards read. `available/3`
  runs the whole check.
  """
  @spec candidates([module()], Store.subject()) :: [module()]
  def candidates(transitions, record),
    do: Enum.filter(transitions, &match?({:ok, _}, State.match_any(&1.transition().from, record)))

  @doc """
  The transitions the record may take now: the whole check, `from` and guards.

  `extras` answers, for each transition, the context keys its guards read
  beyond `record`, `[]` for one that reads none. A key it names that the
  context struct lacks raises; one it leaves out reaches the guards as `nil`.
  """
  @spec available([module()], Store.subject(), (module() -> keyword())) :: [module()]
  def available(transitions, record, extras),
    do: Enum.filter(transitions, &checks?(&1, record, extras.(&1)))

  @doc "A Mermaid `stateDiagram-v2`, modules labelled by their last segment."
  @spec to_mermaid([module()]) :: String.t()
  def to_mermaid(transitions) do
    transitions
    |> edges()
    |> Enum.map_join("\n", fn {from, via, to} ->
      "    #{label(from)} --> #{label(to)}: #{label(via)}"
    end)
    |> then(&"stateDiagram-v2\n#{&1}\n")
  end

  defp checks?(via, record, extras),
    do: match?({:ok, _}, via.check(struct!(via, [{:record, record} | extras])))

  defp label(module), do: module |> Module.split() |> List.last()
end
