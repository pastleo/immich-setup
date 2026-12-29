defmodule MemoriesArchiver.Sync do
  @moduledoc """
  Reconciles membership of one folder album, never deleting assets or modifying files.
  `run/2` calls the callback with `%{stage: atom, current: integer, total: integer}`.
  Returns `{:ok, %{added: n, removed: n}}` only for a complete reconciliation, or
  `{:error, reason}`. As in the Ruby workflow, partial changes are possible; retry
  after correcting the error. The caller owns any durable completion marker.
  """

  def run(album, progress) do
    root = MemoriesArchiver.Catalog.root()
    name = album_name!(album, root)
    files = files!(album)
    if files == [], do: fail(:empty_album)
    external = external_root!()
    paths = Enum.map(files, &Path.join(external, Path.relative_to(&1, root)))
    total = length(paths)

    ids =
      paths
      |> Enum.with_index(1)
      |> Enum.map(fn {path, i} ->
        id = lookup!(path)

        progress.(%{
          stage: :lookup,
          current: i,
          total: total,
          file: Path.relative_to(path, Path.join(external, name))
        })

        id
      end)

    if nil in ids, do: fail(:assets_not_found)
    report(progress, :album, 0, 1)
    album_id = album_id!(name)
    existing = items!(%{albumIds: [album_id]}) |> MapSet.new(&id!/1)
    wanted = MapSet.new(ids)
    additions = MapSet.difference(wanted, existing) |> Enum.sort()
    local = MapSet.new(paths)

    removals =
      MapSet.difference(existing, wanted)
      |> Enum.sort()
      |> Enum.filter(fn id ->
        case request(:get, "/assets/" <> id) do
          %{"id" => ^id, "originalPath" => path} when is_binary(path) ->
            String.starts_with?(path, external <> "/") and Path.expand(path) == path and
              not MapSet.member?(local, path)

          _ ->
            false
        end
      end)

    update!(:put, album_id, additions, progress, :add)
    update!(:delete, album_id, removals, progress, :remove)
    report(progress, :done, 1, 1)
    {:ok, %{added: length(additions), removed: length(removals)}}
  rescue
    File.Error -> {:error, :unreadable_album}
    System.EnvError -> {:error, :missing_configuration}
    _ -> {:error, :sync_failed}
  catch
    {:sync_error, reason} -> {:error, reason}
  end

  defp external_root! do
    external = System.get_env("EXTERNAL_LIBRARY_CONTAINER_PATH", "/external")
    unless external == Path.expand(external) and external != "/", do: fail(:invalid_external_root)
    external
  end

  defp lookup!(path) do
    items!(%{originalPath: path, visibility: "timeline"})
    |> Enum.filter(&(&1["originalPath"] == path))
    |> case do
      [] -> nil
      [asset] -> id!(asset)
      _ -> fail(:ambiguous_asset)
    end
  end

  @doc "Read-only preview. Sync repeats every lookup before its first mutation."
  def presence(album, files) do
    base = Path.join(external_root!(), Path.relative_to(album, MemoriesArchiver.Catalog.root()))

    files
    |> Task.async_stream(&presence_for(album, base, &1),
      max_concurrency: 4,
      timeout: 10_000,
      on_timeout: :kill_task
    )
    |> Enum.map(fn
      {:ok, result} -> result
      _ -> %{status: :unavailable}
    end)
  end

  defp presence_for(album, base, name) do
    if MemoriesArchiver.Check.safe_asset(album, name) do
      case lookup!(Path.join(base, name)) do
        nil -> %{status: :missing}
        id -> %{status: :present, id: id}
      end
    else
      %{status: :unavailable}
    end
  catch
    {:sync_error, :ambiguous_asset} -> %{status: :ambiguous}
    {:sync_error, _} -> %{status: :unavailable}
  end

  defp album_name!(album, root) do
    unless is_binary(album) and album == Path.expand(album), do: fail(:invalid_album)
    name = Path.relative_to(album, root)
    parts = Path.split(name)

    unless Path.type(name) == :relative and name != "." and
             length(parts) >= MemoriesArchiver.Catalog.level() and
             not Enum.any?(parts, &String.starts_with?(&1, ".")),
           do: fail(:invalid_album)

    Enum.reduce(parts, root, fn part, parent ->
      path = Path.join(parent, part)
      unless match?({:ok, %{type: :directory}}, File.lstat(path)), do: fail(:invalid_album)
      path
    end)

    name
  end

  defp files!(dir) do
    dir
    |> File.ls!()
    |> Enum.sort()
    |> Enum.reject(&String.starts_with?(&1, "."))
    |> Enum.flat_map(fn name ->
      path = Path.join(dir, name)

      case File.lstat!(path).type do
        :regular -> [path]
        :directory -> files!(path)
        _ -> []
      end
    end)
  end

  defp album_id!(name) do
    case Enum.filter(request(:get, "/albums"), &(&1["albumName"] == name)) do
      [] -> request(:post, "/albums", %{albumName: name}) |> id!()
      [one] -> id!(one)
      _ -> fail(:ambiguous_album)
    end
  end

  defp items!(filter, page \\ 1, acc \\ []) do
    case request(:post, "/search/metadata", Map.merge(filter, %{page: page, size: 1000})) do
      %{"assets" => %{"items" => items} = result} when is_list(items) ->
        acc = [items | acc]

        case result["nextPage"] do
          nil ->
            acc |> Enum.reverse() |> Enum.concat()

          next ->
            case Integer.parse(to_string(next)) do
              {n, ""} when n > page -> items!(filter, n, acc)
              _ -> fail(:invalid_response)
            end
        end

      _ ->
        fail(:invalid_response)
    end
  end

  defp id!(%{"id" => id}) when is_binary(id) do
    if Regex.match?(~r/\A[A-Za-z0-9_-]+\z/, id), do: id, else: fail(:invalid_response)
  end

  defp id!(_), do: fail(:invalid_response)

  defp update!(_, _, [], _, _), do: :ok

  defp update!(method, album, ids, progress, stage) do
    report(progress, stage, 0, length(ids))
    results = request(method, "/albums/#{album}/assets", %{ids: ids})

    unless is_list(results) and length(results) == length(ids) and
             Enum.all?(results, &match?(%{"success" => true}, &1)) and
             MapSet.new(results, & &1["id"]) == MapSet.new(ids),
           do: fail(:membership_update_failed)

    report(progress, stage, length(ids), length(ids))
  end

  defp request(method, path, body \\ nil) do
    MemoriesArchiver.request(method, path, body)
  rescue
    System.EnvError -> fail(:missing_configuration)
    _ -> fail(:immich_request_failed)
  end

  defp report(fun, stage, current, total),
    do: fun.(%{stage: stage, current: current, total: total})

  defp fail(reason), do: throw({:sync_error, reason})
end
