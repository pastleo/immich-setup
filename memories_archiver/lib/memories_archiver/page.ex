defmodule MemoriesArchiver.Page do
  use Phoenix.Controller, formats: [:html], layouts: []
  alias MemoriesArchiver.{Catalog, Jobs, Workflow}

  @list_paths [
    "/",
    "/needs-checking-albums",
    "/checked-but-not-synced-albums",
    "/done-albums"
  ]
  @files_scan_error "Files scan failed: Could not scan files. Check that the Memories folder is available and readable."
  @library_scan_error "Scan failed: Could not scan files. Check that the Memories folder is available and readable."
  defp e(x), do: x |> to_string() |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
  defp url(n), do: "/albums/" <> Base.url_encode64(n, padding: false)

  defp form(action, label, inside \\ "", attrs \\ ""),
    do:
      "<form method='post' action='#{action}'><input type='hidden' name='_csrf_token' value='#{e(Plug.CSRFProtection.get_csrf_token())}'>#{inside}<button#{attrs}>#{e(label)}</button></form>"

  @external_resource Path.join(__DIR__, "darkroom.css")
  @darkroom File.read!(@external_resource)
  @logo """
        <svg xmlns='http://www.w3.org/2000/svg' aria-hidden='true' viewBox='0 0 40 40' fill='none' stroke='currentColor' stroke-width='2'>
          <circle cx='20' cy='20' r='18'/>
          <path d='M9 6l15 0 8 14-8 14H9' opacity='.25'/>
          #{Enum.map_join(0..5, fn i -> "<path transform='rotate(#{i * 60} 20 20)' d='M11 5L23.5 14'/>" end)}
        </svg>
        """
        |> String.trim()
  @favicon @logo |> String.replace("currentColor", "#ff6545") |> Base.encode64()

  defp page(conn, title, body, refresh, action \\ "") do
    queue = conn.request_path == "/"
    listing = action != ""

    heading =
      if listing do
        "<div class='queue-head'><h1>#{e(title)}</h1><div class='queue-action'>#{action}</div></div>"
      else
        "<h1>#{e(title)}</h1>"
      end

    html(conn, """
    <!doctype html><html lang='en'><head><meta charset='utf-8'>
    <meta name='viewport' content='width=device-width,initial-scale=1'>
    <meta name='theme-color' content='#100c0b'>
    <link rel='icon' type='image/svg+xml' sizes='any' href='data:image/svg+xml;base64,#{@favicon}'>
    #{if refresh, do: "<noscript><meta http-equiv='refresh' content='2'></noscript>"}
    <title>#{e(title)} · MemoriesArchiver</title>
    <style>#{@darkroom}</style>#{refresh_script()}</head>
    <body><header><a href='/' aria-label='MemoriesArchiver — all albums'>
    #{@logo}#{if queue, do: "MemoriesArchiver", else: "MemoriesArchiver — all albums"}</a><span class='safety'>Safelight</span>#{if queue, do: "", else: "<nav class='album-nav' aria-label='Album categories'><a href='/needs-checking-albums'>Needs checking albums</a><a href='/checked-but-not-synced-albums'>Checked but not synced albums</a><a href='/done-albums'>Done albums</a></nav>"}</header>
    <main class='#{if queue, do: "queue", else: "detail"}'>
      <div class='caption'>#{if queue, do: "Darkroom / Contact sheet", else: "Darkroom / Developing tray"}</div>
      #{heading}#{body}
    </main><footer>#{if queue, do: "End of roll", else: "<a href='/'>← All albums</a>"}</footer></body></html>
    """)
  end

  @code_reloader Application.compile_env(
                   :memories_archiver,
                   [MemoriesArchiver.Endpoint, :code_reloader],
                   false
                 )

  if @code_reloader do
    defp refresh_script, do: MemoriesArchiver.DevRefresh.script()
  else
    defp refresh_script, do: ""
  end

  # A failed nested review blocks enclosing albums but not sibling folders.
  defp ancestors(name), do: name |> Path.split() |> Enum.scan(&Path.join(&2, &1))

  defp review_marks do
    marks = Catalog.flags(Catalog.db())

    blocked =
      for {name, flags} <- marks,
          :pending in flags,
          parent <- ancestors(name),
          into: MapSet.new(),
          do: parent

    {marks, blocked}
  end

  defp album_flags({marks, blocked}, name) do
    local = Map.get(marks, name, [])

    inherited =
      ancestors(name)
      |> Enum.reduce(false, fn path, checked ->
        fs = Map.get(marks, path, [])

        cond do
          :pending in fs -> false
          :checked in fs -> true
          true -> checked
        end
      end)

    if inherited and not MapSet.member?(blocked, name),
      do: Enum.uniq([:checked | local]),
      else: List.delete(local, :checked)
  end

  defp sync_control(name, fs, files) do
    cond do
      :checked not in fs ->
        "<button disabled>Sync Immich album</button><small>Run Check first. This folder needs a completed EXIF review.</small>"

      files == [] ->
        "<button data-sync disabled>Sync Immich album</button><small>No files to sync.</small>"

      true ->
        form(
          url(name) <> "/sync",
          "Sync Immich album",
          "",
          " data-sync disabled aria-describedby='sync-reason'"
        ) <>
          "<small id='sync-reason' role='status'>Verifying Immich matches for every file…</small>"
    end
  end

  defp flags(fs),
    do:
      "<span class='badge#{if :checked in fs, do: " yes"}'>#{if :checked in fs, do: "EXIF: Checked", else: "EXIF: Not checked"}</span><span class='badge#{if :synced in fs, do: " yes"}'>#{if :synced in fs, do: "Immich: Synced", else: "Immich: Not synced"}</span>"

  defp groups do
    case Catalog.cached_albums(Catalog.root(), Catalog.level()) do
      {:ok, albums} -> {:ok, groups_for(albums)}
      {:error, message} -> {:error, message}
    end
  end

  defp groups_for(albums) do
    marks = review_marks()

    albums
    |> Enum.map(&{&1, album_flags(marks, &1)})
    |> Enum.group_by(fn {_, fs} ->
      cond do
        :checked not in fs -> :unchecked
        :synced in fs -> :done
        true -> :ready
      end
    end)
  end

  defp group(key, title, albums, total, more) do
    rows =
      Enum.map_join(albums, fn {n, fs} ->
        "<li class='row'><a href='#{url(n)}'>#{e(n)}</a>#{flags(fs)}</li>"
      end)

    "<div class='#{key}'><h2>#{title} · #{total}</h2><ul>#{rows}</ul>#{more}</div>"
  end

  defp home_group(_, _, [], _), do: ""

  defp home_group(key, title, albums, path) do
    limit = home_page_size()

    more =
      if length(albums) > limit do
        "<a class='more' href='#{path}'>More</a>"
      else
        ""
      end

    group(key, title, Enum.take(albums, limit), length(albums), more)
  end

  defp scan_return_fields(path, current_page, per_page) do
    "<input type='hidden' name='return_to' value='#{e(path)}'>" <>
      if path == "/",
        do: "",
        else:
          "<input type='hidden' name='page' value='#{current_page}'><input type='hidden' name='per_page' value='#{per_page}'>"
  end

  defp scan_panels(unchecked, path, current_page, per_page) do
    files = form("/scan-files", "Scan files", scan_return_fields(path, current_page, per_page))

    library =
      if unchecked == [] do
        form(
          "/scan",
          "Scan library in Immich",
          scan_return_fields(path, current_page, per_page)
        )
      else
        "<button disabled>Scan library in Immich</button>"
      end

    controls =
      "<nav class='queue-action scan-actions' aria-label='Library scans'>#{files}#{library}</nav>"

    help =
      if unchecked == [] do
        ""
      else
        "<p class='scan-help'>Finish checking all albums before scanning. Immich may save capture dates from EXIF in its database when it indexes files. Later corrections to the files may not carry over.</p>"
      end

    {controls, help}
  end

  defp discovery_error(conn, message, params) do
    path = if conn.request_path in @list_paths, do: conn.request_path, else: "/"
    page_size = bounded_page_size(params["per_page"], per_page(%{}))
    fields = scan_return_fields(path, positive_integer(params["page"], 1), page_size)

    body =
      "<p role='status'>#{e(message)}</p><p>Choose Scan files to retry discovery. The last good album list is kept when a refresh fails.</p>" <>
        form("/scan-files", "Scan files", fields)

    conn
    |> put_status(503)
    |> page("Albums unavailable", body, false)
  end

  def show(conn, params) do
    case groups() do
      {:ok, groups} ->
        unchecked = Map.get(groups, :unchecked, [])
        ready = Map.get(groups, :ready, [])
        done = Map.get(groups, :done, [])

        done_group =
          if done != [] and unchecked == [] and ready == [] do
            home_group("done complete", "All albums checked and synced", done, "/done-albums")
          else
            home_group(:done, "Done", done, "/done-albums")
          end

        {scan, scan_help} = scan_panels(unchecked, "/", 1, home_page_size())

        page(
          conn,
          "Albums",
          """
          #{scan_help}#{notice(params)}
          #{home_group(:unchecked, "Needs checking", unchecked, "/needs-checking-albums")}
          #{home_group(:ready, "Checked · Not synced", ready, "/checked-but-not-synced-albums")}
          #{done_group}
          """,
          false,
          scan
        )

      {:error, message} ->
        discovery_error(conn, message, params)
    end
  end

  def needs_checking(conn, params), do: category(conn, params, :unchecked)
  def checked_not_synced(conn, params), do: category(conn, params, :ready)
  def done(conn, params), do: category(conn, params, :done)

  defp category(conn, params, key) do
    {title, path} =
      case key do
        :unchecked -> {"Needs checking", "/needs-checking-albums"}
        :ready -> {"Checked · Not synced", "/checked-but-not-synced-albums"}
        :done -> {"Done", "/done-albums"}
      end

    case groups() do
      {:ok, all_groups} ->
        albums = Map.get(all_groups, key, [])
        unchecked = Map.get(all_groups, :unchecked, [])
        total = length(albums)
        per_page = per_page(params)
        pages = max(div(total + per_page - 1, per_page), 1)
        requested_page = positive_integer(params["page"], 1)
        current_page = min(requested_page, pages)
        visible = albums |> Enum.drop((current_page - 1) * per_page) |> Enum.take(per_page)
        {scan, scan_help} = scan_panels(unchecked, path, current_page, per_page)

        body =
          scan_help <>
            notice(params) <>
            group(key, title, visible, total, "") <>
            pagination(path, current_page, pages, per_page)

        page(conn, title, body, false, scan)

      {:error, message} ->
        discovery_error(conn, message, params)
    end
  end

  defp home_page_size do
    default = if @code_reloader, do: 5, else: 20
    bounded_page_size(System.get_env("ARCHIVE_ALBUMS_PER_PAGE"), default)
  end

  defp per_page(params) do
    default = if @code_reloader, do: 5, else: 50
    default = bounded_page_size(System.get_env("ARCHIVE_ALBUMS_PER_PAGE"), default)
    bounded_page_size(params["per_page"], default)
  end

  defp bounded_page_size(value, default) when is_binary(value) do
    case Integer.parse(value) do
      {size, ""} when size in 1..200 -> size
      _ -> default
    end
  end

  defp bounded_page_size(_, default), do: default

  defp positive_integer(value, default) when is_binary(value) do
    case Integer.parse(value) do
      {integer, ""} when integer > 0 -> integer
      _ -> default
    end
  end

  defp positive_integer(_, default), do: default

  defp pagination(path, current_page, pages, per_page) do
    previous =
      if current_page > 1,
        do: page_link(path, "Previous", "previous", current_page - 1, per_page),
        else: ""

    next =
      if current_page < pages,
        do: page_link(path, "Next", "next", current_page + 1, per_page),
        else: ""

    """
    <nav class='pagination' aria-label='Album pages'>#{previous}<span class='page-number'>Page #{current_page} of #{pages}</span>#{next}</nav>
    <form method='get' action='#{path}' class='per-page'><label>Albums per page<input type='number' name='per_page' min='1' max='200' value='#{per_page}'></label><input type='hidden' name='page' value='1'><button type='submit'>Apply</button></form>
    """
  end

  defp page_link(path, label, class, page, per_page) do
    href = e("#{path}?page=#{page}&per_page=#{per_page}")
    "<a class='#{class}' href='#{href}'>#{label}</a>"
  end

  defp notice(params), do: case_notice(params["notice"])
  defp case_notice(n) when is_binary(n), do: "<p role='status'>#{e(n)}</p>"
  defp case_notice(_), do: ""

  def scan_files(conn, params) do
    result =
      Jobs.exclusive(fn ->
        Catalog.refresh_albums(Catalog.root(), Catalog.level())
      end)

    message =
      case result do
        {:ok, _} -> "Files scanned. Album list refreshed."
        {:error, _} -> @files_scan_error
        :busy -> "Finish the current operation before scanning files."
        _ -> "Files scan failed. Please retry."
      end

    redirect(conn, to: list_location(params, message))
  rescue
    _ ->
      redirect(conn, to: list_location(params, @files_scan_error))
  end

  defp list_location(params, message) do
    path = if params["return_to"] in @list_paths, do: params["return_to"], else: "/"

    query =
      if path == "/" do
        %{"notice" => message}
      else
        %{
          "page" => positive_integer(params["page"], 1),
          "per_page" => bounded_page_size(params["per_page"], per_page(%{})),
          "notice" => message
        }
      end

    path <> "?" <> URI.encode_query(query)
  end

  def scan(conn, params) do
    result =
      Jobs.exclusive(fn ->
        case Catalog.refresh_albums(Catalog.root(), Catalog.level()) do
          {:ok, albums} ->
            if Map.has_key?(groups_for(albums), :unchecked) do
              :unchecked
            else
              MemoriesArchiver.scan()
              :requested
            end

          {:error, message} ->
            {:error, message}
        end
      end)

    case result do
      :unchecked ->
        redirect(conn, to: list_location(params, "Finish unchecked albums before scanning."))

      :busy ->
        redirect(
          conn,
          to: list_location(params, "Finish the current operation before scanning.")
        )

      {:error, _} ->
        redirect(conn, to: list_location(params, @library_scan_error))

      :requested ->
        redirect(
          conn,
          to:
            list_location(
              params,
              "Scan requested. Wait for Immich to index new files before syncing."
            )
        )
    end
  rescue
    _ ->
      redirect(
        conn,
        to: list_location(params, "Scan failed. Check Immich connectivity and API permissions.")
      )
  end

  defp resolve(id) do
    with {:ok, n} <- Base.url_decode64(id, padding: false),
         true <- String.valid?(n),
         true <- Catalog.album?(Catalog.root(), n, Catalog.level()),
         do: {:ok, n, Path.join(Catalog.root(), n)}
  end

  defp missing_album?(id) do
    with {:ok, name} <- Base.url_decode64(id, padding: false),
         true <- String.valid?(name),
         true <- Catalog.missing_album?(Catalog.root(), name, Catalog.level()) do
      true
    else
      _ -> false
    end
  end

  defp missing_album(conn) do
    body =
      "<p role='status'>This album was in the last file snapshot, but its folder is no longer available. Use Scan files to refresh the list; missing folders cannot be checked or synced.</p>" <>
        form("/scan-files", "Scan files", "<input type='hidden' name='return_to' value='/'>") <>
        "<form method='get' action='/'><button type='submit'>Return to albums</button></form>"

    conn
    |> put_status(404)
    |> page("Album no longer available", body, false)
  end

  def album(conn, %{"id" => id} = p) do
    case resolve(id) do
      {:ok, n, path} ->
        job = Jobs.get(n)
        files = if job.status == :running, do: [], else: Catalog.files(path)
        fs = album_flags(review_marks(), n)
        # A later single-file edit supersedes a prior check completion message.
        job = if job.status == :done and :checked not in fs, do: %{status: :idle}, else: job
        d = length(Path.split(n))
        u = url(n)

        check_label = if :checked in fs, do: "Re-check", else: "Check"

        actions =
          if job.status in [:ask, :running],
            do:
              "<button disabled>#{check_label}</button><small>Finish the current operation before starting another check.</small>",
            else:
              form(u <> "/check", check_label) <>
                if(d >= Catalog.level(), do: sync_control(n, fs, files), else: "")

        inventory =
          if job.status == :running do
            ""
          else
            inventory(files, u)
          end

        page(
          conn,
          n,
          "<nav>#{flags(fs)} #{actions}</nav>#{notice(p)}#{progress(job, u)}<small>Check reviews this folder and its subfolders. Sync adds or removes Immich album members without deleting media files.</small>#{inventory}",
          job.status == :running
        )

      _ ->
        if missing_album?(id) do
          missing_album(conn)
        else
          send_resp(conn, 404, "Album not found")
        end
    end
  end

  @batch_size 24
  defp inventory([], _), do: "<h2>Files · 0</h2>"

  defp inventory(files, url) do
    rows =
      Enum.map_join(files, fn file ->
        "<li class='asset'><span>#{e(file)}</span><small data-capture='#{Base.url_encode64(file, padding: false)}'>Loading…</small><small class='presence'>Checking Immich…</small></li>"
      end)

    """
    <div class='row'><h2>Files · #{length(files)}</h2><small>EXIF capture time</small></div>
    <small id='index-summary' role='status'>Verifying files in Immich…</small>
    <noscript>Enable JavaScript to verify Immich files and load capture times.</noscript>
    <ul class='inventory'>#{rows}</ul>
    <template id='editor'>
      <form class='date-editor'>
        <label class='picker'>Capture date and time<input type='datetime-local' name='value' step='1' min='0001-01-01T00:00' max='9999-12-31T23:59:59' required></label>
        #{offset_picker("", false)}
        <button type='submit'>Save</button><button type='button'>Cancel</button>
        <small>Changing the UTC offset does not shift the clock. Unknown removes the capture offset. Run Check again before scanning or syncing. Immich is not updated here.</small>
        <small role='status'></small>
      </form>
    </template>
    <script>
    (async () => {
      const rows = Array.from(document.querySelectorAll('[data-capture]'));
      const labels = {missing:'No capture date', unreadable:'Could not read'};
      const sync = document.querySelector('[data-sync]');
      const summary = document.querySelector('#index-summary');
      let present = 0;
      const csrf = '#{Plug.CSRFProtection.get_csrf_token()}';
      function displayDate(row, value, offset) {
        row.dataset.state = labels[value] ? value : 'dated';
        row.textContent = labels[value] || value;
        if (value === 'unreadable') return;
        const zone = document.createElement('span');
        zone.className = 'zone';
        zone.textContent = offset === null ? 'Video · offset skipped' : (offset ? 'UTC' + offset : 'Offset unknown');
        row.append(zone);
        if (!document.querySelector('[name=answer]')) allowEdit(row, value, offset);
      }
      function allowEdit(row, value, offset) {
        const item = row.closest('li');
        const button = document.createElement('button');
        button.type = 'button';
        button.className = 'date-action';
        button.textContent = value === 'missing' ? 'Add date' : 'Edit date';
        button.setAttribute('aria-label', button.textContent + ' for ' + item.querySelector('span').textContent);
        row.after(button);
        button.onclick = () => {
          const form = document.querySelector('#editor').content.firstElementChild.cloneNode(true);
          const input = form.elements.value;
          const cancel = form.querySelector('[type=button]');
          const status = form.querySelector('[role=status]');
          const save = form.querySelector('[type=submit]');
          if (value !== 'missing') input.value = value.replace(' ', 'T');
          const zone = form.elements.offset;
          if (offset && !Array.from(zone.options).some(o => o.value === offset)) zone.add(new Option('UTC' + offset, offset));
          const video = offset === null;
          zone.value = offset || '';
          if (video) {
            zone.closest('label').remove();
            form.querySelector('small').textContent = 'Video: only the date and time are editable. Run Check again after saving.';
          }
          const initial = input.value;
          save.disabled = true;
          zone.onchange = input.oninput = () => { save.disabled = !input.value || (input.value === initial && (video || zone.value === offset)); };
          button.hidden = true;
          item.append(form);
          input.focus({preventScroll:true});
          cancel.onclick = () => {form.remove(); button.hidden = false; button.focus({preventScroll:true})};
          form.onkeydown = event => { if (event.key === 'Escape') cancel.click(); };
          form.onsubmit = async event => {
            event.preventDefault();
            if (save.disabled) return;
            save.disabled = cancel.disabled = zone.disabled = input.disabled = true;
            status.textContent = 'Saving…';
            try {
              const body = new URLSearchParams({file:row.dataset.capture, previous:value, value:input.value, old_offset:offset, offset:zone.value});
              if (video) { body.delete('offset'); body.delete('old_offset'); }
              const response = await fetch('#{url}/date', {method:'POST', headers:{'x-csrf-token':csrf}, body});
              const result = await response.json();
              if (!response.ok) {
                status.textContent = result.error;
                return;
              }
              form.remove(); button.remove();
              displayDate(row, result.date, result.offset);
              let note = item.querySelector('.saved');
              if (!note) {note = document.createElement('small'); note.className = 'saved'; note.setAttribute('role','status'); item.append(note);}
              note.textContent = 'Saved · Run Check again';
              const badge = document.querySelector('.detail nav .badge');
              badge.classList.remove('yes'); badge.textContent = 'EXIF: Not checked';
              document.querySelector('form[action$="/check"] button').textContent = 'Check';
              document.querySelector('section[aria-live]')?.remove();
              if (sync) {
                sync.disabled = true;
                sync.dataset.invalidated = 'true';
                document.getElementById('sync-reason').textContent = 'Run Check again after editing a date.';
              }
            } catch {
              status.textContent = 'Save not confirmed. Refresh to verify the date.';
            } finally {
              save.disabled = cancel.disabled = zone.disabled = input.disabled = false;
            }
          };
        };
      }
      function showIndex(row, result) {
        const label = row.closest('li').querySelector('.presence');
        label.dataset.index = result.status;
        if (result.status === 'present' && result.id) {
          present++;
          label.textContent = 'In Immich · ';
          const code = document.createElement('code');
          code.textContent = result.id;
          label.append(code);
        } else {
          label.textContent = {missing:'Not indexed in Immich', ambiguous:'Multiple Immich matches'}[result.status] || 'Immich lookup unavailable';
        }
      }
      async function load(kind) {
      for (let i = 0; i < rows.length;) {
        const body = new URLSearchParams();
        const batch = [];
        do {
          const row = rows[i++];
          batch.push(row);
          body.append('files[]', row.dataset.capture);
        } while (i < rows.length && batch.length < #{@batch_size} &&
                 body.toString().length + rows[i].dataset.capture.length < 4000);
        try {
          const response = await fetch('#{url}/' + kind, {method:'POST', body,
            headers: {'x-csrf-token':'#{Plug.CSRFProtection.get_csrf_token()}'}});
          if (!response.ok) throw new Error();
          const dates = await response.json();
          if (kind === 'presence') {
            batch.forEach((row, index) => showIndex(row, dates[index]));
            summary.textContent = `${present} of ${rows.length} in Immich · ${i} verified`;
            continue;
          }
          batch.forEach((row, index) => {
            displayDate(row, dates[index].date, dates[index].offset);
          });
        } catch {
          if (kind === 'presence') batch.forEach(row => showIndex(row, {status:'unavailable'}));
          else batch.forEach(row => {row.textContent = 'Load failed · refresh to retry'; row.dataset.state = 'unreadable'});
        }
      }
      }
      load('dates');
      await load('presence');
      const complete = present === rows.length;
      if (sync && !sync.dataset.invalidated) {
        sync.disabled = !complete;
        const reasons = [];
        for (const [state, message] of Object.entries({missing:'not indexed — refresh after scanning', ambiguous:'with multiple matches — resolve duplicates', unavailable:'unverified — check the connection and retry'})) {
          const count = document.querySelectorAll(`[data-index="${state}"]`).length;
          if (count) reasons.push(`${count} ${message}`);
        }
        document.getElementById('sync-reason').textContent = complete ? '' : 'Sync unavailable: ' + reasons.join('; ') + '.';
      }
      summary.textContent = `${present} of ${rows.length} in Immich.` +
        (complete ? '' : ' Each file needs one exact match.');
    })();
    </script>
    """
  end

  def edit_date(
        conn,
        %{"id" => id, "file" => file, "previous" => previous, "value" => value} = params
      )
      when is_binary(file) and is_binary(value) and is_binary(previous) do
    with {:ok, name, path} <- resolve(id),
         {:ok, relative} <- Base.url_decode64(file, padding: false),
         true <- String.valid?(relative) do
      result =
        Jobs.exclusive(fn ->
          MemoriesArchiver.Check.edit_date(
            path,
            relative,
            previous,
            value,
            fn ->
              folder = Path.dirname(Path.join(name, relative))
              Catalog.uncheck!(Catalog.db(), folder)
            end,
            if(Map.has_key?(params, "offset"),
              do: {params["old_offset"], params["offset"]},
              else: :keep
            )
          )
        end)

      case result do
        {:ok, date} ->
          json(conn, %{date: date, offset: params["offset"]})

        :busy ->
          conn
          |> put_status(409)
          |> json(%{error: "Finish the current operation before editing."})

        {:error, :stale} ->
          conn |> put_status(409) |> json(%{error: "The date changed. Refresh before editing."})

        {:error, :verify} ->
          conn
          |> put_status(422)
          |> json(%{
            error:
              "The file was written but its capture time or offset did not match. Refresh and run Check."
          })

        {:error, :write} ->
          conn
          |> put_status(422)
          |> json(%{error: "Could not save. Refresh and run Check to review this file."})

        _ ->
          conn |> put_status(422) |> json(%{error: "Check the date or refresh the file list."})
      end
    else
      _ -> send_resp(conn, 404, "File not found")
    end
  end

  def edit_date(conn, _), do: send_resp(conn, 400, "Invalid edit")

  def dates(conn, params), do: batch(conn, params, &MemoriesArchiver.Check.metadata/2)
  def presence(conn, params), do: batch(conn, params, &MemoriesArchiver.Sync.presence/2)

  defp batch(conn, %{"id" => id, "files" => encoded}, lookup)
       when is_list(encoded) and length(encoded) in 1..@batch_size do
    names =
      Enum.map(encoded, fn
        s when is_binary(s) -> Base.url_decode64(s, padding: false)
        _ -> :error
      end)

    with true <-
           Enum.all?(names, fn
             {:ok, name} -> String.valid?(name)
             _ -> false
           end),
         {:ok, _, path} <- resolve(id) do
      dates = lookup.(path, Enum.map(names, &elem(&1, 1)))
      conn |> put_resp_header("cache-control", "no-store") |> json(dates)
    else
      _ -> send_resp(conn, 400, "Invalid album or files")
    end
  end

  defp batch(conn, _, _), do: send_resp(conn, 400, "Invalid batch")

  # Poll only the in-memory snapshot. Never serialize a continuation, prompt token or task ref.
  def status(conn, %{"id" => id}) do
    with {:ok, name} <- Base.url_decode64(id, padding: false), true <- String.valid?(name) do
      conn |> put_resp_header("cache-control", "no-store") |> json(snapshot(Jobs.get(name)))
    else
      _ -> send_resp(conn, 404, "Album not found")
    end
  end

  @labels %{
    check: "Checking capture dates",
    album: "Opening Immich album",
    lookup: "Finding files in Immich",
    add: "Adding to album",
    remove: "Removing from album",
    done: "Saving results"
  }
  defp snapshot(%{status: :running, progress: %{total: total} = p})
       when is_integer(total) and total > 0 do
    %{
      status: :running,
      label: Map.fetch!(@labels, p.stage),
      current: p.current,
      total: p.total,
      file: Map.get(p, :file, ""),
      percent: div(100 * p.current, p.total)
    }
  end

  defp snapshot(%{status: :running}),
    do: %{status: :running, label: "Preparing…", current: 0, total: nil, file: "", percent: nil}

  defp snapshot(job), do: %{status: job.status}

  defp meter(p) do
    counts = if p.total, do: "#{p.current} of #{p.total} complete", else: "Starting…"
    value = if p.total, do: "value='#{p.current}' max='#{p.total}'", else: ""
    percent = if p.total, do: "#{p.percent}%", else: ""

    """
    <div class='row'><h2 id='phase'>#{e(p.label)}</h2><output id='percent'>#{percent}</output></div>
    <progress aria-labelledby='phase' #{value}></progress>
    <small id='counts'>#{counts}</small><code id='file'>#{e(p.file)}</code>
    """
  end

  defp progress(%{status: :running} = job, _) do
    """
    <section class='meter'>#{meter(snapshot(job))}<small id='connection' role='status'></small></section>
    <script>
    (() => {
      const bar = document.querySelector('progress');
      const text = (id, value) => document.getElementById(id).textContent = value;
      async function poll() {
        try {
          const response = await fetch(location.pathname + '/progress', {cache:'no-store', signal:AbortSignal.timeout(8000)});
          if (!response.ok) throw new Error();
          const job = await response.json();
          if (job.status !== 'running') return location.reload();
          text('connection', '');
          if (job.total) {
            bar.max = job.total;
            bar.value = job.current;
            text('phase', job.label);
            text('percent', job.percent + '%');
            text('counts', job.current + ' of ' + job.total + ' complete');
            text('file', job.file);
          } else {
            bar.removeAttribute('value');
            text('phase', job.label);
            text('percent', '');
            text('counts', 'Starting…');
            text('file', '');
          }
        } catch {
          text('connection', 'Updates interrupted. Retrying…');
          return setTimeout(poll, 3000);
        }
        setTimeout(poll, document.hidden ? 3000 : 400);
      }
      setTimeout(poll, 250);
    })();
    </script>
    """
  end

  defp progress(%{status: :idle}, _), do: ""

  defp progress(%{status: :ask, prompt: p, token: t, progress: progress}, u) do
    summary = if progress, do: meter(snapshot(%{status: :running, progress: progress})), else: ""
    token = "<input type='hidden' name='token' value='#{e(t)}'>"

    field =
      if p[:options],
        do:
          "<select aria-label='Retry method' name='answer'>#{Enum.map_join(p.options, fn {value, label} -> "<option value='#{e(value)}'>#{e(label)}</option>" end)}</select>",
        else: picker(p)

    "<section class='meter'>#{summary}<h2>Review required</h2><p>#{e(p.text)}</p><nav>#{form(u <> "/answer", "Confirm", token <> field)}#{form(u <> "/cancel", "Stop check", token)}</nav></section>"
  end

  defp progress(j, _),
    do:
      "<section aria-live='polite'><strong>#{e(j.status)}</strong><p>#{e(j.message)}</p></section>"

  @offsets ~w(-12:00 -11:00 -10:00 -09:30 -09:00 -08:00 -07:00 -06:00 -05:00 -04:00 -03:30 -03:00 -02:00 -01:00 +00:00 +01:00 +02:00 +03:00 +03:30 +04:00 +04:30 +05:00 +05:30 +05:45 +06:00 +06:30 +07:00 +08:00 +08:45 +09:00 +09:30 +10:00 +10:30 +11:00 +12:00 +12:45 +13:00 +13:45 +14:00)
  defp offset_picker(selected, album?) do
    choices = Enum.uniq(["", "+08:00", "+09:00"] ++ @offsets ++ [selected])

    options =
      Enum.map_join(choices, fn offset ->
        label =
          case offset do
            "" -> "Unknown"
            "+08:00" -> "UTC+08:00 · Taipei"
            "+09:00" -> "UTC+09:00 · Tokyo"
            _ -> "UTC" <> offset
          end

        "<option value='#{e(offset)}'#{if selected == offset, do: " selected"}>#{e(label)}</option>"
      end)

    "<label class='picker offset'>#{if album?, do: "Default album UTC offset", else: "Capture UTC offset"}<select name='offset'>#{options}</select></label>"
  end

  # Only emitted for a first check. A saved Unknown is a deliberate choice.
  defp browser_offset do
    """
    <small class="zone-help" data-zone-source></small>
    <script>
    (() => {
      const form = document.currentScript.closest('form');
      const date = form.elements.answer;
      const select = form.elements.offset;
      const source = form.querySelector('[data-zone-source]');
      const pad = n => String(n).padStart(2, '0');
      function suggest() {
        // Local noon avoids interpreting a date-only ISO string as UTC.
        const day = date.value ? new Date(date.value + 'T12:00:00') : new Date();
        const minutes = -day.getTimezoneOffset();
        if (!Number.isFinite(minutes) || Math.abs(minutes) > 840) return;
        const magnitude = Math.abs(minutes);
        const offset = (minutes < 0 ? '-' : '+') + pad(Math.floor(magnitude / 60)) + ':' + pad(magnitude % 60);
        if (!Array.from(select.options).some(option => option.value === offset)) {
          select.add(new Option('UTC' + offset, offset));
        }
        select.value = offset;
        const zone = Intl.DateTimeFormat().resolvedOptions().timeZone || 'local time';
        source.textContent = `From your browser: ${zone} · ${date.value ? 'album date' : 'today'}. Change if taken elsewhere.`;
      }
      select.addEventListener('change', () => {
        date.removeEventListener('input', suggest);
        source.hidden = true;
      });
      date.addEventListener('input', suggest);
      suggest();
    })();
    </script>
    """
  end

  defp picker(prompt) do
    {label, attrs} =
      case prompt[:kind] do
        :album_date -> {"Album date", "type='date'"}
        :asset_datetime -> {"Capture date and time", "type='datetime-local' step='1'"}
        _ -> {"Date or time", "type='text'"}
      end

    field =
      "<label class='picker'>#{label}<input #{attrs} required name='answer' value='#{e(prompt[:default] || "")}' autocomplete='off'></label>"

    if is_binary(prompt[:offset]) do
      album? = prompt.kind == :album_date

      hint =
        if album?,
          do:
            "Confirm saves this default and fills missing photo offsets in this folder and subfolders. Videos skip timezone handling. Existing offsets and clock times stay unchanged. Unknown skips automatic writes.",
          else: "Offset at capture, not a clock conversion. Unknown clears this photo’s offset."

      browser = if album? && prompt[:browser_default], do: browser_offset(), else: ""

      field <>
        offset_picker(prompt.offset, album?) <>
        browser <> "<small class='zone-help'>#{hint}</small>"
    else
      field
    end
  end

  def act(conn, %{"id" => id, "operation" => op} = p) do
    case resolve(id) do
      {:ok, n, path} ->
        depth = length(Path.split(n))
        level = Catalog.level()

        result =
          case op do
            "answer" ->
              answer = p["answer"] || ""
              input = if Map.has_key?(p, "offset"), do: {answer, p["offset"]}, else: answer
              Jobs.answer(n, p["token"], input)

            "cancel" ->
              Jobs.cancel(n, p["token"])

            "check" ->
              Jobs.start(
                n,
                fn ->
                  Catalog.uncheck!(Catalog.db(), n)
                  :ok
                end,
                fn r -> Workflow.check(n, path, r) end
              )

            "sync" when depth >= level ->
              Jobs.start(
                n,
                fn ->
                  if :checked in album_flags(review_marks(), n),
                    do: :ok,
                    else: :unchecked
                end,
                fn r -> Workflow.sync(n, path, r) end
              )

            _ ->
              :invalid
          end

        msg =
          case result do
            :ledger_error -> "?notice=Cannot+access+the+check+ledger.+Please+retry."
            :unchecked -> "?notice=Run+Check+first."
            :busy -> "?notice=Another+operation+is+open.+Finish+or+stop+it+first."
            :stale -> "?notice=This+prompt+has+already+changed."
            :ok -> ""
            _ -> "?notice=Operation+not+available+for+this+album."
          end

        redirect(conn, to: url(n) <> msg)

      _ when op == "cancel" ->
        with {:ok, n} <- Base.url_decode64(id, padding: false),
             true <- String.valid?(n),
             :ok <- Jobs.cancel(n, p["token"]) do
          redirect(conn, to: "/")
        else
          _ -> send_resp(conn, 404, "Album not found")
        end

      _ ->
        send_resp(conn, 404, "Album not found")
    end
  end
end
