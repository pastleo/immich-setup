defmodule MemoriesArchiver.Check do
  @moduledoc """
  Stepwise EXIF check for one trusted absolute album directory. `start/1` reads
  only. `answer/2` takes the previous (server-held) state and one string.
  Render `status` (`:prompt`, `:done`, `:empty`, `:error`), `prompt` (message),
  `choices` (strings), `kind` (`:album_date`, `:asset_datetime`, `:rebuild`
  when prompting), and `default` (editable date/time text or rebuild choice).
  For date prompts `choices` is empty: submit the input text, or an empty string
  to accept `default`. Rebuild choices are `"Y"` (rebuild then retry) and `"N"`
  (retry only). Discard state to cancel. Only `:done` should be marked checked;
  the caller handles persistence, path authorization and serialized access.
  """
  @tags ~w(SubSecDateTimeOriginal DateTimeOriginal SubSecCreateDate CreationDate CreateDate SubSecMediaCreateDate MediaCreateDate DateTimeCreated)
  @window 90 * 24 * 60 * 60
  defstruct [
    :status,
    :kind,
    :prompt,
    :default,
    :album,
    :date,
    :asset,
    :existing,
    :target,
    :backup,
    :report,
    total: 0,
    position: 0,
    choices: [],
    pending: []
  ]

  def start(album, report \\ fn _ -> :ok end) do
    start(album, report, Path.join(Path.basename(Path.dirname(album)), Path.basename(album)))
  end

  def start(album, report, name) do
    s = %__MODULE__{album: album, report: report}

    guard_io(s, fn ->
      unless Path.type(album) == :absolute and Path.expand(album) == album,
        do: raise("Expected a canonical absolute directory")

      directory!(album)
      files = walk(album) |> Enum.sort()
      s = %{s | pending: files, total: length(files)}

      cond do
        files == [] ->
          finish(s, :empty, "Empty album")

        date = album_date(name) ->
          advance(%{s | date: date})

        true ->
          ask(
            s,
            :album_date,
            "Date of album #{name}",
            Calendar.strftime(
              NaiveDateTime.local_now(),
              System.get_env("EXTERNAL_LIBRARY_ALBUM_DATE_STRFTIME", "%Y/%m-%d")
            )
          )
      end
    end)
  end

  def answer(%{status: :prompt} = s, input) when is_binary(input) do
    value = if input == "", do: s.default, else: input
    guard_io(s, fn -> respond(s, value) end)
  end

  def answer(s, _), do: s

  @doc "Accept browser wall times without applying a timezone or a folder naming pattern."
  def answer_local(%{kind: :album_date, status: :prompt} = s, value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} when date.year > 0 ->
        guard_io(s, fn -> advance(%{s | date: NaiveDateTime.new!(date, ~T[00:00:00])}) end)

      _ ->
        %{s | prompt: "Choose a valid album date."}
    end
  end

  def answer_local(%{kind: :asset_datetime, status: :prompt} = s, value) when is_binary(value) do
    value = if byte_size(value) == 16, do: value <> ":00", else: value

    with true <-
           Regex.match?(~r/\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\z/, value),
         {:ok, date} when date.year > 0 <- NaiveDateTime.from_iso8601(value) do
      answer(s, format(date))
    else
      _ -> %{s | prompt: "Choose a valid capture date and time."}
    end
  end

  def answer_local(%{kind: :rebuild} = s, value), do: answer(s, value)
  def answer_local(s, _), do: s

  defp respond(%{kind: :album_date} = s, value) do
    if date = album_date(value),
      do: advance(%{s | date: date}),
      else: %{s | prompt: "Invalid album date; expected a date like #{s.default}"}
  end

  defp respond(%{kind: :asset_datetime} = s, value) do
    case datetime(value) do
      nil -> %{s | prompt: "Invalid capture time; use YYYY:MM:DD HH:MM:SS"}
      date when date == s.existing -> advance(s)
      date -> write_date(%{s | target: format(date)})
    end
  end

  defp respond(%{kind: :rebuild} = s, "Y") do
    asset!(s.asset)

    backup = s.asset <> "_original"
    if backup_id(backup) != s.backup, do: raise("Backup already exists or changed: #{backup}")
    flags = if s.backup, do: ["-overwrite_original"], else: []

    case cmd(flags ++ ~w(-all= -tagsfromfile @ -all:all -unsafe -icc_profile) ++ [s.asset],
           stderr_to_stdout: true
         ) do
      {_, 0} -> write_date(%{s | backup: backup_id(backup)})
      {_, _} -> finish(s, :error, "EXIF rebuild failed: #{s.asset}")
    end
  end

  defp respond(%{kind: :rebuild} = s, "N"), do: write_date(s)
  defp respond(%{kind: :rebuild} = s, _), do: s

  defp advance(%{pending: []} = s), do: finish(s, :done, "Album checked")

  defp advance(%{pending: [file | rest]} = s) do
    s = %{s | position: s.position + 1}

    s.report.(%{
      stage: :check,
      current: s.position - 1,
      total: s.total,
      file: Path.relative_to(file, s.album)
    })

    asset!(file)
    {json, status} = inspect_dates([file])
    [item] = Jason.decode!(json)
    if status != 0 and !item["Error"], do: raise("Cannot inspect #{file}")
    existing = capture_date(item)
    s = %{s | asset: file, pending: rest, existing: existing}

    if existing && abs(timestamp(existing) - timestamp(s.date)) < @window do
      advance(s)
    else
      reason =
        if existing do
          "Capture time is at least 90 days from #{Date.to_iso8601(NaiveDateTime.to_date(s.date))}. Confirm to keep it unchanged, or edit to write a new time."
        else
          "No readable capture date. Confirm to write the album date at midnight, or enter a different time."
        end

      ask(s, :asset_datetime, reason, format(existing || s.date))
    end
  end

  defp inspect_dates(files), do: cmd(["-j", "-q"] ++ Enum.map(@tags, &("-" <> &1)) ++ files)
  defp capture_date(item), do: Enum.find_value(@tags, &datetime(item[&1]))

  @doc "Read one album batch in request order. ExifTool can omit failed files."
  def capture_dates(album, names) do
    paths = Enum.map(names, &safe_asset(album, &1))
    files = Enum.reject(paths, &is_nil/1)

    dates =
      if files == [] do
        %{}
      else
        {json, _status} = inspect_dates(["-Error" | files])

        Map.new(Jason.decode!(json), fn item ->
          date =
            cond do
              d = capture_date(item) -> Calendar.strftime(d, "%Y-%m-%d %H:%M:%S")
              item["Error"] -> :unreadable
              true -> :missing
            end

          {item["SourceFile"], date}
        end)
      end

    Enum.map(paths, &Map.get(dates, &1, :unreadable))
  rescue
    _ in [ErlangError, Jason.DecodeError] -> List.duplicate(:unreadable, length(names))
  end

  @doc false
  def safe_asset(album, name) do
    if Path.type(name) == :relative and not String.contains?(name, <<0>>) and
         not Enum.any?(Path.split(name), &String.starts_with?(&1, ".")) do
      file = Path.join(album, name)
      asset!(file)
      file
    end
  rescue
    _ in [File.Error, RuntimeError] -> nil
  end

  defp write_date(s) do
    asset!(s.asset)

    case cmd(["-overwrite_original", "-AllDates=#{s.target}", s.asset], stderr_to_stdout: true) do
      {_, 0} ->
        if s.backup do
          backup = s.asset <> "_original"
          unless backup_id(backup) == s.backup, do: raise("Backup changed: #{backup}")
          File.rm!(backup)
        end

        advance(%{s | backup: nil})

      {_, _} ->
        ask(s, :rebuild, "Could not write the capture time. Rebuild EXIF before retrying?", "Y", [
          "Y",
          "N"
        ])
    end
  end

  defp backup_id(file) do
    case File.lstat(file) do
      {:ok, %{type: :regular} = st} -> {st.major_device, st.inode, st.size, st.mtime}
      {:error, :enoent} -> nil
      _ -> raise "Unsafe backup: #{file}"
    end
  end

  defp cmd(args, opts \\ []), do: System.cmd(System.get_env("EXIFTOOL", "exiftool"), args, opts)

  defp album_date(s) do
    pattern =
      System.get_env(
        "EXTERNAL_LIBRARY_ALBUM_DATE_REGEX",
        ~S"(?<year>\d{4})/(?<month>\d{2})-(?<day>\d{2})"
      )

    case Regex.named_captures(Regex.compile!(pattern), s) do
      %{"year" => y, "month" => m, "day" => d} -> datetime("#{y}:#{m}:#{d} 00:00:00")
      _ -> nil
    end
  end

  defp datetime(value) when is_binary(value) do
    with [_, y, m, d, t] <- Regex.run(~r/(\d{4}):(\d\d):(\d\d) (\d\d:\d\d:\d\d)/, value),
         {:ok, date} <- NaiveDateTime.from_iso8601("#{y}-#{m}-#{d}T#{t}"),
         do: date,
         else: (_ -> nil)
  end

  defp datetime(_), do: nil
  # Ruby's Time.new interprets EXIF wall time in the system timezone.
  defp timestamp(date) do
    local = NaiveDateTime.to_erl(date)

    utc =
      case :calendar.local_time_to_universal_time_dst(local) do
        [] -> :erlang.localtime_to_universaltime(local, false)
        candidates -> List.last(candidates)
      end

    :calendar.datetime_to_gregorian_seconds(utc)
  end

  defp format(d), do: Calendar.strftime(d, "%Y:%m:%d %H:%M:%S")

  defp walk(dir) do
    for n <- File.ls!(dir),
        not String.starts_with?(n, "."),
        not String.ends_with?(n, "_original"),
        reduce: [] do
      acc ->
        f = Path.join(dir, n)

        case File.lstat!(f).type do
          :directory -> walk(f) ++ acc
          :regular -> [f | acc]
          _ -> acc
        end
    end
  end

  defp directory!("/"), do: :ok

  defp directory!(dir) do
    directory!(Path.dirname(dir))
    unless File.lstat!(dir).type == :directory, do: raise("Not a real directory: #{dir}")
  end

  defp asset!(file) do
    directory!(Path.dirname(file))
    unless File.lstat!(file).type == :regular, do: raise("Not a regular file: #{file}")
  end

  defp ask(s, k, msg, default, choices \\ []),
    do: %{s | status: :prompt, kind: k, prompt: msg, default: default, choices: choices}

  defp finish(s, status, msg),
    do: %{s | status: status, kind: nil, prompt: msg, default: nil, choices: []}

  defp guard_io(s, f) do
    f.()
  rescue
    e -> finish(s, :error, Exception.message(e))
  end
end
