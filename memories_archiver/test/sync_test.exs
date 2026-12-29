defmodule MemoriesArchiver.SyncTest do
  use ExUnit.Case, async: false
  alias MemoriesArchiver.Sync
  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    for {k, v} <- [
          {"MEMORIES", root},
          {"IMMICH_URL", "http://127.0.0.1:0"},
          {"IMMICH_KEY", "fixture"},
          {"EXTERNAL_LIBRARY_ALBUM_LEVEL", "2"},
          {"EXTERNAL_LIBRARY_CONTAINER_PATH", "/external"}
        ] do
      old = System.get_env(k)
      System.put_env(k, v)
      on_exit(fn -> restore(k, old) end)
    end

    album = Path.join(root, "2026/Trip")
    File.mkdir_p!(album)
    %{album: album}
  end

  defmodule API do
    import Plug.Conn
    def init(opts), do: opts

    def call(conn, handler) do
      {:ok, raw, conn} = read_body(conn)
      body = if raw != "", do: Jason.decode!(raw)
      {status, result} = handler.(conn.method, conn.request_path, body)

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(status, Jason.encode!(result))
    end
  end

  defp serve(handler) do
    pid =
      start_supervised!(
        {Bandit, plug: {API, handler}, ip: {127, 0, 0, 1}, port: 0, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)

    for {key, val} <- [{"IMMICH_URL", "http://127.0.0.1:#{port}"}, {"IMMICH_KEY", "fixture"}] do
      old = System.get_env(key)
      System.put_env(key, val)
      on_exit(fn -> restore(key, old) end)
    end
  end

  defp page(items, next \\ nil), do: {200, %{assets: %{items: items, nextPage: next}}}

  test "reconciles only the selected folder, following membership pages", %{album: album} do
    File.mkdir_p!(Path.join(album, "sub"))
    File.write!(Path.join(album, "sub/new.raw"), "fixture")
    File.write!(Path.join(album, "keep.jpg"), "fixture")
    File.write!(Path.join(album, ".ignored"), "fixture")
    owner = self()

    serve(fn
      "GET", "/api/albums", nil ->
        {200, []}

      "POST", "/api/albums", %{"albumName" => "2026/Trip"} ->
        {201, %{id: "trip"}}

      "POST", "/api/search/metadata", %{"albumIds" => ["trip"], "page" => 1} ->
        page([%{id: "keep"}], "3")

      "POST", "/api/search/metadata", %{"albumIds" => ["trip"], "page" => 3} ->
        page([%{id: "stale"}, %{id: "manual"}])

      "POST",
      "/api/search/metadata",
      %{"originalPath" => "/external/2026/Trip/" <> file = path, "visibility" => "timeline"} ->
        page([
          %{id: "wrong", originalPath: path <> ".bak"},
          %{id: if(file == "keep.jpg", do: "keep", else: "new"), originalPath: path}
        ])

      "GET", "/api/assets/stale", nil ->
        {200, %{id: "stale", originalPath: "/external/old.jpg"}}

      "GET", "/api/assets/manual", nil ->
        {200, %{id: "manual", originalPath: "/external-other/photo.jpg"}}

      method, "/api/albums/trip/assets", %{"ids" => [id]} ->
        send(owner, {method, id})
        {200, [%{id: id, success: true}]}
    end)

    assert {:ok, %{added: 1, removed: 1}} = Sync.run(album, &send(owner, {:progress, &1}))
    assert_received {"PUT", "new"}
    assert_received {"DELETE", "stale"}
    assert_received {:progress, %{stage: :lookup, current: 2, total: 2, file: "sub/new.raw"}}
  end

  test "rejects paths outside the configured tree and symlink ancestors", %{
    album: album,
    tmp_dir: root
  } do
    File.ln_s!(Path.dirname(album), Path.join(root, "alias"))

    for path <- ["2026/Trip", Path.dirname(root), root, Path.join(root, "alias/Trip")] do
      assert {:error, :invalid_album} = Sync.run(path, fn _ -> :ok end)
    end
  end

  test "server failures expose neither the response body nor credentials", %{album: album} do
    File.touch!(Path.join(album, "one.jpg"))
    serve(fn _, _, _ -> {401, %{message: "secret-response"}} end)
    assert {:error, :immich_request_failed} = Sync.run(album, fn _ -> :ok end)
  end

  test "folders shallower than the configured album level are not sync targets", %{album: album} do
    assert {:error, :invalid_album} = Sync.run(Path.dirname(album), fn _ -> :ok end)
  end

  test "an indexed file missing from search does not produce completion or remove its membership",
       %{album: album} do
    File.touch!(Path.join(album, "one.jpg"))

    serve(fn
      "GET", "/api/albums", nil ->
        {200, [%{albumName: "2026/Trip", id: "trip"}]}

      "POST", "/api/search/metadata", %{"albumIds" => _} ->
        page([%{id: "one"}])

      "POST", "/api/search/metadata", %{"originalPath" => _} ->
        page([])

      "GET", "/api/assets/one", nil ->
        {200, %{id: "one", originalPath: "/external/2026/Trip/one.jpg"}}
    end)

    assert {:error, :assets_not_found} = Sync.run(album, fn _ -> :ok end)
  end

  test "unexpected IDs in bulk results do not produce completion", %{album: album} do
    File.touch!(Path.join(album, "one.jpg"))

    serve(fn
      "GET", "/api/albums", nil ->
        {200, [%{albumName: "2026/Trip", id: "trip"}]}

      "POST", "/api/search/metadata", %{"albumIds" => _} ->
        page([])

      "POST", "/api/search/metadata", %{"originalPath" => path} ->
        page([%{id: "one", originalPath: path}])

      "PUT", "/api/albums/trip/assets", _ ->
        {200, [%{id: "different", success: true}]}
    end)

    assert {:error, :membership_update_failed} = Sync.run(album, fn _ -> :ok end)
  end

  defp restore(k, nil), do: System.delete_env(k)
  defp restore(k, v), do: System.put_env(k, v)

  test "empty albums stop before contacting Immich", %{album: album} do
    assert {:error, :empty_album} = Sync.run(album, fn _ -> :ok end)
  end

  test "missing or ambiguous matches block every write and album creation", %{album: album} do
    for file <- ~w(a.jpg b.jpg c.jpg), do: File.touch!(Path.join(album, file))
    owner = self()

    serve(fn
      "POST", "/api/search/metadata", %{"originalPath" => path} ->
        asset = %{id: "exact", originalPath: path}

        case Path.basename(path) do
          "a.jpg" -> page([asset])
          "b.jpg" -> page([%{asset | originalPath: path <> ".bak"}])
          "c.jpg" -> page([asset, %{asset | id: "another"}])
        end

      method, path, _ ->
        send(owner, {:unexpected, method, path})
        {400, %{}}
    end)

    assert [%{id: "exact"}, %{status: :missing}, %{status: :ambiguous}] =
             Sync.presence(album, ~w(a.jpg b.jpg c.jpg))

    File.rm!(Path.join(album, "c.jpg"))
    assert {:error, :assets_not_found} = Sync.run(album, fn _ -> :ok end)
    refute_received {:unexpected, _, _}
  end
end
