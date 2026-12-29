defmodule MemoriesArchiver.Jobs do
  @moduledoc "Serializes writes across overlapping albums. Prompt tokens are single-use."
  use GenServer
  def start_link(_), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)
  @impl true
  def init(s), do: {:ok, s}
  def get(k), do: GenServer.call(__MODULE__, {:get, k})
  def start(k, f), do: start(k, fn -> :ok end, f)
  def start(k, prepare, f), do: GenServer.call(__MODULE__, {:start, k, prepare, f}, 15000)

  def exclusive_scan(fun) do
    case GenServer.call(__MODULE__, :reserve_scan) do
      :busy ->
        :busy

      :ok ->
        try do
          fun.()
        after
          GenServer.call(__MODULE__, :release_scan)
        end
    end
  end

  defp busy?(s), do: Enum.any?(s, fn {_, j} -> j.status in [:ask, :running] end)
  def answer(k, t, a), do: GenServer.call(__MODULE__, {:answer, k, t, a})
  def cancel(k, t), do: GenServer.call(__MODULE__, {:cancel, k, t})

  @impl true
  def handle_call({:get, k}, _, s),
    do: {:reply, Map.drop(Map.get(s, k, %{status: :idle}), [:next, :ref]), s}

  def handle_call(:reserve_scan, {pid, _}, s) do
    if busy?(s),
      do: {:reply, :busy, s},
      else: {:reply, :ok, Map.put(s, :scan, %{status: :running, ref: Process.monitor(pid)})}
  end

  def handle_call(:release_scan, _, s) do
    Process.demonitor(s.scan.ref, [:flush])
    {:reply, :ok, Map.delete(s, :scan)}
  end

  def handle_call({:start, k, prepare, f}, _, s) do
    with false <- busy?(s), :ok <- prepare.() do
      launch(k, f, s)
    else
      true -> {:reply, :busy, s}
      reason -> {:reply, reason, s}
    end
  rescue
    RuntimeError -> {:reply, :ledger_error, s}
  end

  def handle_call({:answer, k, t, a}, _, s) do
    case s[k] do
      %{status: :ask, token: ^t, next: f} -> launch(k, fn report -> f.(a, report) end, s)
      _ -> {:reply, :stale, s}
    end
  end

  def handle_call({:cancel, k, t}, _, s) do
    case s[k] do
      %{status: :ask, token: ^t} -> {:reply, :ok, Map.delete(s, k)}
      _ -> {:reply, :stale, s}
    end
  end

  defp launch(k, f, s) do
    server = self()

    task =
      Task.Supervisor.async_nolink(MemoriesArchiver.Tasks, fn ->
        f.(fn msg -> send(server, {:progress, k, msg}) end)
      end)

    previous = get_in(s, [k, :progress])
    job = %{status: :running, ref: task.ref, progress: previous}
    {:reply, :ok, Map.put(s, k, job)}
  end

  @impl true
  def handle_info({:progress, k, progress}, s),
    do: {:noreply, put_in(s, [k, :progress], progress)}

  def handle_info({ref, result}, s) when is_reference(ref) do
    Process.demonitor(ref, [:flush])

    replace(
      ref,
      s,
      case result do
        {:ask, p, f} ->
          %{
            status: :ask,
            prompt: p,
            next: f,
            token: Base.url_encode64(:crypto.strong_rand_bytes(18))
          }

        {:done, msg} ->
          %{status: :done, message: msg}

        {:error, msg} ->
          %{status: :error, message: msg}
      end
    )
  end

  def handle_info({:DOWN, ref, :process, _, _}, s),
    do:
      replace(ref, s, %{
        status: :error,
        message: "Operation interrupted. Check service logs before retrying."
      })

  defp replace(ref, s, job) do
    case Enum.find(s, fn {_, j} -> j[:ref] == ref end) do
      {k, old} ->
        job = if job.status == :ask, do: Map.put(job, :progress, old.progress), else: job
        {:noreply, Map.put(s, k, job)}

      nil ->
        {:noreply, s}
    end
  end
end
