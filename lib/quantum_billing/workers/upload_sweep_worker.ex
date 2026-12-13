defmodule QuantumBilling.Workers.UploadSweepWorker do
  @moduledoc """
  Deletes uploaded images that no business uses any more.

  Removing a logo deletes the business's own file at once. Other files stay on
  disk: legacy files, named before uploads had a business prefix, which several
  businesses may share; images a restore replaced; and uploads abandoned before
  their setting or design was saved.

  Every business is read, archived ones included, before anything is deleted,
  so one that cannot be read stops the sweep. Files written in the last day are
  kept, since their setting or design may not be saved yet.
  """
  use Oban.Worker, queue: :maintenance, max_attempts: 3

  require Logger

  alias QuantumBilling.Businesses
  alias QuantumBilling.DesignAssets
  alias QuantumBilling.Repo
  alias QuantumBilling.Uploads

  @grace_hours 24

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    case Businesses.list_all() do
      # No business to ask, so nothing can be known to be unused.
      [] ->
        {:ok, %{removed: 0}}

      businesses ->
        cutoff = DateTime.add(DateTime.utc_now(), -@grace_hours, :hour)

        with {:ok, removed} <- Uploads.sweep(names_in_use(businesses), cutoff) do
          if removed > 0,
            do: Logger.info("[UploadSweepWorker] removed #{removed} unused uploads")

          {:ok, %{removed: removed}}
        end
    end
  end

  defp names_in_use(businesses) do
    for business <- businesses,
        "/uploads/" <> name <- Repo.with_business(business, &DesignAssets.paths_in_use/0),
        into: MapSet.new(),
        do: name
  end
end
