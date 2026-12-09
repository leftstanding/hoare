defmodule Hoare.DecisionTest do
  use Hoare.Decision.Case,
    async: true,
    events: [__MODULE__.OrderPlaced, __MODULE__.OrderShipped, __MODULE__.OrderNoted]

  alias Hoare.Graph
  alias Sourced.Projection
  alias Sourced.StoredEvent

  defmodule OrderPlaced do
    use Sourced.Middleware.Domain.Event, tags: [order: :id]
    defstruct [:id]
  end

  defmodule OrderShipped do
    use Sourced.Middleware.Domain.Event, tags: [order: :id]
    defstruct [:id, :address]
  end

  defmodule OrderNoted do
    use Sourced.Middleware.Domain.Event, tags: [order: :id]
    defstruct [:id]
  end

  defmodule Order do
    import Hoare.State, only: [defstate: 2]

    defstate New, status: :new
    defstate Placed, status: :placed
    defstate Shipped, status: :shipped

    def projection(id) do
      Projection.new(
        initial_state: %{id: id, status: :new, notes: 0},
        tags: ["order:#{id}"],
        handlers: %{
          OrderPlaced => fn order, _ -> %{order | status: :placed} end,
          OrderShipped => fn order, _ -> %{order | status: :shipped} end,
          OrderNoted => fn order, _ -> %{order | notes: order.notes + 1} end
        }
      )
    end
  end

  defmodule Place do
    use Hoare.Decision, from: [Order.New], to: Order.Placed, subject: :order, ctx: [:id]

    @impl Hoare.Decision
    def model(%Place{id: id}), do: %{order: Order.projection(id)}

    @impl Hoare.Decision
    def decide(%Place{id: id}), do: [%OrderPlaced{id: id}]
  end

  defmodule Ship do
    use Hoare.Decision,
      from: [Order.Placed],
      to: Order.Shipped,
      subject: :order,
      ctx: [:id, :address, :race]

    import Hoare.Result, only: [ensure: 2]

    @impl Hoare.Decision
    def model(%Ship{id: id}), do: %{order: Order.projection(id)}

    @impl Hoare.Decision
    def guards, do: [&race/1, ensure(&(&1.address != nil), :no_address)]

    @impl Hoare.Decision
    def decide(%Ship{id: id, address: address}), do: [%OrderShipped{id: id, address: address}]

    defp race(%Ship{race: nil} = ctx), do: {:ok, ctx}

    defp race(%Ship{race: race} = ctx) do
      race.()
      {:ok, ctx}
    end
  end

  defmodule PlaceBoth do
    use Hoare.Decision,
      from: [Order.New],
      to: Order.Placed,
      subject: :order,
      ctx: [:id, :other]

    @impl Hoare.Decision
    def model(%PlaceBoth{id: id, other: other}),
      do: %{order: Order.projection(id), other: Order.projection(other)}

    @impl Hoare.Decision
    def decide(%PlaceBoth{id: id, other: other}),
      do: [%OrderPlaced{id: other}, %OrderPlaced{id: id}]
  end

  defmodule PlaceOther do
    use Hoare.Decision,
      from: [Order.New],
      to: Order.Placed,
      subject: :order,
      ctx: [:id, :other]

    @impl Hoare.Decision
    def model(%PlaceOther{id: id, other: other}),
      do: %{order: Order.projection(id), other: Order.projection(other)}

    @impl Hoare.Decision
    def decide(%PlaceOther{other: other}), do: [%OrderPlaced{id: other}]
  end

  describe "run/3" do
    test "appends the decided events", %{store: store} do
      assert decided(store, %Place{id: 1}) == {:ok, [%OrderPlaced{id: 1}]}
      assert history(store) == [%OrderPlaced{id: 1}]
    end

    test "answers with the subject in to, the stored events and the sequence", %{store: store} do
      given(store, [%OrderPlaced{id: 1}])

      assert {:ok,
              %Ship{
                record: %{id: 1, status: :shipped},
                states: %{order: %{id: 1, status: :shipped}},
                state: %Order.Placed{},
                events: [
                  %StoredEvent{
                    sequence: 2,
                    type: OrderShipped,
                    data: %OrderShipped{id: 1, address: "dock"}
                  }
                ],
                sequence: 2
              }} = Ship.run(%Ship{id: 1, address: "dock"}, store: store)

      assert history(store) == [%OrderPlaced{id: 1}, %OrderShipped{id: 1, address: "dock"}]
    end

    test "a subject already in to is a repeat: no guard runs, nothing is appended",
         %{store: store} do
      given(store, [%OrderPlaced{id: 1}, %OrderShipped{id: 1, address: "dock"}])
      race = fn -> flunk("guard ran") end

      assert decided(store, %Ship{id: 1, address: "dock", race: race}) == {:ok, []}

      assert history(store) == [%OrderPlaced{id: 1}, %OrderShipped{id: 1, address: "dock"}]
    end

    test "a subject in neither state is refused with the from state's reason", %{store: store} do
      assert decided(store, %Ship{id: 1, address: "dock"}) == {:error, :not_placed}
      assert history(store) == []
    end

    test "a failing guard is the refusal and appends nothing", %{store: store} do
      assert store |> given([%OrderPlaced{id: 1}]) |> decided(%Ship{id: 1}) ==
               {:error, :no_address}

      assert history(store) == [%OrderPlaced{id: 1}]
    end

    test "folds the decided events onto every slice, each by its own tags", %{store: store} do
      assert {:ok,
              %PlaceBoth{
                record: %{id: 1, status: :placed},
                states: %{order: %{id: 1, status: :placed}, other: %{id: 2, status: :placed}}
              }} = PlaceBoth.run(%PlaceBoth{id: 1, other: 2}, store: store)
    end

    test "raises when the decided events do not fold the subject into to", %{store: store} do
      assert_raise RuntimeError, ~r/do not fold :order into .*Placed: :not_placed/, fn ->
        PlaceOther.run(%PlaceOther{id: 1, other: 2}, store: store)
      end

      assert history(store) == []
    end

    test "refreshes on a competing append and converges when the winner reached to",
         %{store: store} do
      given(store, [%OrderPlaced{id: 1}])
      race = once(fn -> given(store, [%OrderShipped{id: 1, address: "rival"}]) end)

      assert {:ok, %Ship{record: %{status: :shipped}, events: []}} =
               Ship.run(%Ship{id: 1, address: "dock", race: race}, store: store)

      assert history(store) == [%OrderPlaced{id: 1}, %OrderShipped{id: 1, address: "rival"}]
    end

    test "is contended once every attempt loses to a competing append", %{store: store} do
      given(store, [%OrderPlaced{id: 1}])
      race = fn -> given(store, [%OrderNoted{id: 1}]) end

      assert Ship.run(%Ship{id: 1, address: "dock", race: race}, store: store, attempts: 2) ==
               {:error, :contended}

      refute Enum.any?(history(store), &match?(%OrderShipped{}, &1))
    end
  end

  describe "read/2, check/1 and explain/1" do
    test "read/2 fills the subject and its slices and appends nothing", %{store: store} do
      given(store, [%OrderPlaced{id: 1}])

      assert {:ok, %Ship{record: %{id: 1, status: :placed}, states: %{order: %{status: :placed}}}} =
               Ship.read(%Ship{id: 1}, store: store)

      assert history(store) == [%OrderPlaced{id: 1}]
    end

    test "check/1 and explain/1 judge the context read/2 filled", %{store: store} do
      given(store, [%OrderPlaced{id: 1}])
      {:ok, ctx} = Ship.read(%Ship{id: 1}, store: store)

      assert Ship.check(ctx) == {:error, :no_address}
      assert Ship.explain(ctx) == %{from: :ok, guards: [:ok, {:error, :no_address}]}
      assert {:ok, %Ship{state: %Order.Placed{}}} = Ship.check(%{ctx | address: "dock"})
    end

    test "Hoare.Graph.available/2 offers the decisions a subject may take now", %{store: store} do
      given(store, [%OrderPlaced{id: 1}])

      read = fn via ->
        {:ok, ctx} = via.read(struct(via, id: 1, address: "dock"), store: store)
        ctx
      end

      assert Graph.available([Place, Ship], read) == [Ship]
    end
  end

  test "Hoare.Graph reads decisions" do
    assert Graph.edges([Place, Ship]) == [
             {Order.New, Place, Order.Placed},
             {Order.Placed, Ship, Order.Shipped}
           ]
  end

  defp once(fun), do: fn -> unless Process.put(:raced, true), do: fun.() end
end
