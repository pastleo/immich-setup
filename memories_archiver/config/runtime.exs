import Config

if config_env() == :prod or (config_env() == :dev and System.get_env("MEMORIES") != nil) do
  {:ok, ip} = :inet.parse_address(String.to_charlist(System.get_env("ARCHIVE_BIND", "127.0.0.1")))

  config :memories_archiver, MemoriesArchiver.Endpoint,
    server: config_env() == :prod or Application.get_env(:phoenix, :serve_endpoints, false),
    http: [ip: ip, port: String.to_integer(System.get_env("PORT", "8884"))],
    secret_key_base: System.fetch_env!("SECRET_KEY_BASE")

  case System.get_env("ARCHIVE_AUTH", "basic") do
    "basic" -> true = byte_size(System.fetch_env!("ARCHIVE_PASSWORD")) > 0
    "oauth2-proxy" when ip == {127, 0, 0, 1} -> :ok
    "oauth2-proxy" -> raise "oauth2-proxy requires ARCHIVE_BIND=127.0.0.1"
    _ -> raise "ARCHIVE_AUTH must be basic or oauth2-proxy"
  end

  for k <- ~w(IMMICH_URL IMMICH_KEY LIBRARY_ID MEMORIES),
      do: true = byte_size(System.fetch_env!(k)) > 0
end
