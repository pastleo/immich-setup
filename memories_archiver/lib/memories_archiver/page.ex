defmodule MemoriesArchiver.Page do
  use Phoenix.Controller, formats: [:html], layouts: []
  alias MemoriesArchiver.{Catalog, Jobs, Workflow}
  defp e(x), do: x |> to_string() |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
  defp url(n), do: "/albums/" <> Base.url_encode64(n, padding: false)

  defp form(action, label, inside \\ "", attrs \\ ""),
    do:
      "<form method='post' action='#{action}'><input type='hidden' name='_csrf_token' value='#{e(Plug.CSRFProtection.get_csrf_token())}'>#{inside}<button#{attrs}>#{e(label)}</button></form>"

  defp page(conn, title, body, refresh \\ false),
    do:
      html(conn, """
      <!doctype html><html lang='en'><head><meta charset='utf-8'><meta name='viewport' content='width=device-width,initial-scale=1'>#{if refresh, do: "<noscript><meta http-equiv='refresh' content='2'></noscript>"}<title>#{e(title)} · MemoriesArchiver</title><style>
      *{box-sizing:border-box}body{max-width:960px;margin:0 auto;background:#f7f6f1;color:#173b33;padding:clamp(18px,4vw,48px);font:16px/1.55 system-ui}header,nav,.row{display:flex;align-items:center;gap:12px;flex-wrap:wrap}header{border-bottom:1px solid #c8d3cb;padding-bottom:12px}a{color:#185a4c}h1{font:normal clamp(30px,6vw,55px) Georgia;margin:.6em 0;overflow-wrap:anywhere}h2{font-size:20px}section,li{background:white;border:1px solid #d6dfd7;padding:14px 18px;border-radius:8px;margin:8px 0}ul{padding:0;list-style:none}li{overflow-wrap:anywhere}.row a{margin-right:auto}button,input,select{font:inherit;border-radius:6px;padding:8px 12px;border:1px solid #a8b7ac}button{background:#17574a;color:white;cursor:pointer}small{color:#53685f}label{display:block;margin-bottom:8px}code{overflow-wrap:anywhere}p{white-space:pre-line}.badge{border-radius:18px;background:#eaf0eb;padding:3px 10px;font-size:13px}
      .meter{background:#fff;border:1px solid #c6dbd3;border-radius:16px;padding:clamp(16px,4vw,28px);margin:22px 0;overflow-wrap:anywhere}
      .meter h2{margin:0;font-size:19px}.meter .row{justify-content:space-between}
      .meter output{font:500 24px Georgia;color:#17574a}.meter progress{width:100%;height:14px;accent-color:#197458;margin:12px 0 6px}
      .meter code{display:block;margin:6px 0;color:#35564e;white-space:pre-wrap}.meter small{font-variant-numeric:tabular-nums}
      .meter form{display:flex;gap:8px;flex-wrap:wrap;max-width:100%}.meter input,.meter select{min-width:0;max-width:100%;box-sizing:border-box}
      button{cursor:pointer}button:hover{background:#103e33}form[action$='/cancel'] button{color:#783b27;background:#f9eee8}
      section p{overflow-wrap:anywhere}nav form{max-width:100%}
      .asset{display:flex;flex-wrap:wrap;align-items:baseline;justify-content:space-between;gap:4px 16px}
      .asset span{min-width:0;white-space:pre-wrap}.asset small{white-space:nowrap;font-variant-numeric:tabular-nums;color:#17634d}
      .asset small[data-state=missing]{color:#87550d}.asset small[data-state=unreadable]{color:#943f30}
      .meter form[action$='/answer']{flex:1 1 310px;align-items:end}
      .picker{flex:1 1 235px;min-width:0;max-width:100%;font-weight:600;font-size:14px;margin:0;color:#255646}
      .picker input{display:block;width:100%;margin-top:6px;padding:10px 8px;border:1px solid #8ea99f;background:#f3f9f5;color:#173b33;font:normal 16px system-ui;font-variant-numeric:tabular-nums;min-height:46px;accent-color:#17574a}
      .picker input:focus-visible{outline:3px solid #b5e4d3;outline-offset:2px;border-color:#17574a}
      .meter nav{align-items:end}.meter button{min-height:46px}.meter h2:not(:first-child){margin-top:18px}
      @media(max-width:500px){.meter nav{gap:8px}.meter form[action$='/answer'] button,.meter form[action$='/cancel'],.meter form[action$='/cancel'] button{width:100%}}
      button:disabled{background:#e4e8e5;color:#57625c;border-color:#c7cec9;cursor:not-allowed}
      .done{border-top:2px solid #bdccc5;margin-top:36px;padding-top:16px}.done li{background:#edf2ed}
      .asset .presence{width:100%;white-space:normal;overflow-wrap:anywhere}.presence code{font-size:12px}
      .presence[data-index=missing],.presence[data-index=ambiguous],.presence[data-index=unavailable]{color:#874416}
      #index-summary{display:block;margin-top:8px}.scan-help{max-width:62ch;margin:0}
      </style>#{refresh_script()}</head>
      <body><header><a href='/'>MemoriesArchiver</a> / Photo archive</header><main><h1>#{e(title)}</h1>#{body}</main></body></html>
      """)

  if Application.compile_env(
       :memories_archiver,
       [MemoriesArchiver.Endpoint, :code_reloader],
       false
     ) do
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
      "<span class='badge'>#{if :checked in fs, do: "EXIF: Checked", else: "EXIF: Not checked"}</span><span class='badge'>#{if :synced in fs, do: "Immich: Synced", else: "Immich: Not synced"}</span>"

  defp groups do
    marks = review_marks()

    Catalog.albums(Catalog.root(), Catalog.level())
    |> Enum.map(&{&1, album_flags(marks, &1)})
    |> Enum.group_by(fn {_, fs} ->
      cond do
        :checked not in fs -> :unchecked
        :synced in fs -> :done
        true -> :ready
      end
    end)
  end

  defp group(_, _, []), do: ""

  defp group(key, title, albums) do
    rows =
      Enum.map_join(albums, fn {n, fs} ->
        "<li class='row'><a href='#{url(n)}'>#{e(n)}</a>#{flags(fs)}</li>"
      end)

    "<div class='#{key}'><h2>#{title} · #{length(albums)}</h2><ul>#{rows}</ul></div>"
  end

  def show(conn, params) do
    groups = groups()
    unchecked = Map.get(groups, :unchecked, [])

    scan =
      if unchecked == [] do
        form("/scan", "Scan library in Immich")
      else
        """
        <button disabled>Scan library in Immich</button>
        <p class='scan-help'>Finish checking all albums before scanning. Immich may save capture dates from EXIF in its database when it indexes files. Later corrections to the files may not carry over.</p>
        """
      end

    page(conn, "Albums", """
    <nav>#{scan}</nav>#{notice(params)}
    #{group(:ready, "Checked · Not synced", Map.get(groups, :ready, []))}
    #{group(:unchecked, "Needs checking", unchecked)}
    #{group(:done, "Done", Map.get(groups, :done, []))}
    """)
  end

  defp notice(params), do: case_notice(params["notice"])
  defp case_notice(nil), do: ""
  defp case_notice(n), do: "<p role='status'>#{e(n)}</p>"

  def scan(conn, _) do
    result =
      Jobs.exclusive_scan(fn ->
        if Map.has_key?(groups(), :unchecked) do
          :unchecked
        else
          MemoriesArchiver.scan()
          :requested
        end
      end)

    case result do
      :unchecked ->
        redirect(conn, to: "/?notice=Finish+unchecked+albums+before+scanning.")

      :busy ->
        redirect(conn, to: "/?notice=Finish+the+current+operation+before+scanning.")

      :requested ->
        redirect(conn,
          to: "/?notice=Scan+requested.+Wait+for+Immich+to+index+new+files+before+syncing."
        )
    end
  rescue
    _ ->
      redirect(conn, to: "/?notice=Scan+failed.+Check+Immich+connectivity+and+API+permissions.")
  end

  defp resolve(id) do
    with {:ok, n} <- Base.url_decode64(id, padding: false),
         true <- String.valid?(n),
         true <- Catalog.album?(Catalog.root(), n, Catalog.level()),
         do: {:ok, n, Path.join(Catalog.root(), n)}
  end

  def album(conn, %{"id" => id} = p) do
    case resolve(id) do
      {:ok, n, path} ->
        job = Jobs.get(n)
        files = if job.status == :running, do: [], else: Catalog.files(path)
        fs = album_flags(review_marks(), n)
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
        send_resp(conn, 404, "Album not found")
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
    <ul>#{rows}</ul>
    <script>
    (async () => {
      const rows = Array.from(document.querySelectorAll('[data-capture]'));
      const labels = {missing:'No capture date', unreadable:'Could not read'};
      const sync = document.querySelector('[data-sync]');
      const summary = document.querySelector('#index-summary');
      let present = 0;
      function showIndex(row, result) {
        const label = row.nextElementSibling;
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
            const value = dates[index];
            row.dataset.state = labels[value] ? value : 'dated';
            row.textContent = labels[value] || value;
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
      if (sync) {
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

  def dates(conn, params), do: batch(conn, params, &MemoriesArchiver.Check.capture_dates/2)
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

  defp picker(prompt) do
    {label, attrs} =
      case prompt[:kind] do
        :album_date -> {"Album date", "type='date'"}
        :asset_datetime -> {"Capture date and time", "type='datetime-local' step='1'"}
        _ -> {"Date or time", "type='text'"}
      end

    "<label class='picker'>#{label}<input #{attrs} required name='answer' value='#{e(prompt[:default] || "")}' autocomplete='off'></label>"
  end

  def act(conn, %{"id" => id, "operation" => op} = p) do
    case resolve(id) do
      {:ok, n, path} ->
        depth = length(Path.split(n))
        level = Catalog.level()

        result =
          case op do
            "answer" ->
              Jobs.answer(n, p["token"], p["answer"] || "")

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
