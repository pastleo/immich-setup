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
    album_offset: "",
    offset: "",
    selected_offset: nil,
    total: 0,
    written: 0,
    position: 0,
    choices: [],
    pending: []
  ]

  def start(album, report \\ fn _ -> :ok end) do
    start(album, report, Path.join(Path.basename(Path.dirname(album)), Path.basename(album)))
  end

  def start(album, report, name), do: prepare(album, report, name, false)
  def review(album, report, name), do: prepare(album, report, name, true)

  defp prepare(album, report, name, confirm?) do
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

        confirm? ->
          date = album_date(name)

          message =
            if date,
              do: "Confirm the date suggested by the folder name.",
              else: "No date detected. Choose the album date."

          ask(
            %{s | date: date},
            :album_date,
            message,
            if(date, do: Date.to_iso8601(NaiveDateTime.to_date(date)), else: "")
          )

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

  def answer_local(%{kind: :album_date} = s, {date, offset}, save) when is_binary(date) do
    with true <- valid_offset?(offset), {:ok, day} when day.year > 0 <- Date.from_iso8601(date) do
      save.(offset)
    end

    answer_local(s, {date, offset})
  end

  def answer_local(s, value, _save), do: answer_local(s, value)

  @doc "Accept browser wall times without applying a timezone or a folder naming pattern."
  # An in-flight development review may have been opened before offsets existed.
  def answer_local(%{status: :prompt} = s, value) when not is_map_key(s, :album_offset),
    do: answer_local(Map.merge(%__MODULE__{}, s), value)

  def answer_local(%{kind: :asset_datetime, offset: nil} = s, {value, _offset}),
    do: answer_local(s, value)

  def answer_local(%{kind: kind} = s, {value, offset})
      when kind in [:album_date, :asset_datetime] do
    cond do
      not valid_offset?(offset) -> %{s | prompt: "Choose a valid UTC offset."}
      kind == :album_date -> answer_local(%{s | album_offset: offset}, value)
      true -> answer_local(%{s | selected_offset: offset}, value)
    end
  end

  def answer_local(%{kind: :album_date, status: :prompt} = s, value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} when date.year > 0 ->
        guard_io(s, fn -> advance(%{s | date: NaiveDateTime.new!(date, ~T[00:00:00])}) end)

      _ ->
        %{s | prompt: "Choose a valid album date."}
    end
  end

  def answer_local(%{kind: :asset_datetime, status: :prompt} = s, value) when is_binary(value) do
    case local_time(value) do
      {:ok, date} -> answer(s, format(date))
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
      nil ->
        %{s | prompt: "Invalid capture time; use YYYY:MM:DD HH:MM:SS"}

      date
      when date == s.existing and (is_nil(s.selected_offset) or s.selected_offset == s.offset) ->
        advance(s)

      date ->
        write_date(%{s | target: format(date)})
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

    s = %{
      s
      | asset: file,
        pending: rest,
        existing: existing,
        offset: offset_of(item),
        selected_offset: nil
    }

    if existing && abs(timestamp(existing) - timestamp(s.date)) < @window do
      if s.album_offset != "" and s.offset == "" do
        fill_offset(s, file, existing)
      else
        advance(s)
      end
    else
      reason =
        if existing do
          "Capture time is at least 90 days from #{Date.to_iso8601(NaiveDateTime.to_date(s.date))}. Confirm the capture time below or adjust it first."
        else
          "No readable capture date. Confirm to write the album date at midnight, or enter a different time."
        end

      ask(s, :asset_datetime, reason, format(existing || s.date))
    end
  end

  # Recheck the tag inside ExifTool too. Never rebuild metadata automatically.
  defp fill_offset(s, file, existing) do
    asset!(file)

    {_, status} =
      cmd(
        [
          "-overwrite_original",
          "-if",
          "not defined $EXIF:OffsetTimeOriginal",
          "-EXIF:OffsetTimeOriginal=#{s.album_offset}",
          file
        ],
        stderr_to_stdout: true
      )

    [saved] = metadata(s.album, [Path.relative_to(file, s.album)])

    if status == 0 and saved.offset == s.album_offset and
         saved.date == Calendar.strftime(existing, "%Y-%m-%d %H:%M:%S") do
      advance(%{s | written: s.written + 1})
    else
      finish(
        s,
        :error,
        "Could not verify the default offset for #{Path.relative_to(file, s.album)}. Check the file or retry with Unknown. Earlier edits were kept."
      )
    end
  end

  defp valid_offset?(""), do: true

  defp valid_offset?(value) when is_binary(value),
    do: Regex.match?(~r/\A[+-](?:(?:0[0-9]|1[0-3]):[0-5][0-9]|14:00)\z/, value)

  defp valid_offset?(_), do: false

  # nil = not applicable (video); "" = supported but unknown (photo).
  @video_extensions ~w(.mp4 .mov .m4v .mkv .avi .webm .mts .m2ts .ts .mpg .mpeg .3gp .3g2 .wmv .flv .vob .ogv .mxf .insv .mod .tod .asf .divx .m2v .qt .mpe .m1v .f4v)
  defp offset_of(%{"MIMEType" => "video/" <> _}), do: nil

  defp offset_of(item) do
    if String.downcase(Path.extname(item["SourceFile"] || "")) in @video_extensions do
      nil
    else
      photo_offset(item)
    end
  end

  defp photo_offset(item) do
    raw = item["OffsetTimeOriginal"]
    if valid_offset?(raw), do: raw, else: ""
  end

  defp inspect_dates(files),
    do:
      cmd(
        ["-j", "-q", "-MIMEType", "-EXIF:OffsetTimeOriginal"] ++
          Enum.map(@tags, &("-" <> &1)) ++ files
      )

  defp capture_date(item), do: Enum.find_value(@tags, &datetime(item[&1]))

  @doc "Read one album batch in request order. ExifTool can omit failed files."
  def capture_dates(album, names), do: Enum.map(metadata(album, names), & &1.date)

  @unreadable %{date: :unreadable, offset: ""}
  def metadata(album, names) do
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

          {item["SourceFile"], %{date: date, offset: offset_of(item)}}
        end)
      end

    Enum.map(paths, &Map.get(dates, &1, @unreadable))
  rescue
    _ in [ErlangError, Jason.DecodeError] -> List.duplicate(@unreadable, length(names))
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

  defp local_time(value) do
    value = if byte_size(value) == 16, do: value <> ":00", else: value

    with true <-
           Regex.match?(~r/\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\z/, value),
         {:ok, date} when date.year > 0 <- NaiveDateTime.from_iso8601(value) do
      {:ok, date}
    else
      _ -> {:error, :invalid}
    end
  end

  @doc "Edit a single capture time, rejecting stale rows and verifying the saved value."
  def edit_date(album, name, previous, value, invalidate, offsets \\ :keep) do
    with {:ok, date} <- local_time(value),
         true <-
           name != "" and Path.join(Path.split(name)) == name and
             not String.ends_with?(name, "_original"),
         path when is_binary(path) <- safe_asset(album, name),
         [%{date: current, offset: old}] when current != :unreadable <- metadata(album, [name]),
         {:ok, offset} <- validate_change(old, offsets),
         true <- to_string(current) == previous || {:error, :stale} do
      expected = Calendar.strftime(date, "%Y-%m-%d %H:%M:%S")

      if expected == current and old == offset do
        {:ok, current}
      else
        # Fail closed if the ledger is unavailable or the write cannot be verified.
        invalidate.()

        case set_dates(path, if(expected != current, do: format(date)), old, offset) do
          {_, 0} ->
            case metadata(album, [name]) do
              [%{date: ^expected, offset: ^offset}] -> {:ok, expected}
              _ -> {:error, :verify}
            end

          _ ->
            {:error, :write}
        end
      end
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid}
    end
  rescue
    _ in [File.Error, RuntimeError, ErlangError, ArgumentError] -> {:error, :write}
  end

  defp validate_change(old, :keep), do: {:ok, old}
  defp validate_change(nil, _), do: {:error, :invalid}

  defp validate_change(old, {old, offset}) do
    if valid_offset?(offset), do: {:ok, offset}, else: {:error, :invalid}
  end

  defp validate_change(_, _), do: {:error, :stale}

  defp set_dates(path, target, old, offset) do
    asset!(path)
    dates = if target, do: ["-AllDates=#{target}"], else: []
    tags = if old == offset, do: [], else: ["-EXIF:OffsetTimeOriginal=#{offset}"]
    cmd(["-overwrite_original"] ++ dates ++ tags ++ [path], stderr_to_stdout: true)
  end

  defp write_date(s) do
    zone = s.selected_offset || s.offset
    target = unless s.existing && format(s.existing) == s.target, do: s.target

    case set_dates(s.asset, target, s.offset, zone) do
      {output, 0} ->
        [saved] = metadata(s.album, [Path.relative_to(s.asset, s.album)])
        expected = Calendar.strftime(datetime(s.target), "%Y-%m-%d %H:%M:%S")

        unless saved.date == expected and (is_nil(zone) or saved.offset == zone) do
          raise "Could not verify saved capture metadata. Review this file before retrying."
        end

        if s.backup do
          backup = s.asset <> "_original"
          unless backup_id(backup) == s.backup, do: raise("Backup changed: #{backup}")
          File.rm!(backup)
        end

        # ExifTool can return success even when the file was unchanged.
        # A rebuild and its successful retry still count as a single file.
        changed = s.backup != nil or Regex.match?(~r/^\s*1 image files updated\s*$/m, output)
        advance(%{s | backup: nil, written: s.written + if(changed, do: 1, else: 0)})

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
