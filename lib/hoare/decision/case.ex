if Code.ensure_loaded?(Sourced.DecisionModel) do
  defmodule Hoare.Decision.Case do
    @moduledoc """
    Given / when / then for decisions, on a fresh `Sourced.EventStore.InMemory`
    per test with the domain's events registered.

        use Hoare.Decision.Case, events: [OrderPlaced, OrderShipped]

        test "ships a placed order", %{store: store} do
          assert store
                 |> given([%OrderPlaced{id: 1}])
                 |> decided(%Ship{id: 1, address: "dock"}) ==
                   {:ok, [%OrderShipped{id: 1, address: "dock"}]}
        end

    `decided/2` answers with the data of the events the run appended, `[]`
    for a repeat, or the refusal, so a test asserts it exactly.
    """

    use ExUnit.CaseTemplate

    alias Sourced.EventStore

    using opts do
      quote do
        import Hoare.Decision.Case, only: [given: 2, decided: 2, history: 1]

        setup do
          %{store: Hoare.Decision.Case.start_store(unquote(Keyword.fetch!(opts, :events)))}
        end
      end
    end

    @doc "Starts an in-memory store, supervised by the test, with `events` registered."
    @spec start_store([module()]) :: EventStore.t()
    def start_store(events) do
      store =
        EventStore.new(
          adapter: Sourced.EventStore.InMemory,
          config: [name: :"hoare_store_#{System.unique_integer([:positive])}"],
          middleware: [{Sourced.Middleware.Domain, events}]
        )

      ExUnit.Callbacks.start_supervised!(EventStore.child_spec(store))
      store
    end

    @doc "Appends the history the decision is made on."
    @spec given(EventStore.t(), [struct()]) :: EventStore.t()
    def given(store, events) do
      {:ok, _} = EventStore.append(store, events)
      store
    end

    @doc "Runs the decision the context belongs to; the data it appended, or its refusal."
    @spec decided(EventStore.t(), Hoare.Decision.ctx()) :: {:ok, [struct()]} | {:error, term()}
    def decided(store, %via{} = ctx) do
      with {:ok, %{events: events}} <- via.run(ctx, store: store),
           do: {:ok, Enum.map(events, & &1.data)}
    end

    @doc "Every event's data in the store, in order."
    @spec history(EventStore.t()) :: [struct()]
    def history(store) do
      {:ok, %{events: events}} = EventStore.query(store)
      Enum.map(events, & &1.data)
    end
  end
end
