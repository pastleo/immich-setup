defmodule CatalogTest do
  use ExUnit.Case, async: true
  alias MemoriesArchiver.Catalog
  @tag :tmp_dir
  test "nested sync folders, legacy markers and durable independent flags", %{tmp_dir: tmp} do
    root = Path.join(tmp, "photos")
    name = "2024/05-06 Leo's trip"
    File.mkdir_p!(Path.join([root, name, "Day 1"]))
    File.ln_s!(tmp, Path.join(root, "outside"))
    assert Catalog.albums(root, 2) == [name, name <> "/Day 1"]
    db = Path.join(tmp, "state/db")
    legacy = Path.join(tmp, "checked")
    File.write!(legacy, name <> "\n")
    Catalog.init!(db, legacy, nil)
    assert Catalog.flags(db) == %{name => [:checked]}
    Catalog.mark!(db, name, :synced)
    Catalog.init!(db, legacy, nil)
    assert Catalog.flags(db)[name] == [:checked, :synced]
  end

  @tag :tmp_dir
  test "rechecking survives marker import and clears nested checks only", %{tmp_dir: tmp} do
    db = Path.join(tmp, "db")
    file = Path.join(tmp, "legacy")
    File.write!(file, "old/trip\nold/trip/sub\nold/trip2\n")
    Catalog.init!(db, file, nil)
    Catalog.mark!(db, "old/trip", :synced)
    Catalog.uncheck!(db, "old/trip")
    Catalog.init!(db, file, nil)
    assert Catalog.flags(db) == %{"old/trip" => [:synced], "old/trip2" => [:checked]}
  end
end
