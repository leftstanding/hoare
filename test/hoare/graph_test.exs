defmodule Hoare.GraphTest do
  use ExUnit.Case, async: true

  import Hoare.State, only: [defstate: 2]

  alias Hoare.Graph

  defmodule Invoice do
    defstruct [:id, :status]
  end

  defstate Draft, status: :draft
  defstate Issued, status: :issued
  defstate Paid, status: :paid
  defstate Void, status: :void

  defmodule Issue do
    use Hoare.Transition, from: [Draft], to: Issued
  end

  defmodule Pay do
    use Hoare.Transition, from: [Issued], to: Paid, ctx: [:method]

    import Hoare.Result, only: [ensure: 2]

    @impl Hoare.Transition
    def guards, do: [ensure(&(&1.method == :card), :no_card)]
  end

  defmodule Cancel do
    use Hoare.Transition, from: [Draft, Issued], to: Void
  end

  @transitions [Issue, Pay, Cancel]

  test "edges/1 is one edge per state a transition leaves" do
    assert Graph.edges(@transitions) == [
             {Draft, Issue, Issued},
             {Issued, Pay, Paid},
             {Draft, Cancel, Void},
             {Issued, Cancel, Void}
           ]
  end

  test "states/1 is every state named, once" do
    assert Graph.states(@transitions) == [Draft, Issued, Paid, Void]
  end

  test "leaving/2 is every transition out of the state" do
    assert Graph.leaving(@transitions, Draft) == [Issue, Cancel]
    assert Graph.leaving(@transitions, Paid) == []
  end

  test "entering/2 names a fan-in transition once" do
    assert Graph.entering(@transitions, Void) == [Cancel]
    assert Graph.entering(@transitions, Draft) == []
  end

  test "candidates/2 is every transition whose from the record is in, guards unrun" do
    assert Graph.candidates(@transitions, %Invoice{id: 1, status: :draft}) == [Issue, Cancel]
    assert Graph.candidates(@transitions, %Invoice{id: 1, status: :issued}) == [Pay, Cancel]
    assert Graph.candidates(@transitions, %Invoice{id: 1, status: :paid}) == []
  end

  test "available/2 runs the whole check on the context the caller builds" do
    issued = %Invoice{id: 1, status: :issued}

    assert Graph.available(@transitions, fn
             Pay -> %Pay{record: issued, method: :card}
             via -> struct!(via, record: issued)
           end) == [Pay, Cancel]

    assert Graph.available(@transitions, &struct!(&1, record: issued)) == [Cancel]
  end

  test "to_mermaid/1 draws the state diagram" do
    assert Graph.to_mermaid(@transitions) == """
           stateDiagram-v2
               Draft --> Issued: Issue
               Issued --> Paid: Pay
               Draft --> Void: Cancel
               Issued --> Void: Cancel
           """
  end
end
