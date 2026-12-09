if Code.ensure_loaded?(Sourced.DecisionModel) do
  defmodule Hoare.Decision do
    @moduledoc """
    A transition over an event-sourced subject: the state is folded from
    events, and the commit is a conditional append rather than a locked write.

    `model/1` names the slices the decision reads, a map of
    `Sourced.Projection`s keyed by name; `subject` is the key of the one whose
    state moves, the rest are what the guards read. `decide/1` answers with
    the events. The run matches `from` on the subject, runs the guards, folds
    the decided events onto every slice and asserts `to` on the subject, then
    appends under the model's condition.

        defmodule Ship do
          use Hoare.Decision,
            from: [Placed],
            to: Shipped,
            subject: :order,
            ctx: [:order_id, :address]

          import Hoare.Result, only: [ensure: 2]

          @impl Hoare.Decision
          def model(%Ship{order_id: id}), do: %{order: Orders.order(id)}

          @impl Hoare.Decision
          def guards, do: [ensure(&(&1.address != nil), :no_address)]

          @impl Hoare.Decision
          def decide(%Ship{order_id: id, address: address}),
            do: [%OrderShipped{id: id, address: address}]
        end

        Ship.run(%Ship{order_id: 1, address: "..."}, store: store)

    The law is `Hoare.Transition`'s: a run ends in `to` or appends nothing.
    A subject already in `to`, when `to` is not also a `from`, is a repeat: it
    answers `{:ok, ctx}` with no events and runs no guard. A competing append
    refreshes the model and runs the check again on what the winner left, up
    to `:attempts`; past them the run is `{:error, :contended}`. Events that
    do not fold the subject into `to` raise: `decide/1` and the projection
    disagree, which is a bug, never a refusal.

    Requires the `sourced` dependency, with the decided events registered
    under `Sourced.Middleware.Domain`.
    """

    alias Hoare.Decision
    alias Hoare.State
    alias Hoare.Transition
    alias Sourced.DecisionModel
    alias Sourced.EventStore.OptimisticConcurrencyError
    alias Sourced.Projection
    alias Sourced.StoredEvent

    @enforce_keys [:transition, :subject, :model, :decide]
    defstruct [:transition, :subject, :model, :decide]

    @default_attempts 3

    @type ctx :: %{
            :record => Projection.state(),
            :state => struct() | nil,
            :states => %{optional(Projection.key()) => Projection.state()},
            :events => [StoredEvent.t()],
            :sequence => non_neg_integer() | nil,
            optional(atom()) => term()
          }
    @type slices :: %{required(Projection.key()) => Projection.t()}
    @type opts :: [store: Sourced.EventStore.t(), attempts: pos_integer()]
    @type t :: %__MODULE__{
            transition: Transition.t(),
            subject: Projection.key(),
            model: (ctx() -> slices()),
            decide: (ctx() -> [struct() | map()])
          }

    @doc "The slices the decision reads, keyed by name; one key is the subject."
    @callback model(ctx()) :: slices()

    @doc "The guards, in order; none by default."
    @callback guards() :: [Transition.arrow()]

    @doc "The events the decision appends, from the checked context."
    @callback decide(ctx()) :: [struct() | map()]

    @optional_callbacks guards: 0

    @doc """
    Declares the decision as the module: `from`, `to` and `subject` are
    options, `model/1`, `guards/0` and `decide/1` callbacks, and the context
    struct is `record`, `state`, `states`, `events`, `sequence` and `:ctx`.

    Injects `decision/0`, `transition/0` (so `Hoare.Graph` reads it), `read/2`,
    `check/1`, `explain/1` and `run/2`. `check/1` and `explain/1` are pure and
    take a context `read/2` filled.
    """
    defmacro __using__(opts) do
      quote do
        @behaviour Hoare.Decision
        @before_compile Hoare.Decision

        @hoare_transition %Hoare.Transition{
          from: unquote(Keyword.fetch!(opts, :from)),
          to: unquote(Keyword.fetch!(opts, :to)),
          via: __MODULE__
        }
        @hoare_subject unquote(Keyword.fetch!(opts, :subject))

        defstruct [:record, :state, :sequence | unquote(Keyword.get(opts, :ctx, []))] ++
                    [states: %{}, events: []]

        @impl Hoare.Decision
        def guards, do: []

        defoverridable guards: 0

        @spec run(Hoare.Decision.ctx(), Hoare.Decision.opts()) ::
                {:ok, Hoare.Decision.ctx()} | {:error, term()}
        def run(ctx, opts), do: Hoare.Decision.run(decision(), ctx, opts)

        @spec read(Hoare.Decision.ctx(), Hoare.Decision.opts()) ::
                {:ok, Hoare.Decision.ctx()} | {:error, term()}
        def read(ctx, opts), do: Hoare.Decision.read(decision(), ctx, opts)

        @spec check(Hoare.Decision.ctx()) :: {:ok, Hoare.Decision.ctx()} | {:error, term()}
        def check(ctx), do: Hoare.Transition.check(transition(), ctx)

        @spec explain(Hoare.Decision.ctx()) :: Hoare.Transition.explanation()
        def explain(ctx), do: Hoare.Transition.explain(transition(), ctx)
      end
    end

    defmacro __before_compile__(_env) do
      quote do
        @spec transition() :: Hoare.Transition.t()
        def transition, do: %{@hoare_transition | guards: guards()}

        @spec decision() :: Hoare.Decision.t()
        def decision do
          %Hoare.Decision{
            transition: transition(),
            subject: @hoare_subject,
            model: &__MODULE__.model/1,
            decide: &__MODULE__.decide/1
          }
        end
      end
    end

    @doc "Reads the decision's slices into the context: `states`, and the subject's as `record`."
    @spec read(t(), ctx(), opts()) :: {:ok, ctx()} | {:error, term()}
    def read(%Decision{model: model} = decision, ctx, opts) do
      store = Keyword.fetch!(opts, :store)

      with {:ok, model} <- DecisionModel.build(store, model.(ctx)),
           do: {:ok, place(ctx, decision, model)}
    end

    @doc """
    Runs the decision end to end: reads the model, matches `from`, runs the
    guards, decides, folds, asserts `to` and appends.

    `opts` needs `:store`, a `Sourced.EventStore`; `:attempts` defaults to
    #{@default_attempts}, counting the first.
    """
    @spec run(t(), ctx(), opts()) :: {:ok, ctx()} | {:error, term()}
    def run(%Decision{transition: transition, model: model} = decision, ctx, opts) do
      store = Keyword.fetch!(opts, :store)
      attempts = Keyword.get(opts, :attempts, @default_attempts)

      with {:ok, model} <- DecisionModel.build(store, model.(ctx)) do
        ctx = place(ctx, decision, model)

        case Transition.position(ctx.record, transition) do
          {:to, _} ->
            {:ok, ctx}

          _ ->
            Transition.discharge(transition, ctx, fn ctx, _converges? ->
              commit(decision, model, ctx, store, attempts)
            end)
        end
      end
    end

    defp commit(decision, model, ctx, store, attempts) do
      case attempt(decision, model, ctx, store) do
        {:error, %OptimisticConcurrencyError{}} when attempts > 1 ->
          with {:ok, model} <- DecisionModel.refresh(store, model),
               do: commit(decision, model, place(ctx, decision, model), store, attempts - 1)

        {:error, %OptimisticConcurrencyError{}} ->
          {:error, :contended}

        {:to, _} ->
          {:ok, ctx}

        result ->
          result
      end
    end

    defp attempt(%Decision{transition: transition, decide: decide} = decision, model, ctx, store) do
      with {:from, _} <- Transition.position(ctx.record, transition),
           {:ok, ctx} <- Transition.check(transition, ctx),
           events = decide.(ctx),
           states = arrive!(decision, model, events),
           {:ok, %{events: stored, last_sequence: sequence}} <-
             DecisionModel.append(store, model, events, returning: :events) do
        {:ok,
         %{
           ctx
           | record: Map.fetch!(states, decision.subject),
             states: states,
             events: stored,
             sequence: sequence
         }}
      end
    end

    defp place(ctx, %Decision{subject: subject}, %DecisionModel{state: states}),
      do: %{ctx | record: Map.fetch!(states, subject), state: nil, states: states}

    defp arrive!(%Decision{subject: subject, transition: %Transition{to: to}}, model, events) do
      states = Projection.project(model.projection, model.state, Enum.map(events, &provisional/1))

      case State.match(to, Map.fetch!(states, subject)) do
        {:ok, _} ->
          states

        {:error, reason} ->
          raise "the decided events do not fold #{inspect(subject)} into #{inspect(to)}: " <>
                  inspect(reason)
      end
    end

    # An event as the store will hand it back, so the projection folds it before it is appended.
    defp provisional(%{data: %module{} = data} = event) when not is_struct(event) do
      %StoredEvent{
        sequence: nil,
        type: module,
        data: data,
        tags: Map.get_lazy(event, :tags, fn -> module.to_tags(data) end),
        metadata: Map.get(event, :metadata, %{}),
        occurred_at: Map.get(event, :occurred_at)
      }
    end

    defp provisional(%_{} = data), do: provisional(%{data: data})
  end
end
