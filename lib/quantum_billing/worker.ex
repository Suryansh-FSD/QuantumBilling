defmodule QuantumBilling.Worker do
  @moduledoc """
  An Oban worker that runs in the business that queued it.

  `use QuantumBilling.Worker` (same options as `Oban.Worker`) and implement
  `process/1`. `new/2` stores `"business_id"` in the args; `perform/1` makes it
  current, then restores the previous one. Jobs without it run in the first
  business.

  With `sweep: true` (or `sweep?/1`), a job with no business queues one copy
  per active business instead, so each is retried on its own.

  A daily job that should run at a time of day where each business is takes
  `local_time: ~T[07:00:00]` and a Cron entry every 15 minutes. The Cron sweep
  then queues a business only in the quarter hour from that time on its own
  clock, so it runs once a day for each business, daylight saving included.
  Sweeps not started by Cron (by hand, or in tests) queue every business.
  """

  alias QuantumBilling.Businesses
  alias QuantumBilling.Compliance
  alias QuantumBilling.Repo

  # How often the Cron entries of `local_time:` workers run, in seconds.
  @cron_step 15 * 60

  @doc "Does the work, with the job's business already current."
  @callback process(Oban.Job.t()) :: Oban.Worker.result()

  @doc "Whether a job with these args and no business sweeps every business."
  @callback sweep?(args :: map()) :: boolean()

  defmacro __using__(opts) do
    {sweep?, opts} = Keyword.pop(opts, :sweep, false)
    {local_time, oban_opts} = Keyword.pop(opts, :local_time)

    quote location: :keep do
      use Oban.Worker, unquote(oban_opts)

      @behaviour QuantumBilling.Worker

      # Oban's own `new/1` calls this one.
      @impl Oban.Worker
      def new(args, opts) when is_map(args) and is_list(opts) do
        super(QuantumBilling.Worker.with_business_id(args), opts)
      end

      @impl QuantumBilling.Worker
      def sweep?(_args), do: unquote(sweep?)

      @doc false
      def __local_time__, do: unquote(local_time)

      @impl Oban.Worker
      def perform(%Oban.Job{} = job), do: QuantumBilling.Worker.perform(__MODULE__, job)

      defoverridable sweep?: 1
    end
  end

  @doc false
  def with_business_id(args) do
    case Repo.business() do
      %{id: id} -> Map.put_new(args, "business_id", id)
      nil -> args
    end
  end

  @doc false
  def perform(worker, %Oban.Job{} = job) do
    args = job.args || %{}

    case Map.get(args, "business_id") do
      nil ->
        if worker.sweep?(args),
          do: sweep(worker, %{job | args: args}),
          else: Repo.with_business(Businesses.default!(), fn -> worker.process(job) end)

      id ->
        case Businesses.get(id) do
          nil -> {:discard, "business #{id} no longer exists"}
          business -> Repo.with_business(business, fn -> worker.process(job) end)
        end
    end
  end

  defp sweep(worker, job) do
    jobs =
      for business <- Businesses.list_active(),
          Repo.with_business(business, fn -> due_here?(worker, job) end) do
        job.args
        |> Map.put("business_id", business.id)
        |> worker.new()
      end

    _ = Oban.insert_all(jobs)
    {:ok, %{businesses: length(jobs)}}
  end

  @doc """
  Whether a Cron sweep at `at` falls in the quarter hour from `local_time` on
  the clock in `timezone`, by default the current business's. `at` is floored
  to the minute Cron fired in.
  """
  def local_time_due?(%DateTime{} = at, %Time{} = local_time, timezone \\ nil) do
    at = %{at | second: 0, microsecond: {0, 0}}
    clock = at |> Compliance.local_time(timezone) |> NaiveDateTime.to_time()
    since = Time.diff(clock, local_time, :second)

    since >= 0 and since < @cron_step
  end

  defp due_here?(worker, %Oban.Job{meta: %{"cron" => true}} = job) do
    case worker.__local_time__() do
      nil -> true
      local_time -> local_time_due?(job.scheduled_at || Compliance.now(), local_time)
    end
  end

  defp due_here?(_worker, _job), do: true
end
