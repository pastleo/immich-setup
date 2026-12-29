defmodule MemoriesArchiver.Workflow do
  alias MemoriesArchiver.{Catalog, Check, Sync}

  def check(name, path, report) do
    check_step(name, Check.start(path, report, name))
  end

  defp check_step(name, %{status: :prompt} = state) do
    options =
      if state.kind == :rebuild,
        do: [{"Y", "Rebuild EXIF and retry"}, {"N", "Retry without rebuilding"}]

    prompt = %{
      text: state.prompt,
      kind: state.kind,
      default: browser_default(state),
      options: options
    }

    {:ask, prompt,
     fn value, report ->
       check_step(name, Check.answer_local(%{state | report: report}, value))
     end}
  end

  defp check_step(name, %{status: :done, total: total}) do
    Catalog.mark!(Catalog.db(), name, :checked)
    {:done, "EXIF check complete. #{total} of #{total} reviewed."}
  end

  defp check_step(_, state), do: {:error, state.prompt || "Check stopped; album not marked."}

  defp browser_default(%{kind: :album_date}),
    do: NaiveDateTime.local_now() |> NaiveDateTime.to_date() |> Date.to_iso8601()

  defp browser_default(%{kind: :asset_datetime} = s),
    do: NaiveDateTime.to_iso8601(s.existing || s.date)

  defp browser_default(%{kind: :rebuild}), do: "Y"

  def sync(name, path, report) do
    case Sync.run(path, report) do
      {:ok, summary} ->
        Catalog.mark!(Catalog.db(), name, :synced)

        {:done,
         "Immich album synced: #{summary.added} added, #{summary.removed} removed from the album."}

      {:error, :assets_not_found} ->
        {:error,
         "Some files were not found in Immich. No album changes were made. Wait for indexing, then retry."}

      {:error, reason} ->
        {:error,
         "Sync incomplete: #{reason}. Check indexing and API permissions before retrying."}
    end
  end
end
