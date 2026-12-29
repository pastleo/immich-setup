defmodule MemoriesArchiverPagesTest do
  use ExUnit.Case
  alias MemoriesArchiver.Catalog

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
    Catalog.mark!(Catalog.db(), "2000/Done", :checked)
    Catalog.mark!(Catalog.db(), "2000/Done", :synced)
    Catalog.mark!(Catalog.db(), "2025/Ready", :checked)
    assert fetch.("/").resp_body =~ ~r/2025\/Ready.*2001\/Todo.*Done · 1.*2000\/Done/s
    home = fetch.("/")
    assert home.status == 200
    assert Catalog.album?(root, album, 2)
    assert home.resp_body =~ "MemoriesArchiver"
    assert home.resp_body =~ "&lt;Trip&gt;"
    assert home.resp_body =~ "Checked"
    detail = fetch.("/albums/" <> Base.url_encode64(album, padding: false))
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
end
