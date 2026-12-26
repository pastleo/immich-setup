import Config

config :archive, Archive.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  server: false,
  render_errors: [formats: [html: Archive.ErrorHTML], layout: false]

config :phoenix, :json_library, Jason
