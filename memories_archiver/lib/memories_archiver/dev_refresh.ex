if Application.compile_env(:memories_archiver, [MemoriesArchiver.Endpoint, :code_reloader], false) do
  defmodule MemoriesArchiver.DevRefresh do
    @moduledoc "Refresh idle tabs after Phoenix recompiles application modules."

    def revision do
      Application.spec(:memories_archiver, :modules)
      |> Enum.map(fn mod -> {mod, mod.module_info(:md5)} end)
      |> :erlang.phash2()
      |> Integer.to_string()
    end

    def script do
      """
      <script>
      async function checkRevision() {
        if (!document.hidden && !document.querySelector('[name=answer], progress, .date-editor')) {
          try {
            const r = await fetch('/__dev/revision', {cache:'no-store', signal:AbortSignal.timeout(8000)});
            if (r.ok && (await r.text()) !== '#{revision()}') return location.reload();
          } catch { /* Retry after the server comes back. */ }
        }
        setTimeout(checkRevision, 2000);
      }
      window.addEventListener('load', () => setTimeout(checkRevision, 2000));
      </script>
      """
    end
  end
end
