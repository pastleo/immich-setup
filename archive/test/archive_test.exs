defmodule ArchiveTest do
  use ExUnit.Case

  test "sync needs an idle library and complete matches" do
    refute Archive.ready?(%{busy: true, plan: %{"trip" => ["id"]}})
    refute Archive.ready?(%{busy: false, plan: %{"trip" => [nil]}})
    refute Archive.ready?(%{busy: false, plan: %{}})
    assert Archive.ready?(%{busy: false, plan: %{"trip" => ["id"]}})
  end

  test "match by exact library path, including nested files, without adding strangers" do
    a = "2026/12-23 Demo/sub/a.jpg"

    assert Archive.plan([a, "2026/12-23 Demo/b.jpg"], [
             %{"originalPath" => "/external/" <> a, "id" => "1"},
             %{"originalPath" => "/other/" <> a, "id" => "2"}
           ]) == %{"2026/12-23 Demo" => ["1", nil]}
  end
end
