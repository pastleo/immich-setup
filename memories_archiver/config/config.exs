import Config

config :memories_archiver, MemoriesArchiver.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  server: false,
  render_errors: [formats: [html: MemoriesArchiver.ErrorHTML], layout: false]

config :phoenix, :json_library, Jason

if config_env() == :dev do
  config :memories_archiver, MemoriesArchiver.Endpoint,
    code_reloader: true,
    debug_errors: false,
    http: [ip: {127, 0, 0, 1}, port: 8884]

  config :logger, level: :info
end

if config_env() == :test do
  config :memories_archiver, MemoriesArchiver.Endpoint,
    secret_key_base: String.duplicate("test-only-", 8)
end
