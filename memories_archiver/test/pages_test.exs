defmodule MemoriesArchiverPagesTest do
  use ExUnit.Case
  alias MemoriesArchiver.Catalog

  setup do
    key = "ARCHIVE_ALBUMS_PER_PAGE"
    previous = System.get_env(key)
    System.delete_env(key)

    on_exit(fn ->
      if previous, do: System.put_env(key, previous), else: System.delete_env(key)
    end)

    :ok
  end

  @tag :tmp_dir
  test "queue announces completion only for a nonempty, fully synced library", %{tmp_dir: tmp} do
    root = Path.join(tmp, "photos")
    File.mkdir_p!(root)
    vars = %{"MEMORIES" => root, "ARCHIVE_DB_PATH" => Path.join(tmp, "db")}
    old = Map.take(System.get_env(), Map.keys(vars))
    System.put_env(vars)

    on_exit(fn ->
      Enum.each(Map.keys(vars), &System.delete_env/1)
      System.put_env(old)
    end)

    Catalog.setup()

    queue = fn ->
      Plug.Test.conn(:get, "/")
      |> Plug.Test.init_test_session(%{})
      |> MemoriesArchiver.Page.show(%{})
      |> Map.fetch!(:resp_body)
    end

    title = "All albums checked and synced"
    refute queue.() =~ title

    for name <- ["2024/Trip", "2024/Home"] do
      File.mkdir_p!(Path.join(root, name))
      Catalog.mark!(Catalog.db(), name, :checked)
    end

    assert {:ok, _} = Catalog.refresh_albums(root, 2)
    Catalog.mark!(Catalog.db(), "2024/Trip", :synced)
    mixed = queue.()
    refute mixed =~ title
    assert mixed =~ "Done · 1"
    Catalog.mark!(Catalog.db(), "2024/Home", :synced)
    complete = queue.()
    assert complete =~ "All albums checked and synced · 2"
    assert complete =~ "2024/Home"
    assert complete =~ "2024/Trip"
    refute complete =~ "Done · 2"
  end

  @tag :tmp_dir
  test "only a local proxy with an email can replace Basic auth in proxy mode", %{tmp_dir: tmp} do
    auth_vars = ~w(ARCHIVE_AUTH ARCHIVE_PASSWORD MEMORIES ARCHIVE_DB_PATH)
    saved = Map.take(System.get_env(), auth_vars)

    on_exit(fn ->
      Enum.each(auth_vars, &System.delete_env/1)
      System.put_env(saved)
    end)

    System.put_env("MEMORIES", tmp)
    System.put_env("ARCHIVE_DB_PATH", Path.join(tmp, "db"))
    Catalog.setup()

    request = fn ip, email ->
      conn = Plug.Test.conn(:get, "/")
      conn = if email, do: Plug.Conn.put_req_header(conn, "x-forwarded-email", email), else: conn
      MemoriesArchiver.Endpoint.call(%{conn | remote_ip: ip}, []).status
    end

    local = {127, 0, 0, 1}
    System.delete_env("ARCHIVE_AUTH")
    System.put_env("ARCHIVE_PASSWORD", "fixture")
    assert request.(local, "leo@example.org") == 401
    System.put_env("ARCHIVE_AUTH", "oauth2-proxy")
    assert request.(local, nil) == 403
    assert request.({10, 0, 0, 2}, "leo@example.org") == 403
    System.delete_env("ARCHIVE_PASSWORD")
    assert request.(local, "leo@example.org") == 200
  end

  test "empty sync stage has indeterminate progress" do
    alias MemoriesArchiver.Jobs
    parent = self()
    name = "empty-sync"

    assert :ok =
             Jobs.start(name, fn report ->
               report.(%{stage: :lookup, current: 0, total: 0})
               Jobs.get(name)
               send(parent, {:started, self()})

               receive do
                 :stop -> {:done, "done"}
               after
                 5000 -> {:error, "timeout"}
               end
             end)

    assert_receive {:started, pid}, 1000

    try do
      conn =
        Plug.Test.conn(:get, "/")
        |> MemoriesArchiver.Page.status(%{"id" => Base.url_encode64(name, padding: false)})

      assert %{"status" => "running", "percent" => nil} = Jason.decode!(conn.resp_body)
    after
      send(pid, :stop)
      for _ <- 1..100, Jobs.get(name).status == :running, do: Process.sleep(2)
    end
  end

  @tag :tmp_dir
  test "album inventory works offline and safely displays names", %{tmp_dir: tmp} do
    root = Path.join(tmp, "photos")
    album = "2024/10-11 <Trip>"
    dir = Path.join(root, album)
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "one.jpg"), "")

    vars = %{
      "MEMORIES" => root,
      "ARCHIVE_DB_PATH" => Path.join(tmp, "db"),
      "ARCHIVE_PASSWORD" => "fixture"
    }

    old = Map.take(System.get_env(), Map.keys(vars))
    System.put_env(vars)

    on_exit(fn ->
      Enum.each(Map.keys(vars), &System.delete_env/1)
      System.put_env(old)
    end)

    Catalog.setup()
    File.mkdir_p!(Path.join(dir, "nested"))

    fetch = fn path ->
      Plug.Test.conn(:get, path)
      |> Plug.Conn.put_req_header("authorization", "Basic " <> Base.encode64("leo:fixture"))
      |> MemoriesArchiver.Endpoint.call([])
    end

    id = Base.url_encode64(album, padding: false)
    nested = "/albums/" <> Base.url_encode64(album <> "/nested", padding: false)
    assert fetch.("/albums/" <> id).resp_body =~ "<button disabled>Sync Immich album"
    assert fetch.(nested).resp_body =~ "<button>Check</button>"
    assert fetch.(nested).resp_body =~ "Run Check first."

    for path <- ["/", nested] do
      body = fetch.(path).resp_body
      assert [_, encoded] = Regex.run(~r/rel='icon'[^>]*base64,([^']+)'/, body)
      svg = Base.decode64!(encoded)
      assert svg =~ "xmlns='http://www.w3.org/2000/svg'"
      assert svg =~ "stroke='#ff6545'"
      assert body =~ String.replace(svg, "#ff6545", "currentColor")
    end

    assert fetch.(nested).resp_body =~ "<button disabled>Sync Immich album"
    assert fetch.("/").resp_body =~ "<button disabled>Scan library in Immich"
    rejected = MemoriesArchiver.Page.scan(Plug.Test.conn(:post, "/scan"), %{})
    assert hd(Plug.Conn.get_resp_header(rejected, "location")) =~ "unchecked"

    blocked =
      Plug.Test.conn(:post, "/")
      |> MemoriesArchiver.Page.act(%{"id" => id, "operation" => "sync"})

    assert Plug.Conn.get_resp_header(blocked, "location") |> hd() =~ "Check+first"
    Catalog.mark!(Catalog.db(), album, :checked)
    assert fetch.(nested).resp_body =~ "data-sync disabled"
    assert fetch.(nested).resp_body =~ "No files to sync"
    assert fetch.("/albums/" <> id).resp_body =~ "Verifying Immich matches"
    Catalog.uncheck!(Catalog.db(), album <> "/nested")
    assert fetch.(nested).resp_body =~ "EXIF: Not checked"
    assert fetch.("/albums/" <> id).resp_body =~ "EXIF: Not checked"
    assert fetch.("/").resp_body =~ "<button disabled>Scan library in Immich"
    Catalog.mark!(Catalog.db(), album <> "/nested", :checked)
    assert fetch.("/").resp_body =~ "<button>Scan library in Immich"
    for name <- ["2000/Done", "2001/Todo", "2025/Ready"], do: File.mkdir_p!(Path.join(root, name))
    assert {:ok, _} = Catalog.refresh_albums(root, 2)
    Catalog.mark!(Catalog.db(), "2000/Done", :checked)
    Catalog.mark!(Catalog.db(), "2000/Done", :synced)
    Catalog.mark!(Catalog.db(), "2025/Ready", :checked)

    assert fetch.("/").resp_body =~
             ~r/Needs checking.*2001\/Todo.*Checked · Not synced.*2025\/Ready.*Done · 1.*2000\/Done/s

    home = fetch.("/")
    assert home.status == 200
    refute home.resp_body =~ "<nav class='album-nav'"
    assert Catalog.album?(root, album, 2)
    assert home.resp_body =~ "MemoriesArchiver"
    assert home.resp_body =~ "&lt;Trip&gt;"
    assert home.resp_body =~ "Checked"
    detail = fetch.("/albums/" <> Base.url_encode64(album, padding: false))
    assert_top_nav(detail.resp_body)
    assert detail.resp_body =~ "one.jpg"
    File.ln_s!(dir, Path.join(root, "2024/link"))
    assert fetch.("/albums/" <> Base.url_encode64("2024/link", padding: false)).status == 404

    assert fetch.("/albums/" <> Base.url_encode64("2024/../2024/10-11 <Trip>", padding: false)).status ==
             404

    assert detail.resp_body =~ "data-capture"
    assert detail.resp_body =~ "EXIF capture time"
    assert detail.resp_body =~ "data-sync disabled"
    assert detail.resp_body =~ "<button>Re-check</button>"
    alias MemoriesArchiver.Jobs
    parent = self()

    assert :ok =
             Jobs.start(album, fn report ->
               report.(%{stage: :check, current: 2, total: 5, file: "<name>.jpg"})
               send(parent, {:ready, self()})

               receive do
                 :finish -> {:ask, %{text: "Review"}, fn _, _ -> {:done, "done"} end}
               after
                 5000 -> {:error, "timeout"}
               end
             end)

    assert_receive {:ready, pid}, 1000
    path = "/albums/" <> Base.url_encode64(album, padding: false)

    try do
      running = fetch.(path).resp_body
      assert running =~ "<progress"
      assert running =~ "2 of 5"
      assert running =~ "&lt;name&gt;.jpg"

      assert Plug.Test.conn(:get, path <> "/progress")
             |> MemoriesArchiver.Endpoint.call([])
             |> Map.fetch!(:status) == 401

      File.rename!(dir, dir <> "-moved")

      try do
        response = fetch.(path <> "/progress")
        assert response.status == 200

        assert %{"current" => 2, "total" => 5, "file" => "<name>.jpg"} =
                 Jason.decode!(response.resp_body)
      after
        File.rename!(dir <> "-moved", dir)
      end
    after
      send(pid, :finish)
      monitor = Process.monitor(pid)
      assert_receive {:DOWN, ^monitor, _, _, _}
      for _ <- 1..100, Jobs.get(album).status == :running, do: Process.sleep(2)
      job = Jobs.get(album)
      review = fetch.(path).resp_body
      File.rename!(dir, dir <> "-moved")

      act = fn op, token ->
        MemoriesArchiver.Page.act(Plug.Test.conn(:post, path <> "/" <> op), %{
          "id" => id,
          "operation" => op,
          "token" => token
        })
      end

      try do
        for op <- ~w(answer check sync), do: assert(act.(op, job.token).status == 404)
        assert act.("cancel", "stale").status == 404
        assert Jobs.get(album).status == :ask
        assert Plug.Conn.get_resp_header(act.("cancel", job.token), "location") == ["/"]
        refute Jobs.get(album).status == :ask
      after
        Jobs.cancel(album, job.token)
      end

      assert review =~ "2 of 5"
      assert review =~ "Review required"
    end

    assert fetch.("/albums/" <> Base.url_encode64("../escape", padding: false)).status == 404
  end

  @tag :tmp_dir
  test "lists reuse directory snapshots but reread marks until explicitly refreshed", %{
    tmp_dir: tmp
  } do
    with_library(tmp, fn root ->
      File.mkdir_p!(Path.join(root, "2024/One"))
      assert fetch("/").resp_body =~ "2024/One"

      File.mkdir_p!(Path.join(root, "2024/Two"))
      refute fetch("/").resp_body =~ "2024/Two"
      refute fetch("/needs-checking-albums").resp_body =~ "2024/Two"

      Catalog.mark!(Catalog.db(), "2024/One", :checked)
      Catalog.mark!(Catalog.db(), "2024/One", :synced)
      assert fetch("/done-albums").resp_body =~ "2024/One"

      assert {:ok, _} = Catalog.refresh_albums(root, 2)
      assert fetch("/").resp_body =~ "2024/Two"
      assert fetch("/needs-checking-albums").resp_body =~ "2024/Two"
    end)
  end

  @tag :tmp_dir
  test "all library lists offer both scan controls with a global unchecked gate", %{
    tmp_dir: tmp
  } do
    with_library(tmp, fn root ->
      for name <- ["2024/Todo", "2025/Ready", "2026/Done"] do
        File.mkdir_p!(Path.join(root, name))
      end

      for name <- ["2025/Ready", "2026/Done"], do: Catalog.mark!(Catalog.db(), name, :checked)
      Catalog.mark!(Catalog.db(), "2026/Done", :synced)

      paths = [
        "/",
        "/needs-checking-albums",
        "/checked-but-not-synced-albums",
        "/done-albums"
      ]

      for path <- paths do
        body = fetch(path).resp_body
        assert body =~ "action='/scan-files'", path
        assert body =~ "<button>Scan files</button>", path
        assert body =~ "<button disabled>Scan library in Immich</button>", path
        assert body =~ "Finish checking all albums before scanning.", path
      end

      Catalog.mark!(Catalog.db(), "2024/Todo", :checked)

      for path <- paths do
        body = fetch(path).resp_body
        assert body =~ "<button>Scan library in Immich</button>", path
        refute body =~ "Finish checking all albums before scanning.", path
      end

      assert fetch("/?notice%5Bbad%5D=1").status == 200
    end)
  end

  @tag :tmp_dir
  test "scan files refreshes only directories and safely returns to the current list", %{
    tmp_dir: tmp
  } do
    with_library(tmp, fn root ->
      File.mkdir_p!(Path.join(root, "2024/One"))
      file = Path.join(root, "2024/One/one.jpg")
      File.write!(file, "unchanged")
      assert fetch("/needs-checking-albums").status == 200
      before = Catalog.flags(Catalog.db())
      File.mkdir_p!(Path.join(root, "2024/Two"))

      response =
        MemoriesArchiver.Page.scan_files(Plug.Test.conn(:post, "/scan-files"), %{
          "return_to" => "/needs-checking-albums",
          "page" => "2",
          "per_page" => "10"
        })

      location = hd(Plug.Conn.get_resp_header(response, "location"))
      uri = URI.parse(location)
      query = URI.decode_query(uri.query || "")
      assert uri.path == "/needs-checking-albums"
      assert query["page"] == "2"
      assert query["per_page"] == "10"
      assert query["notice"] =~ "refreshed"
      assert {:ok, ["2024/One", "2024/Two"]} = Catalog.cached_albums(root, 2)
      assert Catalog.flags(Catalog.db()) == before
      assert File.read!(file) == "unchanged"

      unsafe =
        MemoriesArchiver.Page.scan_files(Plug.Test.conn(:post, "/scan-files"), %{
          "return_to" => "https://outside.example",
          "page" => "2;invalid",
          "per_page" => %{"bad" => "1"}
        })

      unsafe_uri = unsafe |> Plug.Conn.get_resp_header("location") |> hd() |> URI.parse()
      assert unsafe_uri.path == "/"
      refute unsafe_uri.query =~ "outside"
      refute unsafe_uri.query =~ "invalid"

      File.rm_rf!(root)

      failed =
        MemoriesArchiver.Page.scan_files(Plug.Test.conn(:post, "/scan-files"), %{
          "return_to" => "/done-albums",
          "page" => "3",
          "per_page" => "20"
        })

      failed_location = hd(Plug.Conn.get_resp_header(failed, "location"))
      failed_query = failed_location |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
      assert failed_query["page"] == "3"
      assert failed_query["per_page"] == "20"

      assert failed_query["notice"] ==
               "Files scan failed: Could not scan files. Check that the Memories folder is available and readable."

      refute failed_query["notice"] =~ root
      assert {:ok, ["2024/One", "2024/Two"]} = Catalog.cached_albums(root, 2)
    end)
  end

  @tag :tmp_dir
  test "library scan forces discovery and reevaluates marks before Immich", %{tmp_dir: tmp} do
    with_library(tmp, fn root ->
      File.mkdir_p!(Path.join(root, "2024/Existing"))
      Catalog.mark!(Catalog.db(), "2024/Existing", :checked)
      Catalog.mark!(Catalog.db(), "2024/Existing", :synced)
      assert fetch("/").status == 200

      File.mkdir_p!(Path.join(root, "2024/New"))
      response = MemoriesArchiver.Page.scan(Plug.Test.conn(:post, "/scan"), %{})
      location = hd(Plug.Conn.get_resp_header(response, "location"))
      assert location =~ "unchecked"
      assert {:ok, ["2024/Existing", "2024/New"]} = Catalog.cached_albums(root, 2)

      Catalog.mark!(Catalog.db(), "2024/New", :checked)
      Catalog.uncheck!(Catalog.db(), "2024/Existing")

      marked =
        MemoriesArchiver.Page.scan(Plug.Test.conn(:post, "/scan"), %{})

      assert hd(Plug.Conn.get_resp_header(marked, "location")) =~ "unchecked"
    end)
  end

  @tag :tmp_dir
  test "library scan rejects a symlink root without calling Immich", %{tmp_dir: tmp} do
    with_library(tmp, fn root ->
      album = "2024/Existing"
      File.mkdir_p!(Path.join(root, album))
      Catalog.mark!(Catalog.db(), album, :checked)
      Catalog.mark!(Catalog.db(), album, :synced)
      assert {:ok, [^album]} = Catalog.cached_albums(root, 2)

      target = Path.join(tmp, "target")
      File.mkdir_p!(target)
      File.rm_rf!(root)
      File.ln_s!(target, root)

      previous_url = System.get_env("IMMICH_URL")
      System.delete_env("IMMICH_URL")

      on_exit(fn ->
        if previous_url,
          do: System.put_env("IMMICH_URL", previous_url),
          else: System.delete_env("IMMICH_URL")
      end)

      response = MemoriesArchiver.Page.scan(Plug.Test.conn(:post, "/scan"), %{})
      location = hd(Plug.Conn.get_resp_header(response, "location"))

      notice =
        location
        |> URI.parse()
        |> Map.fetch!(:query)
        |> URI.decode_query()
        |> Map.fetch!("notice")

      assert notice ==
               "Scan failed: Could not scan files. Check that the Memories folder is available and readable."

      refute notice =~ "Immich"
    end)
  end

  @tag :tmp_dir
  test "cached missing albums offer recovery without opening invalid writes", %{tmp_dir: tmp} do
    with_library(tmp, fn root ->
      album = "2024/Gone"
      dir = Path.join(root, album)
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "one.jpg"), "unchanged")
      assert fetch("/").status == 200
      id = Base.url_encode64(album, padding: false)
      path = "/albums/" <> id
      File.rm_rf!(dir)
      assert {:ok, []} = Catalog.refresh_albums(root, 2)

      missing = fetch(path)
      assert missing.status == 404
      assert missing.resp_body =~ "<style>"
      assert missing.resp_body =~ "Scan files"
      assert missing.resp_body =~ "action='/scan-files'"
      assert missing.resp_body =~ "<form method='get' action='/'"
      assert missing.resp_body =~ "Return to albums</button>"

      assert MemoriesArchiver.Page.act(Plug.Test.conn(:post, path <> "/check"), %{
               "id" => id,
               "operation" => "check"
             }).status == 404

      assert MemoriesArchiver.Page.edit_date(Plug.Test.conn(:post, path <> "/date"), %{
               "id" => id,
               "file" => Base.url_encode64("one.jpg", padding: false),
               "previous" => "",
               "value" => "2024-01-01T00:00"
             }).status == 404

      assert fetch("/albums/" <> Base.url_encode64("not-cached", padding: false)).status == 404

      outside = Path.join(tmp, "outside")
      File.mkdir_p!(outside)
      File.ln_s!(outside, dir)
      symlink = fetch(path)
      assert symlink.status == 404
      refute symlink.resp_body =~ "action='/scan-files'"
    end)
  end

  @tag :tmp_dir
  test "missing album recovery never follows symlink ancestors", %{tmp_dir: tmp} do
    with_library(tmp, fn root ->
      album = "2024/Gone"
      dir = Path.join(root, album)
      File.mkdir_p!(dir)
      assert fetch("/").status == 200

      outside = Path.join(tmp, "outside")
      File.mkdir_p!(outside)
      File.rm_rf!(Path.join(root, "2024"))
      File.ln_s!(outside, Path.join(root, "2024"))

      response = fetch("/albums/" <> Base.url_encode64(album, padding: false))
      assert response.status == 404
      refute response.resp_body =~ "action='/scan-files'"
    end)
  end

  @tag :tmp_dir
  test "cold discovery errors are visible and the next list request retries", %{tmp_dir: tmp} do
    with_library(tmp, fn root ->
      File.rm_rf!(root)
      failed = fetch("/")
      assert failed.status == 503
      assert failed.resp_body =~ "Could not scan files"
      assert failed.resp_body =~ "action='/scan-files'"

      File.mkdir_p!(Path.join(root, "2024/Retry"))
      retry = fetch("/")
      assert retry.status == 200
      assert retry.resp_body =~ "2024/Retry"
    end)
  end

  @tag :tmp_dir
  test "runtime album limit override controls home and category requests", %{tmp_dir: tmp} do
    with_library(tmp, fn root ->
      for i <- 0..5, do: File.mkdir_p!(Path.join(root, "2024/Todo#{i}"))

      System.put_env("ARCHIVE_ALBUMS_PER_PAGE", "2")

      home = fetch("/").resp_body
      assert row_count(group(home, "unchecked")) == 2
      assert home =~ "Needs checking · 6"
      refute home =~ "2024/Todo2"

      category = fetch("/needs-checking-albums").resp_body
      assert category =~ "Page 1 of 3"
      assert row_count(category) == 2
      assert category =~ "href='/needs-checking-albums?page=2&amp;per_page=2'"

      adjustable = fetch("/needs-checking-albums?per_page=3").resp_body
      assert adjustable =~ "Page 1 of 2"
      assert row_count(adjustable) == 3

      invalid = fetch("/needs-checking-albums?per_page=201").resp_body
      assert invalid =~ "Page 1 of 3"
      assert row_count(invalid) == 2
      assert invalid =~ "min='1' max='200' value='2'"

      System.put_env("ARCHIVE_ALBUMS_PER_PAGE", "3")
      changed = fetch("/needs-checking-albums").resp_body
      assert changed =~ "Page 1 of 2"
      assert row_count(changed) == 3
    end)
  end

  @tag :tmp_dir
  test "home excerpts each group after 20 without losing totals or workflow state", %{
    tmp_dir: tmp
  } do
    with_library(tmp, fn root ->
      for {year, label} <- [{"2024", "Todo"}, {"2025", "Ready"}, {"2026", "Done"}],
          i <- 0..20 do
        name = "#{year}/#{label}#{String.pad_leading(to_string(i), 2, "0")}"
        File.mkdir_p!(Path.join(root, name))

        if label in ["Ready", "Done"], do: Catalog.mark!(Catalog.db(), name, :checked)
        if label == "Done", do: Catalog.mark!(Catalog.db(), name, :synced)
      end

      home = fetch("/").resp_body

      for {class, title} <- [
            {"unchecked", "Needs checking · 21"},
            {"ready", "Checked · Not synced · 21"},
            {"done", "Done · 21"}
          ] do
        excerpt = group(home, class)
        assert excerpt =~ title
        assert row_count(excerpt) == 20
      end

      assert more_count(home) == 3
      assert home =~ "href='/needs-checking-albums'"
      assert home =~ "href='/checked-but-not-synced-albums'"
      assert home =~ "href='/done-albums'"
      refute home =~ "2024/Todo20"
      refute home =~ "2025/Ready20"
      refute home =~ "2026/Done20"
      assert group(home, "unchecked") =~ ~r/Todo00.*Todo19/s
      assert group(home, "unchecked") =~ "EXIF: Not checked"
      assert group(home, "ready") =~ "EXIF: Checked"
      assert group(home, "ready") =~ "Immich: Not synced"
      assert group(home, "done") =~ "Immich: Synced"
      assert home =~ "<button disabled>Scan library in Immich</button>"

      for name <- ["2024/Todo20", "2025/Ready20", "2026/Done20"],
          do: File.rmdir!(Path.join(root, name))

      assert {:ok, _} = Catalog.refresh_albums(root, 2)
      exact = fetch("/").resp_body
      assert more_count(exact) == 0
      assert exact =~ "Needs checking · 20"
      assert exact =~ "Checked · Not synced · 20"
      assert exact =~ "Done · 20"

      Catalog.albums(root, 2)
      |> Enum.each(fn name ->
        Catalog.mark!(Catalog.db(), name, :checked)
        Catalog.mark!(Catalog.db(), name, :synced)
      end)

      complete = fetch("/").resp_body
      assert complete =~ "<div class='done complete'><h2>All albums checked and synced · 60</h2>"
      assert row_count(group(complete, "done")) == 20
      assert more_count(complete) == 1
      refute complete =~ "2025/Ready00"
      refute complete =~ "2026/Done00"
      assert group(complete, "done") =~ "EXIF: Checked"
      assert group(complete, "done") =~ "Immich: Synced"
      assert complete =~ "<button>Scan library in Immich</button>"
    end)
  end

  @tag :tmp_dir
  test "category routes paginate only their own albums and normalize GET parameters", %{
    tmp_dir: tmp
  } do
    with_library(tmp, fn root ->
      for i <- 0..50 do
        name = "2024/Todo#{String.pad_leading(to_string(i), 2, "0")}"
        File.mkdir_p!(Path.join(root, name))
      end

      File.mkdir_p!(Path.join(root, "2025/Ready"))
      Catalog.mark!(Catalog.db(), "2025/Ready", :checked)

      first = fetch("/needs-checking-albums")
      assert first.status == 200
      assert_top_nav(first.resp_body)
      assert first.resp_body =~ "Needs checking · 51"
      assert first.resp_body =~ "Page 1 of 2"
      assert row_count(first.resp_body) == 50
      assert first.resp_body =~ "2024/Todo00"
      assert first.resp_body =~ "2024/Todo49"
      refute first.resp_body =~ "2024/Todo50"
      refute first.resp_body =~ "2025/Ready"

      assert first.resp_body =~
               "href='/needs-checking-albums?page=2&amp;per_page=50'"

      second = fetch("/needs-checking-albums?page=2&per_page=50").resp_body
      assert second =~ "Page 2 of 2"
      assert row_count(second) == 1
      assert second =~ "2024/Todo50"
      refute second =~ "2024/Todo49"
      assert second =~ "href='/needs-checking-albums?page=1&amp;per_page=50'"
      refute second =~ "class='next'"

      adjustable = fetch("/needs-checking-albums?page=2&per_page=10").resp_body
      assert adjustable =~ "Page 2 of 6"
      assert row_count(adjustable) == 10
      assert adjustable =~ "2024/Todo10"
      assert adjustable =~ "2024/Todo19"
      refute adjustable =~ "2024/Todo09"
      refute adjustable =~ "2024/Todo20"
      assert adjustable =~ "href='/needs-checking-albums?page=1&amp;per_page=10'"
      assert adjustable =~ "href='/needs-checking-albums?page=3&amp;per_page=10'"
      assert adjustable =~ "<form method='get' action='/needs-checking-albums' class='per-page'>"
      assert adjustable =~ "name='per_page'"
      assert adjustable =~ "min='1' max='200' value='10'"

      clamped = fetch("/needs-checking-albums?page=999&per_page=50").resp_body
      assert clamped =~ "Page 2 of 2"
      assert row_count(clamped) == 1
      assert clamped =~ "2024/Todo50"

      for query <- [
            "page=-2",
            "page=0",
            "page=nope",
            "page=",
            "page%5Bbad%5D=1",
            "per_page=0",
            "per_page=201",
            "per_page=nope",
            "per_page%5Bbad%5D=1",
            "notice%5Bbad%5D=1"
          ] do
        response = fetch("/needs-checking-albums?#{query}").resp_body
        assert response =~ "Page 1 of 2", query
        assert row_count(response) == 50, query
      end

      one = fetch("/needs-checking-albums?page=2&per_page=1").resp_body
      assert one =~ "Page 2 of 51"
      assert row_count(one) == 1
      assert one =~ "2024/Todo01"

      all = fetch("/needs-checking-albums?per_page=200").resp_body
      assert all =~ "Page 1 of 1"
      assert row_count(all) == 51

      ready = fetch("/checked-but-not-synced-albums").resp_body
      assert ready =~ "Checked · Not synced · 1"
      assert row_count(ready) == 1
      assert ready =~ "2025/Ready"
      refute ready =~ "2024/Todo00"

      empty = fetch("/done-albums?page=999&per_page=20").resp_body
      assert empty =~ "Done · 0"
      assert empty =~ "Page 1 of 1"
      assert row_count(empty) == 0
      refute empty =~ "class='previous'"
      refute empty =~ "class='next'"

      Catalog.mark!(Catalog.db(), "2025/Ready", :synced)
      done = fetch("/done-albums").resp_body
      assert done =~ "Done · 1"
      assert row_count(done) == 1
      assert done =~ "2025/Ready"
      refute done =~ "2024/Todo00"
    end)
  end

  defp assert_top_nav(body) do
    assert body =~ "<a href='/' aria-label='MemoriesArchiver — all albums'>"
    assert body =~ "MemoriesArchiver — all albums</a>"
    assert body =~ "<a href='/needs-checking-albums'>Needs checking albums</a>"

    assert body =~
             "<a href='/checked-but-not-synced-albums'>Checked but not synced albums</a>"

    assert body =~ "<a href='/done-albums'>Done albums</a>"
  end

  defp with_library(tmp, fun) do
    root = Path.join(tmp, "photos")
    File.mkdir_p!(root)

    vars = %{
      "MEMORIES" => root,
      "ARCHIVE_DB_PATH" => Path.join(tmp, "db"),
      "ARCHIVE_AUTH" => "basic",
      "ARCHIVE_PASSWORD" => "fixture"
    }

    previous = Map.take(System.get_env(), Map.keys(vars))
    System.put_env(vars)

    on_exit(fn ->
      Enum.each(Map.keys(vars), fn key ->
        case Map.fetch(previous, key) do
          {:ok, value} -> System.put_env(key, value)
          :error -> System.delete_env(key)
        end
      end)
    end)

    Catalog.setup()
    fun.(root)
  end

  defp fetch(path) do
    Plug.Test.conn(:get, path)
    |> Plug.Conn.put_req_header("authorization", "Basic " <> Base.encode64("leo:fixture"))
    |> MemoriesArchiver.Endpoint.call([])
  end

  defp group(body, class) do
    [group] =
      Regex.run(~r/<div class='#{class}[^']*'>(.*?)<\/div>/s, body, capture: :all_but_first)

    group
  end

  defp row_count(group), do: length(Regex.scan(~r/<li class='row'>/, group))
  defp more_count(body), do: length(Regex.scan(~r/>More<\/a>/, body))
end
