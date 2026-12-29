defmodule JobsTest do
  use ExUnit.Case
  alias MemoriesArchiver.Jobs

  test "stale answers cannot approve the next photo" do
    id = make_ref()

    f = fn _report ->
      {:ask, "first", fn _, _ -> {:ask, "second", fn _, _ -> {:done, "done"} end} end}
    end

    assert :ok = Jobs.start(id, f)
    wait(id, :ask)
    first = Jobs.get(id).token
    assert :ok = Jobs.answer(id, first, "yes")
    wait(id, :ask)
    assert :stale = Jobs.answer(id, first, "yes")
    assert :ok = Jobs.answer(id, Jobs.get(id).token, "yes")
    wait(id, :done)
  end

  defp wait(id, status, n \\ 100)
  defp wait(_, _, 0), do: flunk("job did not reach expected state")

  defp wait(id, status, n) do
    unless Jobs.get(id).status == status do
      Process.sleep(10)
      wait(id, status, n - 1)
    end
  end
end
