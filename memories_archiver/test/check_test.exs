defmodule MemoriesArchiver.CheckTest do
  use ExUnit.Case, async: false
  alias MemoriesArchiver.Check

  setup do
    root = Path.join(System.tmp_dir!(), "archive-check-#{System.unique_integer([:positive])}")
    album = Path.join(root, "2024/02-29 Event")
    File.mkdir_p!(album)
    old_db = System.get_env("ARCHIVE_DB_PATH")
    db = Path.join(root, "test.sqlite")
    System.put_env("ARCHIVE_DB_PATH", db)
    MemoriesArchiver.Catalog.init!(db, nil, nil)

    on_exit(fn ->
      if old_db,
        do: System.put_env("ARCHIVE_DB_PATH", old_db),
        else: System.delete_env("ARCHIVE_DB_PATH")

      File.rm_rf!(root)
    end)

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
      *-AllDates=*) test -f '#{root}/rebuilt' || exit 1; exec '#{System.get_env("EXIFTOOL", "exiftool")}' "$@" ;;
      *-tagsfromfile*) touch '#{root}/rebuilt' ;;
      *) exec '#{System.get_env("EXIFTOOL", "exiftool")}' "$@" ;;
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
      *-AllDates=*) test ! -f '#{root}/noop' || exit 0; test -f '#{root}/retry' || exit 1 ;;
    esac
    exec '#{real}' "$@"
    """)

    File.chmod!(tool, 0o700)

    with_env("EXIFTOOL", tool, fn ->
      first = Check.start(album) |> Check.answer("")
      retry = Check.answer(first, "Y")
      assert retry.kind == :rebuild
      assert File.read!(path <> "_original") == bytes
      File.touch!(Path.join(root, "noop"))
      assert %{status: :error} = Check.answer(retry, "N")
      assert File.read!(path <> "_original") == bytes
      File.rm!(Path.join(root, "noop"))
      File.touch!(Path.join(root, "retry"))
      assert %{status: :done, written: 1} = Check.answer(retry, "N")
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
    assert %{status: :done, written: 2} = Check.answer(second, "")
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

    assert {:ask, %{kind: :album_date, default: "2024-02-29", offset: ""}, next} =
             MemoriesArchiver.Workflow.check(
               "2024/02-29 Event/nested",
               Path.join(album, "nested"),
               &send(owner, &1)
             )

    refute_received %{file: _}

    assert {:ask, %{kind: :asset_datetime, default: "2024-02-29T00:00:00", offset: "+08:00"}, _} =
             next.({"2024-02-29", "+08:00"}, &send(owner, &1))

    assert_received %{file: "one.tif", total: 1}
  end

  test "row edit checks the previous date and changes only one safe file", %{album: album} do
    file = fixture(album, "sub/面具.tif")
    untouched = fixture(album, "other.tif")
    original = File.read!(untouched)
    File.ln_s!(untouched, Path.join(album, "link.tif"))

    save = fn name, old, value ->
      Check.edit_date(album, name, old, value, fn -> send(self(), :invalidate) end)
    end

    name = "sub/面具.tif"
    time = "2008-02-29T12:34:56"

    for bad <- ["../escape", "link.tif", "/etc/passwd", ".hidden", "other.tif_original"] do
      assert {:error, _} = save.(bad, "missing", time)
    end

    assert {:error, _} = save.(name, "missing", "2025-02-29T00:00")
    refute_received :invalidate
    assert {:ok, "2008-02-29 12:34:56"} = save.(name, "missing", time)
    assert_received :invalidate
    assert {:error, :stale} = save.(name, "missing", "2020-04-01T12:30")
    refute_received :invalidate
    assert {:ok, "2020-04-01 12:30:00"} = save.(name, "2008-02-29 12:34:56", "2020-04-01T12:30")
    assert File.read!(untouched) == original
    refute File.exists?(file <> "_original")
  end

  test "capture offset round trip, stale changes, and offset-only edits", %{album: album} do
    file = fixture(album, "one.tif")
    s = Check.review(album, fn _ -> :ok end, "undated/Trip")
    assert s.kind == :album_date and is_nil(s.date)
    assert Check.answer_local(s, {"2024-03-01", "+25:01"}).kind == :album_date
    s = Check.answer_local(s, {"2024-03-01", "+05:45"})
    assert s.kind == :asset_datetime
    assert Check.answer_local(s, {"2024-03-01T12:34:56", "+05:45"}).status == :done
    assert [%{date: "2024-03-01 12:34:56", offset: "+05:45"}] = Check.metadata(album, ["one.tif"])
    tool = System.get_env("EXIFTOOL", "exiftool")
    {_, 0} = System.cmd(tool, ["-overwrite_original", "-CreateDate=2020:01:01 00:00:00", file])

    edit = fn old, new ->
      Check.edit_date(
        album,
        "one.tif",
        "2024-03-01 12:34:56",
        "2024-03-01T12:34:56",
        fn -> :ok end,
        {old, new}
      )
    end

    assert {:error, :stale} = edit.("", "+08:00")
    assert {:ok, _} = edit.("+05:45", "+00:00")
    assert {"2020:01:01 00:00:00\n", 0} = System.cmd(tool, ["-s3", "-CreateDate", file])

    s =
      Check.review(album, fn _ -> :ok end, "2000/01-01")
      |> Check.answer_local({"2000-01-01", "+09:00"})

    assert s.offset == "+00:00"
    assert {:ok, _} = edit.("+00:00", "")
    assert [%{offset: "", date: "2024-03-01 12:34:56"}] = Check.metadata(album, ["one.tif"])
  end

  test "confirmed default fills only missing offsets, remembers and clears without shifting clocks",
       %{album: album} do
    one = fixture(album, "nested/one.tif")
    two = fixture(album, "two.tif")
    tool = System.get_env("EXIFTOOL", "exiftool")

    {_, 0} =
      System.cmd(tool, [
        "-overwrite_original",
        "-DateTimeOriginal=2024:02:29 13:14:15",
        "-CreateDate=2022:01:02 01:02:03",
        one,
        two
      ])

    {_, 0} = System.cmd(tool, ["-overwrite_original", "-OffsetTimeOriginal=+00:00", two])
    before = File.read!(two)
    report = fn _ -> :ok end
    begin = fn -> MemoriesArchiver.Workflow.check("2024/02-29 Event", album, report) end
    assert {:ask, %{offset: "", browser_default: true}, start} = begin.()

    assert {:done, "EXIF check complete. 2 of 2 reviewed. 1 file written."} =
             start.({"2024-02-29", "+08:00"}, report)

    assert [%{offset: "+08:00", date: "2024-02-29 13:14:15"}] =
             Check.metadata(album, ["nested/one.tif"])

    assert {"2022:01:02 01:02:03\n", 0} = System.cmd(tool, ["-s3", "-CreateDate", one])
    assert File.read!(two) == before
    assert {:ask, %{offset: "+08:00", browser_default: false}, again} = begin.()
    before = File.read!(one)

    assert {:done, "EXIF check complete. 2 of 2 reviewed. 0 files written."} =
             again.({"2024-02-29", ""}, report)

    assert {:ask, %{offset: "", browser_default: true}, _} = begin.()
    assert File.read!(one) == before
  end

  test "album offset skips video, not its date check or the following photo", %{album: album} do
    video = Path.join(album, "a.MP4")

    File.write!(
      video,
      <<24::32, "ftypisom", 0::32, "isommp42", 116::32, "moov", 108::32, "mvhd", 0::32,
        3_792_009_600::32, 3_792_009_600::32, 1000::32, 1000::32, 0::640>>
    )

    original = File.read!(video)
    photo = fixture(album, "b.tif")

    {_, 0} =
      System.cmd(System.get_env("EXIFTOOL", "exiftool"), [
        "-overwrite_original",
        "-AllDates=2024:02:29 01:02:03",
        photo
      ])

    review = fn -> Check.review(album, fn _ -> :ok end, "2024/02-29") end
    assert %{status: :done} = Check.answer_local(review.(), {"2024-02-29", "+09:00"})

    assert [%{offset: nil, date: date}, %{offset: "+09:00"}] =
             Check.metadata(album, ["a.MP4", "b.tif"])

    assert {:error, :invalid} =
             Check.edit_date(
               album,
               "a.MP4",
               date,
               String.replace(date, " ", "T"),
               fn -> flunk() end,
               {"", "+09:00"}
             )

    prompt = Check.answer_local(review.(), {"2001-01-01", "+09:00"})
    assert prompt.kind == :asset_datetime and is_nil(prompt.offset)
    assert File.read!(video) == original
  end

  test "ExifTool success with unchanged output is not a write", %{album: album, root: root} do
    path = fixture(album, "skip.mp4")
    tool = Path.join(root, "unchanged")

    File.write!(tool, """
    #!/bin/sh
    case "$*" in
      *-AllDates=*) echo '    0 image files updated'; echo '    1 image files unchanged' ;;
      *) printf '[{"SourceFile":"#{path}","MIMEType":"video/mp4"}]' ;;
    esac
    """)

    File.chmod!(tool, 0o700)

    with_env("EXIFTOOL", tool, fn ->
      state = Check.start(album)
      assert is_nil(state.offset)
      assert %{status: :error, written: 0} = Check.answer(state, "")
      assert File.regular?(path)
    end)
  end

  test "empty album does not count as checked", %{album: album} do
    assert %{status: :empty, choices: []} = Check.start(album)
  end
end
