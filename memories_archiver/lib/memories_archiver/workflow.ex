defmodule MemoriesArchiver.Workflow do
  alias MemoriesArchiver.{Catalog, Check, Sync}

  def check(name, path, report) do
    state = Check.review(path, report, name)
    saved = Catalog.default_offset(Catalog.db(), name)

    case check_step(name, %{state | album_offset: saved || ""}) do
      {:ask, %{kind: :album_date} = prompt, next} ->
        {:ask, Map.put(prompt, :browser_default, saved in [nil, ""]), next}

      result ->
        result
    end
  end

  defp check_step(name, %{status: :prompt} = state) do
    options =
      if state.kind == :rebuild,
        do: [{"Y", "Rebuild EXIF and retry"}, {"N", "Retry without rebuilding"}]

    prompt = %{
      text: state.prompt,
      kind: state.kind,
      default: browser_default(state),
      offset: if(state.offset == "", do: state.album_offset, else: state.offset),
      options: options
    }

    {:ask, prompt,
     fn value, report ->
       save = fn offset -> Catalog.save_offset!(Catalog.db(), name, offset) end
       check_step(name, Check.answer_local(%{state | report: report}, value, save))
     end}
  end

  defp check_step(name, %{status: :done, total: total, written: written}) do
    noun = if written == 1, do: "file", else: "files"
    Catalog.mark!(Catalog.db(), name, :checked)
    {:done, "EXIF check complete. #{total} of #{total} reviewed. #{written} #{noun} written."}
  end

  defp check_step(_, state), do: {:error, state.prompt || "Check stopped; album not marked."}

  defp browser_default(%{kind: :album_date} = s), do: s.default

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
