defmodule MemoriesArchiver.Catalog do
  @moduledoc "Filesystem inventory and SQLite completion ledger."
  def root, do: System.fetch_env!("MEMORIES") |> Path.expand()
  def level, do: System.get_env("EXTERNAL_LIBRARY_ALBUM_LEVEL", "2") |> String.to_integer()

  def db,
    do:
      System.get_env(
        "ARCHIVE_DB_PATH",
        Path.expand("~/.local/state/memories-archiver/memories_archiver.sqlite3")
      )

  def setup do
    init!(
      db(),
      System.get_env("CHECKED_ALBUMS_FILE", "../ops/ext_lib_exif_datetime/checked-albums.txt"),
      System.get_env("SYNCED_ALBUMS_FILE", "../ops/ext_lib_folder_albums/synced-albums.txt")
    )
  end

  def albums(root, level),
    do:
      walk(root, :dirs)
      |> Enum.map(&Path.relative_to(&1, root))
      |> Enum.filter(&album_depth?(Path.split(&1), level))
      |> Enum.sort()

  defp album_depth?(parts, level), do: length(parts) == 2 or length(parts) >= level

  # Validate only the requested directory chain, not the entire library per batch.
  def album?(root, name, level) do
    parts = String.split(name, "/")

    album_depth?(parts, level) and
      Enum.all?(parts, fn part ->
        part != "" and not String.starts_with?(part, ".") and not String.contains?(part, <<0>>)
      end) and
      parts
      |> Enum.scan(root, fn part, dir -> Path.join(dir, part) end)
      |> Enum.all?(&match?({:ok, %{type: :directory}}, File.lstat(&1)))
  end

  def files(path), do: walk(path, :files) |> Enum.map(&Path.relative_to(&1, path)) |> Enum.sort()

  defp walk(dir, mode) do
    for n <- File.ls!(dir),
        not String.starts_with?(n, "."),
        p = Path.join(dir, n),
        item <-
          (case File.lstat(p) do
             {:ok, %{type: :directory}} -> if(mode == :dirs, do: [p], else: []) ++ walk(p, mode)
             {:ok, %{type: :regular}} when mode == :files -> [p]
             _ -> []
           end),
        do: item
  end

  @reset_table "CREATE TABLE IF NOT EXISTS reset_checks(album TEXT PRIMARY KEY);"
  def init!(db, checked, synced) do
    File.mkdir_p!(Path.dirname(db))

    sql(
      db,
      "CREATE TABLE IF NOT EXISTS marks(album TEXT NOT NULL, flag TEXT NOT NULL, PRIMARY KEY(album,flag));"
    )

    sql(db, @reset_table)

    for {path, flag} <- [{checked, :checked}, {synced, :synced}], path && File.regular?(path) do
      path
      |> File.stream!(:line)
      |> Stream.map(&String.trim_trailing(&1, "\n"))
      |> Stream.map(&String.trim_trailing(&1, "\r"))
      |> Stream.reject(&(&1 == ""))
      |> Stream.map(fn name ->
        if flag == :checked do
          "INSERT OR IGNORE INTO marks SELECT #{literal(name)},'checked' WHERE NOT EXISTS (SELECT 1 FROM reset_checks WHERE album=#{literal(name)});"
        else
          insert(name, flag)
        end
      end)
      |> Stream.chunk_every(25)
      |> Enum.each(&sql(db, "BEGIN;" <> Enum.join(&1) <> "COMMIT;"))
    end

    :ok
  end

  @defaults "CREATE TABLE IF NOT EXISTS album_defaults(album TEXT PRIMARY KEY, utc_offset TEXT NOT NULL);"
  def default_offset(db, name) do
    case sql(
           db,
           "#{@defaults} SELECT utc_offset FROM album_defaults WHERE album=#{literal(name)};"
         )
         |> String.trim() do
      "" -> nil
      row -> Jason.decode!(row) |> hd() |> Map.fetch!("utc_offset")
    end
  end

  def save_offset!(db, name, offset) do
    sql(
      db,
      "#{@defaults} INSERT OR REPLACE INTO album_defaults VALUES(#{literal(name)},#{literal(offset)});"
    )
  end

  def flags(db) do
    case String.trim(sql(db, "SELECT album,flag FROM marks ORDER BY album,flag;")) do
      "" ->
        %{}

      json ->
        Jason.decode!(json) |> Enum.group_by(& &1["album"], &String.to_existing_atom(&1["flag"]))
    end
  end

  def mark!(db, name, :synced), do: sql(db, insert(name, :synced))

  def mark!(db, name, :checked) do
    sql(db, """
    BEGIN IMMEDIATE;
    DELETE FROM marks WHERE flag='pending' AND #{scope(name)};
    #{insert(name, :checked)}
    COMMIT;
    """)
  end

  defp scope(name), do: "(album=#{literal(name)} OR instr(album,#{literal(name <> "/")})=1)"

  defp literal(name), do: "CAST(X'#{Base.encode16(name)}' AS TEXT)"

  def uncheck!(db, name) do
    # Keep legacy marker files from reinstating an interrupted check on boot.
    scope = scope(name)
    # An interrupted nested review must override an inherited parent check.
    pending = if length(Path.split(name)) > 2, do: insert(name, :pending), else: ""

    sql(db, """
    BEGIN IMMEDIATE;
    #{@reset_table}
    INSERT OR IGNORE INTO reset_checks VALUES(#{literal(name)});
    INSERT OR IGNORE INTO reset_checks SELECT album FROM marks WHERE flag='checked' AND #{scope};
    DELETE FROM marks WHERE flag IN ('checked','pending') AND #{scope};
    #{pending}
    COMMIT;
    """)
  end

  defp insert(name, flag),
    do: "INSERT OR IGNORE INTO marks VALUES(CAST(X'#{Base.encode16(name)}' AS TEXT),'#{flag}');"

  defp sql(db, stmt) do
    case System.cmd("sqlite3", ["-batch", "-bail", "-json", "-cmd", ".timeout 5000", db, stmt],
           stderr_to_stdout: true
         ) do
      {out, 0} -> out
      _ -> raise "SQLite archive ledger unavailable"
    end
  end
end
