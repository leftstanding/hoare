defmodule Hoare.Store do
  @moduledoc """
  What a transition's commit needs from the datastore.

  Four operations: a transaction serialised per record, a preloaded read
  under it by id and another by natural key, and the status write; and
  optionally a journal, told of every move inside the same transaction. An
  `Ecto.Repo` satisfies `update/1` as is and needs the rest added:

      defmodule MyApp.Repo do
        use Ecto.Repo, otp_app: :my_app, adapter: Ecto.Adapters.Postgres
        @behaviour Hoare.Store

        @impl Hoare.Store
        def transact_with_lock(lock, fun) do
          transact(fn ->
            query!("SELECT pg_advisory_xact_lock($1)", [:erlang.phash2(lock)])
            fun.()
          end)
        end

        @impl Hoare.Store
        def read(schema, id, preloads) do
          if record = get(schema, id),
            do: {:ok, preload(record, preloads)},
            else: {:error, :not_found}
        end

        @impl Hoare.Store
        def read_by(schema, key, preloads) do
          if record = get_by(schema, key),
            do: {:ok, preload(record, preloads)},
            else: {:error, :not_found}
        end
      end

  The record's schema supplies `changeset/2`, which `update/1` receives with the
  new status. `Hoare.Store.Memory` is the store for tests.
  """

  @type subject :: %{
          :__struct__ => module(),
          :id => term(),
          :status => atom(),
          optional(atom()) => term()
        }
  @type result :: {:ok, term()} | {:error, term()}
  @type entry :: {from :: module(), via :: module() | nil, to :: module(), subject()}

  @doc "Runs `fun` inside a transaction that no other holder of `lock` shares; its result is the return."
  @callback transact_with_lock(lock :: term(), fun :: (-> result())) :: result()

  @doc "Reads the record by id with `preloads` loaded, inside the caller's transaction."
  @callback read(schema :: module(), id :: term(), preloads :: [term()]) ::
              {:ok, subject()} | {:error, :not_found}

  @doc """
  Reads the one record matching `key` with `preloads` loaded, inside the
  caller's transaction.

  `key` is a natural key, so at most one record answers it, and the
  datastore's own uniqueness is what makes that true. Only `Hoare.Intake`
  reads this way.
  """
  @callback read_by(schema :: module(), key :: keyword(), preloads :: [term()]) ::
              {:ok, subject()} | {:error, :not_found}

  @callback update(changeset :: term()) :: {:ok, subject()} | {:error, term()}

  @doc """
  Records a committed move, inside the commit's transaction.

  Told once per move, after `to` is asserted, with the state the record left,
  the transition that moved it (`nil` when built without the macro), the state
  it reached and the record as committed. Not told when a run converges on a
  move already made. An error fails the commit, so the move and its entry
  stand or fall together.
  """
  @callback journal(from :: module(), via :: module() | nil, to :: module(), subject()) ::
              :ok | {:error, term()}

  @optional_callbacks journal: 4

  @doc "Journals the move through `store` when it keeps a journal; `:ok` when it does not."
  @spec journal(module(), module(), module() | nil, module(), subject()) :: :ok | {:error, term()}
  def journal(store, from, via, to, record) do
    if function_exported?(store, :journal, 4),
      do: store.journal(from, via, to, record),
      else: :ok
  end
end
