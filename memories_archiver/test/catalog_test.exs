defmodule CatalogTest do
  use ExUnit.Case, async: false
  alias MemoriesArchiver.Catalog

  @tag :tmp_dir
  test "albums uses literal GNU find arguments and preserves NUL-delimited names", %{tmp_dir: tmp} do
    root = Path.join(tmp, "photos")
    File.mkdir_p!(root)

    args =
      fake_find(tmp, ~S|z/last\000a b/album\000line\nbreak/album\000dollar;$()[]/album\000|, 0)

    assert Catalog.albums(root, 2) ==
             Enum.sort(["z/last", "a b/album", "line\nbreak/album", "dollar;$()[]/album"])

    assert args |> File.read!() |> String.split(<<0>>, trim: true) == [
             "-P",
             ".",
             "-mindepth",
             "1",
             "-name",
             ".*",
             "-prune",
             "-o",
             "-type",
             "d",
             "-printf",
             ~S(%P\0)
           ]
  end

  @tag :tmp_dir
  test "albums rejects partial find output when discovery fails", %{tmp_dir: tmp} do
    root = Path.join(tmp, "photos")
    File.mkdir_p!(root)
    fake_find(tmp, ~S(partial/album\000), 7)

    error = assert_raise RuntimeError, fn -> Catalog.albums(root, 2) end
    assert error.message == "GNU find album discovery failed (exit 7)"
    refute error.message =~ "partial"
  end

  @tag :tmp_dir
  test "albums rejects a symlink root before discovery", %{tmp_dir: tmp} do
    target = Path.join(tmp, "target")
    root = Path.join(tmp, "photos")
    File.mkdir_p!(Path.join(target, "2024/One"))
    File.ln_s!(target, root)

    error = assert_raise RuntimeError, fn -> Catalog.albums(root, 2) end

    assert error.message ==
             "Could not scan files. Check that the Memories folder is available and readable."
  end

  @tag :tmp_dir
  test "cached albums discover once and refresh only on request", %{tmp_dir: tmp} do
    root = Path.join(tmp, "photos")
    File.mkdir_p!(Path.join(root, "2024/One"))

    assert {:ok, ["2024/One"]} = Catalog.cached_albums(root, 2)
    File.mkdir_p!(Path.join(root, "2024/Two"))
    assert {:ok, ["2024/One"]} = Catalog.cached_albums(root, 2)

    assert {:ok, ["2024/One", "2024/Two"]} = Catalog.refresh_albums(root, 2)

    snapshot = :persistent_term.get({Catalog, :album_snapshot})
    assert snapshot[{Path.expand(root), 2}] == ["2024/One", "2024/Two"]
  end

  @tag :tmp_dir
  test "failed refresh preserves the last good directory snapshot", %{tmp_dir: tmp} do
    root = Path.join(tmp, "photos")
    File.mkdir_p!(Path.join(root, "2024/One"))
    assert {:ok, ["2024/One"]} = Catalog.cached_albums(root, 2)
    File.rm_rf!(root)

    assert {:error, message} = Catalog.refresh_albums(root, 2)

    assert message ==
             "Could not scan files. Check that the Memories folder is available and readable."

    refute message =~ root
    assert {:ok, ["2024/One"]} = Catalog.cached_albums(root, 2)
  end

  @tag :tmp_dir
  test "forced refresh rejects a symlink root and preserves the last good snapshot", %{
    tmp_dir: tmp
  } do
    root = Path.join(tmp, "photos")
    target = Path.join(tmp, "target")
    File.mkdir_p!(Path.join(root, "2024/One"))
    File.mkdir_p!(target)
    assert {:ok, ["2024/One"]} = Catalog.cached_albums(root, 2)

    File.rm_rf!(root)
    File.ln_s!(target, root)

    assert {:error, message} = Catalog.refresh_albums(root, 2)

    assert message ==
             "Could not scan files. Check that the Memories folder is available and readable."

    assert {:ok, ["2024/One"]} = Catalog.cached_albums(root, 2)
  end

  @tag :tmp_dir
  test "initial discovery failure can be retried", %{tmp_dir: tmp} do
    root = Path.join(tmp, "missing")
    assert {:error, message} = Catalog.cached_albums(root, 2)
    assert message =~ "scan files"

    File.mkdir_p!(Path.join(root, "2024/Retry"))
    assert {:ok, ["2024/Retry"]} = Catalog.cached_albums(root, 2)
  end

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

  defp fake_find(tmp, output, status) do
    bin = Path.join(tmp, "bin")
    File.mkdir_p!(bin)
    args = Path.join(tmp, "find-args")
    executable = Path.join(bin, "find")

    script =
      """
      #!/bin/sh
      printf '%s\\0' "$@" > '@ARGS@'
      printf '@OUTPUT@'
      exit #{status}
      """
      |> String.replace("@ARGS@", args)
      |> String.replace("@OUTPUT@", output)

    File.write!(executable, script)
    File.chmod!(executable, 0o755)
    path = System.fetch_env!("PATH")
    System.put_env("PATH", bin <> ":" <> path)

    on_exit(fn -> System.put_env("PATH", path) end)
    args
  end
end
