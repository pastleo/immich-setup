defmodule MemoriesArchiver.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    if System.get_env("MEMORIES"), do: MemoriesArchiver.Catalog.setup()

    children = [
      {Task.Supervisor, name: MemoriesArchiver.Tasks},
      MemoriesArchiver.Jobs,
      MemoriesArchiver.Endpoint
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: MemoriesArchiver.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
