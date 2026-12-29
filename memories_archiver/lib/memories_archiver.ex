defmodule MemoriesArchiver do
  def request(method, path, body \\ nil) do
    opts = if body, do: [json: body], else: []
    url = System.fetch_env!("IMMICH_URL") <> "/api" <> path

    case Req.request(
           [
             url: url,
             method: method,
             headers: [{"x-api-key", System.fetch_env!("IMMICH_KEY")}],
             retry: false,
             redirect: false
           ] ++ opts
         ) do
      {:ok, %{status: s, body: result}} when s in 200..299 -> result
      {:ok, %{status: s}} -> raise "Immich #{path} returned #{s}"
      _ -> raise "Unable to connect to Immich"
    end
  end

  def ready?(s),
    do:
      not s.busy and map_size(s.plan) > 0 and Enum.all?(s.plan, fn {_, ids} -> nil not in ids end)

  def scan, do: request(:post, "/libraries/#{library()}/scan")

  def sync do
    state = inspect_library()
    unless ready?(state), do: raise("Wait for indexing")

    for {name, ids} <- state.plan do
      album =
        case Enum.filter(state.albums, &(&1["albumName"] == name)) do
          [] -> request(:post, "/albums", %{albumName: name})
          [one] -> one
          _ -> raise "Ambiguous album name"
        end

      path = "/albums/" <> album["id"]
      existing = album_ids(album["id"])

      for chunk <- Enum.chunk_every(ids -- existing, 100) do
        result = request(:put, path <> "/assets", %{ids: chunk})
        unless Enum.all?(result, & &1["success"]), do: raise("Album addition failed")
      end

      actual = album_ids(album["id"])
      unless ids -- actual == [], do: raise("Incomplete album")
    end
  end

  def library, do: System.fetch_env!("LIBRARY_ID")

  defp album_ids(id), do: assets(1, %{albumIds: [id]}) |> Enum.map(& &1["id"])

  defp assets(page, filter \\ %{}) do
    %{"assets" => result} =
      request(
        :post,
        "/search/metadata",
        Map.merge(%{libraryId: library(), page: page, size: 200}, filter)
      )

    result["items"] ++ if(result["nextPage"], do: assets(page + 1, filter), else: [])
  end

  defp walk(dir) do
    Enum.flat_map(File.ls!(dir), fn name ->
      path = Path.join(dir, name)

      case File.lstat(path) do
        _ when binary_part(name, 0, 1) == "." -> []
        {:ok, %{type: :directory}} -> walk(path)
        {:ok, %{type: :regular}} -> [path]
        _ -> []
      end
    end)
  end

  def inspect_library do
    root = System.fetch_env!("MEMORIES") |> Path.expand()

    dates =
      walk(root)
      |> Enum.map(&Path.relative_to(&1, root))
      |> Enum.filter(&(length(Path.split(&1)) >= 3))
      |> Enum.filter(fn path ->
        Path.extname(path)
        |> String.downcase()
        |> then(&(&1 in ~w(.jpg .jpeg .heic .heif .png .webp .avif .dng .mp4 .mov .m4v .mkv)))
      end)
      |> Enum.filter(fn path -> File.regular?(Path.join(root, path)) end)
      |> Enum.chunk_every(50)
      |> Enum.flat_map(fn paths ->
        {json, 0} =
          System.cmd(
            System.get_env("EXIFTOOL", "exiftool"),
            ~w(-q -j -DateTimeOriginal -CreateDate -MediaCreateDate -d %Y/%m-%d) ++
              Enum.map(paths, &Path.join(root, &1))
          )

        Jason.decode!(json)
      end)
      |> Map.new(fn item ->
        rel = Path.relative_to(item["SourceFile"], root)
        d = item["DateTimeOriginal"] || item["CreateDate"] || item["MediaCreateDate"]

        {rel,
         cond do
           is_nil(d) -> :missing
           not Regex.match?(~r/^\d{4}\/\d\d-\d\d/, rel) -> :unparsed
           String.starts_with?(rel, d) -> :ok
           true -> :mismatch
         end}
      end)

    plan = plan(Map.keys(dates), assets(1))

    queues =
      request(:get, "/queues")
      |> Enum.filter(&(&1["name"] in ~w(library metadataExtraction backgroundTask)))

    busy =
      Enum.any?(queues, fn q ->
        Enum.any?(~w(active waiting delayed), &((q["statistics"][&1] || 0) > 0))
      end)

    %{dates: dates, plan: plan, busy: busy, albums: request(:get, "/albums")}
  end

  def plan(files, assets) do
    by_path = Map.new(assets, &{&1["originalPath"], &1["id"]})

    Enum.group_by(
      files,
      fn file -> file |> Path.split() |> Enum.take(2) |> Path.join() end,
      &by_path["/external/" <> &1]
    )
  end
end
