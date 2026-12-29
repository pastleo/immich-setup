defmodule StagingTest do
  use ExUnit.Case
  @moduletag :staging
  test "inspect staging album and flag undated media" do
    state = MemoriesArchiver.inspect_library()
    assert Map.has_key?(state.plan, "2026/12-23 Demo")
    assert state.dates["2026/12-23 Demo/coffee.png"] == :ok
    assert state.dates["2026/12-23 Demo/chelsea.png"] == :mismatch
    assert state.dates["2026/12-23 Demo/Astronaut.png"] == :missing
  end
end
