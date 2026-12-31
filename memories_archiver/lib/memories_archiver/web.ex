defmodule MemoriesArchiver.ErrorHTML do
  def render(template, _), do: Phoenix.Controller.status_message_from_template(template)
end

defmodule MemoriesArchiver.Router do
  use Phoenix.Router
  import Phoenix.Controller

  pipeline :browser do
    plug(:fetch_session)
    plug(:protect_from_forgery)
    plug(:put_secure_browser_headers)
  end

  scope "/" do
    pipe_through(:browser)
    get("/", MemoriesArchiver.Page, :show)
    get("/needs-checking-albums", MemoriesArchiver.Page, :needs_checking)
    get("/checked-but-not-synced-albums", MemoriesArchiver.Page, :checked_not_synced)
    get("/done-albums", MemoriesArchiver.Page, :done)
    post("/scan", MemoriesArchiver.Page, :scan)
    post("/scan-files", MemoriesArchiver.Page, :scan_files)
    get("/albums/:id/progress", MemoriesArchiver.Page, :status)
    get("/albums/:id", MemoriesArchiver.Page, :album)
    post("/albums/:id/presence", MemoriesArchiver.Page, :presence)
    post("/albums/:id/date", MemoriesArchiver.Page, :edit_date)
    post("/albums/:id/dates", MemoriesArchiver.Page, :dates)
    post("/albums/:id/:operation", MemoriesArchiver.Page, :act)
  end
end

defmodule MemoriesArchiver.Endpoint do
  use Phoenix.Endpoint, otp_app: :memories_archiver
  plug(:auth)

  if code_reloading? do
    plug(Phoenix.CodeReloader)
    plug(:dev_revision)

    defp dev_revision(%{method: "GET", request_path: "/__dev/revision"} = conn, _) do
      conn
      |> put_resp_header("cache-control", "no-store")
      |> send_resp(200, MemoriesArchiver.DevRefresh.revision())
      |> halt()
    end

    defp dev_revision(conn, _), do: conn
  end

  plug(Plug.Parsers, parsers: [:urlencoded], length: 4096)

  plug(Plug.Session,
    store: :cookie,
    key: "_memories_archiver",
    signing_salt: "memories_archiver-session",
    same_site: "Strict"
  )

  plug(MemoriesArchiver.Router)

  defp auth(conn, _) do
    case System.get_env("ARCHIVE_AUTH", "basic") do
      "basic" ->
        Plug.BasicAuth.basic_auth(conn,
          username: "leo",
          password: System.fetch_env!("ARCHIVE_PASSWORD")
        )

      "oauth2-proxy" ->
        # Trust only the proxy sharing our private loopback, never forwarded IPs.
        with {127, 0, 0, 1} <- conn.remote_ip,
             [email] <- get_req_header(conn, "x-forwarded-email"),
             true <- String.trim(email) != "" do
          conn
        else
          _ -> conn |> send_resp(403, "Forbidden") |> halt()
        end
    end
  end
end
