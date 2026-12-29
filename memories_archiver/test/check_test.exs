defmodule MemoriesArchiver.CheckTest do
  use ExUnit.Case, async: false
  alias MemoriesArchiver.Check

  setup do
    root = Path.join(System.tmp_dir!(), "archive-check-#{System.unique_integer([:positive])}")
    album = Path.join(root, "2024/02-29 Event")
    File.mkdir_p!(album)
    on_exit(fn -> File.rm_rf!(root) end)
    %{album: album, root: root}
  end

  defp fixture(album, name) do
    path = Path.join(album, name)
    File.mkdir_p!(Path.dirname(path))

    File.write!(
      path,
      Base.decode64!(
        "SUkqAAgAAAAKAAABBAABAAAAAQAAAAEBBAABAAAAAQAAAAIBAwADAAAAhgAAAAMBAwABAAAAAQAAAAYBAwABAAAAAgAAABEBBAABAAAAjAAAABUBAwABAAAAAwAAABYBBAABAAAAAQAAABcBBAABAAAAAwAAABwBAwABAAAAAQAAAAAAAAAIAAgACAAAAAA="
      )
    )

    path
  end

  test "prompts without writing, then fixes the named nested file and cleans its backup", %{
    album: album
  } do
    path = fixture(album, "nested/a 'copy'.tif")
    original = File.read!(path)
    state = Check.start(album)
    assert %{status: :prompt, kind: :asset_datetime, default: "2024:02:29 00:00:00"} = state
    assert File.read!(path) == original
    assert %{status: :prompt, kind: :asset_datetime} = Check.answer(state, "oops")
    assert File.read!(path) == original
    assert %{status: :done} = Check.answer(state, "")
    assert File.read!(path) != original
    refute File.exists?(path <> "_original")
    assert %{status: :done} = Check.start(album)
  end

  test "failed write offers retry or rebuild before retry", %{album: album, root: root} do
    path = fixture(album, "sample.tif")
    tool = Path.join(root, "tool")

    File.write!(tool, """
    #!/bin/sh
    case "$*" in
      *-AllDates=*) test -f '#{root}/rebuilt' ;;
      *-tagsfromfile*) touch '#{root}/rebuilt' ;;
      *) printf '[{}]' ;;
    esac
    """)

    File.chmod!(tool, 0o700)

    with_env("EXIFTOOL", tool, fn ->
      s = Check.start(album) |> Check.answer("")
      assert %{kind: :rebuild, choices: ["Y", "N"]} = s
      assert %{kind: :rebuild} = Check.answer(s, "unknown")
      assert %{kind: :rebuild} = Check.answer(s, "N")
      refute File.exists?(Path.join(root, "rebuilt"))
      assert %{status: :done} = Check.answer(s, "Y")
      assert File.regular?(path)
    end)
  end

  defp with_env(name, value, f) do
    previous = System.get_env(name)
    System.put_env(name, value)

    try do
      f.()
    after
      if previous, do: System.put_env(name, previous), else: System.delete_env(name)
    end
  end

  test "custom album-date pattern supports manual correction", %{root: root} do
    album = Path.join(root, "undated/event")
    fixture(album, "plain.tif")

    with_env(
      "EXTERNAL_LIBRARY_ALBUM_DATE_REGEX",
      ~S/(?<year>\d{4})_(?<month>\d\d)_(?<day>\d\d)/,
      fn ->
        with_env("EXTERNAL_LIBRARY_ALBUM_DATE_STRFTIME", "%Y_%m_%d", fn ->
          s = Check.start(album)
          assert s.kind == :album_date
          assert s.default =~ ~r/^\d{4}_\d\d_\d\d$/
          assert Check.answer(s, "2024_02_31").kind == :album_date
          assert Check.answer(s, "2024_02_29").default == "2024:02:29 00:00:00"
        end)
      end
    )
  end

  test "uses first parsed tag, accepts an existing outlier unchanged, and excludes endpoints", %{
    album: album
  } do
    path = fixture(album, "photo.tif")
    tool = System.get_env("EXIFTOOL", "exiftool")

    [utc] = :calendar.local_time_to_universal_time_dst({{2024, 2, 29}, {0, 0, 0}})
    anchor = :calendar.datetime_to_gregorian_seconds(utc)
    limit = 90 * 86400

    for {offset, expected} <- [
          {limit - 1, :done},
          {limit, :prompt},
          {-limit, :prompt},
          {1 - limit, :done}
        ] do
      value =
        (anchor + offset)
        |> :calendar.gregorian_seconds_to_datetime()
        |> :calendar.universal_time_to_local_time()
        |> NaiveDateTime.from_erl!()
        |> Calendar.strftime("%Y:%m:%d %H:%M:%S")

      {_, 0} =
        System.cmd(tool, [
          "-overwrite_original",
          "-DateTimeOriginal=#{value}",
          "-CreateDate=2024:02:29 00:01:02",
          path
        ])

      s = Check.start(album)
      assert s.status == expected

      if expected == :prompt do
        bytes = File.read!(path)
        assert s.default == value
        assert Check.answer(s, "").status == :done
        assert File.read!(path) == bytes
      end
    end
  end

  test "never follows a symlink substituted while waiting for an answer", %{
    album: album,
    root: root
  } do
    external = fixture(root, "outside.tif")
    original = File.read!(external)
    path = fixture(album, "sub/photo.tif")
    s = Check.start(album)
    File.rm!(path)
    File.ln_s!(external, path)
    assert Check.answer(s, "").status == :error
    assert File.read!(external) == original
    assert Check.start(album).status == :empty
  end

  test "keeps original bytes until a post-rebuild date write succeeds", %{
    album: album,
    root: root
  } do
    path = Path.join(album, "sample.jpg")

    bytes =
      Base.decode64!(
        "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBAREA/8QAFAABAAAAAAAAAAAAAAAAAAAACP/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AP7//2Q=="
      )

    File.write!(path, bytes)
    real = System.get_env("EXIFTOOL", "exiftool")
    tool = Path.join(root, "fail-dates")

    File.write!(tool, """
    #!/bin/sh
    case "$*" in
      *-AllDates=*) test -f '#{root}/retry' || exit 1 ;;
    esac
    exec '#{real}' "$@"
    """)

    File.chmod!(tool, 0o700)

    with_env("EXIFTOOL", tool, fn ->
      first = Check.start(album) |> Check.answer("")
      retry = Check.answer(first, "Y")
      assert retry.kind == :rebuild
      assert File.read!(path <> "_original") == bytes
      File.touch!(Path.join(root, "retry"))
      assert Check.answer(retry, "N").status == :done
      refute File.exists?(path <> "_original")
    end)
  end

  test "progress counts finished files, not the one awaiting review", %{album: album} do
    fixture(album, "a.tif")
    fixture(album, "nested/b.tif")
    owner = self()
    first = Check.start(album, &send(owner, &1))
    assert_received %{stage: :check, current: 0, total: 2, file: "a.tif"}
    second = Check.answer(first, "")
    assert_received %{stage: :check, current: 1, total: 2, file: "nested/b.tif"}
    assert second.kind == :asset_datetime
    assert second.prompt =~ "No readable capture date"
    refute second.prompt =~ album
    assert Check.answer(second, "").status == :done
  end

  test "reads dates in one batch without editing, preserving missing and unreadable rows", %{
    album: album
  } do
    a = fixture(album, "nested/面具.tif")
    b = fixture(album, "no date.tif")
    bad = Path.join(album, "bad.jpg")
    File.touch!(bad)

    {_, 0} =
      System.cmd(System.get_env("EXIFTOOL", "exiftool"), [
        "-overwrite_original",
        "-DateTimeOriginal=2008:01:02 03:04:05",
        "-CreateDate=2020:02:03 12:00:00",
        a
      ])

    before = File.read!(a)

    assert Check.capture_dates(album, ["bad.jpg", "nested/面具.tif", "no date.tif"]) == [
             :unreadable,
             "2008-01-02 03:04:05",
             :missing
           ]

    assert File.read!(a) == before
    File.ln_s!(b, Path.join(album, "link"))

    assert Check.capture_dates(album, ["link", "../escape", "/etc/passwd", ".hidden"]) ==
             List.duplicate(:unreadable, 4)
  end

  test "browser dates and local times preserve seconds and reject invalid values", %{root: root} do
    album = Path.join(root, "older/masks")
    file = fixture(album, "mask.tif")
    initial = File.read!(file)
    s = Check.start(album)
    assert Check.answer_local(s, "2024-02-31").kind == :album_date
    review = Check.answer_local(s, "2008-02-29")
    assert review.default == "2008:02:29 00:00:00"

    for invalid <- ["", "2008-02-29T12:34Z", "2008-02-29T25:01"] do
      assert Check.answer_local(review, invalid).kind == :asset_datetime
    end

    assert File.read!(file) == initial
    assert Check.answer_local(review, "2008-02-29T12:34:56").status == :done
    assert Check.capture_dates(album, ["mask.tif"]) == ["2008-02-29 12:34:56"]
    outlier = Check.start(album) |> Check.answer_local("2024-02-29")
    assert Check.answer_local(outlier, "2024-02-29T09:30").status == :done
    assert Check.capture_dates(album, ["mask.tif"]) == ["2024-02-29 09:30:00"]
  end

  test "nested check uses the dated parent and reviews only its subtree", %{album: album} do
    fixture(album, "sibling.tif")
    fixture(album, "nested/one.tif")
    owner = self()

    assert {:ask, %{kind: :asset_datetime, default: "2024-02-29T00:00:00"}, _} =
             MemoriesArchiver.Workflow.check(
               "2024/02-29 Event/nested",
               Path.join(album, "nested"),
               &send(owner, &1)
             )

    assert_received %{file: "one.tif", total: 1}
  end

  test "empty album does not count as checked", %{album: album} do
    assert %{status: :empty, choices: []} = Check.start(album)
  end
end
