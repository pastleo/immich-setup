defmodule Archive.ErrorHTML do
  def render(template, _), do: Phoenix.Controller.status_message_from_template(template)
end

defmodule Archive.Page do
  use Phoenix.Controller, formats: [:html], layouts: []
  defp esc(s), do: s |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  def show(conn, params) do
    s = Archive.inspect_library()
    ready = Archive.ready?(s)
    token = Plug.CSRFProtection.get_csrf_token()
    issues = Enum.count(s.dates, fn {_, v} -> v != :ok end)

    files =
      Enum.sort(s.dates)
      |> Enum.map_join(fn {name, status} ->
        "<li><span>#{esc(name)}</span><b class='#{status}'>#{status}</b></li>"
      end)

    albums =
      Enum.sort(s.plan)
      |> Enum.map_join(fn {name, ids} ->
        a = Enum.find(s.albums, &(&1["albumName"] == name))
        text = if a, do: "#{a["assetCount"]} in album", else: "New album"

        "<li><span>#{esc(name)}<small>#{Enum.count(ids, & &1)} / #{length(ids)} indexed</small></span><strong>#{text}</strong></li>"
      end)

    msg =
      %{
        "scan" => "Scan requested. Refresh to check progress.",
        "sync" => "Album membership verified.",
        "error" => "Action incomplete. Refresh and check the staging logs."
      }[params["status"]]

    html(conn, """
    <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Memories • Archive</title>
    <style>*{box-sizing:border-box}body{background:#f5f4ed;color:#183e36;font:16px/1.5 system-ui;margin:auto;padding:clamp(16px,5vw,52px);max-width:940px}header,li,nav{display:flex;align-items:center;justify-content:space-between;gap:14px}header{font-size:13px;letter-spacing:1px}a{color:inherit}h1{font:normal clamp(42px,8vw,76px) Georgia;margin:30px 0 6px}section{padding:24px;background:white;border-radius:16px;margin:18px 0;border:1px solid #e4e4dd}h2{font-size:19px;margin:0}small{display:block;color:#557269}ul{padding:0;margin-bottom:0}li{border-top:1px solid #eee;padding:12px 0;overflow-wrap:anywhere}b,strong{font-size:13px;flex-shrink:0}b{color:#9b5110;background:#fff2d8;border-radius:20px;padding:4px 12px}.ok{color:#216152;background:#e1f4ed}button{background:#175c4f;border:none;color:white;font:inherit;padding:10px 16px;border-radius:10px;cursor:pointer}button:disabled{background:#677976;cursor:default}nav{flex-wrap:wrap}aside{background:#dcece5;padding:12px;border-radius:8px}</style>
    <header>GREENHOUSE / STAGING <a href="#{esc(System.fetch_env!("IMMICH_URL"))}">Open Immich ↗</a></header>
    <h1>Memories</h1>#{map_size(s.dates)} files · #{map_size(s.plan)} folders · #{issues} dates to review
    #{if msg, do: "<aside>#{msg}</aside>", else: ""}
    <section><h2>01　Capture dates</h2><small>Read-only check against YYYY/MM-DD. Originals stay untouched.</small><ul>#{files}</ul></section>
    <section><nav><h2>02　External library</h2><a href="/">Refresh</a><form method="post" action="/scan"><input type="hidden" name="_csrf_token" value="#{token}"><button>Scan in Immich</button></form></nav>#{if s.busy, do: "Processing…", else: "Indexing queues idle"}</section>
    <section data-ready="#{ready}"><nav><h2>03　Folder albums</h2><form method="post" action="/sync"><input type="hidden" name="_csrf_token" value="#{token}"><button #{unless ready, do: "disabled"}>Sync albums</button></form></nav><small>Adds missing photos only. Date warnings do not block sync.</small><ul>#{albums}</ul></section></html>
    """)
  end

  def scan(conn, _), do: perform(conn, "scan", &Archive.scan/0)
  def sync(conn, _), do: perform(conn, "sync", &Archive.sync/0)

  defp perform(conn, name, fun) do
    :global.trans({Archive, self()}, fun)
    redirect(conn, to: "/?status=" <> name)
  rescue
    e ->
      require Logger
      Logger.error("#{name} failed: #{inspect(e.__struct__)}")
      redirect(conn, to: "/?status=error")
  end
end

defmodule Archive.Router do
  use Phoenix.Router
  import Phoenix.Controller

  pipeline :browser do
    plug(:fetch_session)
    plug(:protect_from_forgery)
    plug(:put_secure_browser_headers)
  end

  scope "/" do
    pipe_through(:browser)
    get("/", Archive.Page, :show)
    post("/scan", Archive.Page, :scan)
    post("/sync", Archive.Page, :sync)
  end
end

defmodule Archive.Endpoint do
  use Phoenix.Endpoint, otp_app: :archive
  plug(:auth)
  plug(Plug.Parsers, parsers: [:urlencoded], length: 4096)

  plug(Plug.Session,
    store: :cookie,
    key: "_archive",
    signing_salt: "archive-session",
    same_site: "Strict"
  )

  plug(Archive.Router)

  defp auth(conn, _),
    do:
      Plug.BasicAuth.basic_auth(conn,
        username: "leo",
        password: System.fetch_env!("ARCHIVE_PASSWORD")
      )
end
