defmodule MemoriesArchiverTest do
  use ExUnit.Case

  test "sync needs an idle library and complete matches" do
    refute MemoriesArchiver.ready?(%{busy: true, plan: %{"trip" => ["id"]}})
    refute MemoriesArchiver.ready?(%{busy: false, plan: %{"trip" => [nil]}})
    refute MemoriesArchiver.ready?(%{busy: false, plan: %{}})
    assert MemoriesArchiver.ready?(%{busy: false, plan: %{"trip" => ["id"]}})
  end

  test "match by exact library path, including nested files, without adding strangers" do
    a = "2026/12-23 Demo/sub/a.jpg"

    assert MemoriesArchiver.plan([a, "2026/12-23 Demo/b.jpg"], [
             %{"originalPath" => "/external/" <> a, "id" => "1"},
             %{"originalPath" => "/other/" <> a, "id" => "2"}
           ]) == %{"2026/12-23 Demo" => ["1", nil]}
  end
end
