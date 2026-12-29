import Config

if config_env() == :prod or (config_env() == :dev and System.get_env("MEMORIES") != nil) do
  {:ok, ip} = :inet.parse_address(String.to_charlist(System.get_env("ARCHIVE_BIND", "127.0.0.1")))

  config :memories_archiver, MemoriesArchiver.Endpoint,
    server: config_env() == :prod or Application.get_env(:phoenix, :serve_endpoints, false),
    http: [ip: ip, port: String.to_integer(System.get_env("PORT", "8884"))],
    secret_key_base: System.fetch_env!("SECRET_KEY_BASE")

  for k <- ~w(ARCHIVE_PASSWORD IMMICH_URL IMMICH_KEY LIBRARY_ID MEMORIES),
      do: true = byte_size(System.fetch_env!(k)) > 0
end
