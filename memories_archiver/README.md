# MemoriesArchiver

**Version 0.4.0** · Basic auth or OAuth2 Proxy. After the release build succeeds, use this line in `compose.yml`:

```yaml
image: ghcr.io/pastleo/memories-archiver:v0.4.0
```

Phoenix operator UI for one Immich external library. [Install in your existing Immich stack](#production-installation) or jump to the [album workflow](#album-workflow).

## Production installation

Keep **one `compose.yml`**. Add a service under the existing `services:`. No override flags or production checkout are required for the published image. Keep `.env.memories_archiver` next to `compose.yml`. OAuth2 Proxy also needs `.env.memories_archiver_proxy`.

**Choose one authentication setup.** Steps 3–7 below use built-in Basic auth. For single sign-on, follow steps 1–2, use [OAuth2 Proxy](#oauth2-proxy) instead of steps 3–7, then follow the same backup guidance. Do not combine the two service definitions.

### 1. Check the existing stack

Run commands from the same directory, as the same Podman user and with the same project name you already use for Immich. Back up `compose.yml`, `.env`, your media, the Immich database and any Ruby marker lists. Stop concurrent Ruby checks and syncs. Test with copies first.

```sh
podman-compose ps
podman-compose config >/dev/null
```

- This template assumes the existing `immich-server` is on the default Compose network, listens on port `2283`, and mounts `${EXTERNAL_PATH}:/external:ro`. Keep that mount read-only. `EXTERNAL_PATH` must point to the existing external library, **not** `UPLOAD_LOCATION`. Check that the host directory exists and contains the intended albums before starting.
- If the server uses a custom network, join that network too. If Immich reports a different container path, set `EXTERNAL_LIBRARY_CONTAINER_PATH` to that path in the app env file. The archiver can still read its own mount at `/external`.
- The image runs as container root. Under rootless Podman, container UID 0 maps to the host Podman user (e.g. UID 1000), so bind-mounted `./memories-archiver-state` and the media mount are therefore writable when owned by that host user. Create `./memories-archiver-state` first with `mkdir -p ./memories-archiver-state` (as the Podman user) — Podman does not auto-create a missing bind-mount source. This root behavior is rootless-Podman-only and is not rootful Docker, where container root is host root. For edits it also needs write access to files and their containing directories. Do not recursively change archive ownership or relabel a shared library blindly.

### 2. Choose an image

The Linux x86-64 image tag comes from `version` in `memories_archiver/mix.exs`. Each manual build publishes `v0.4.0` and `sha-<full-commit>` for the same image. Bump the version and update the examples before publishing a new release. To publish your own, put the reviewed commit on GitHub `main`, then select **Actions → Build memories-archiver image → Run workflow → main**. The workflow needs package write access. It builds the Phoenix release, checks ExifTool, SQLite and curl, and publishes to GHCR. It does not deploy to the server. For a private package, run `podman login ghcr.io` as the deployment user with package read access. No host Elixir or ExifTool installation is needed.

Both templates default to `v0.4.0`. To pin an immutable build instead, add this optional override to the **existing project `.env`**, replacing `<digest>` with the 64 hexadecimal digits from the workflow summary. **An existing `ARCHIVE_IMAGE` overrides the default**: remove it or update it when upgrading. Keep the existing `EXTERNAL_PATH` and other Immich settings. Compose uses this file for YAML interpolation; the service env file in step 3 is separate.

```dotenv
ARCHIVE_IMAGE=ghcr.io/pastleo/memories-archiver@sha256:<digest>
```

For a local build instead, skip `ARCHIVE_IMAGE` and use the alternative in step 4.

### 3. Create `.env.memories_archiver`

Create it once without truncating any existing file. Keep it out of Git, shared logs and screenshots. Use a private editor to enter the values; do not leave any required field empty.

```sh
(umask 077; touch .env.memories_archiver)
chmod 600 .env.memories_archiver
```

```dotenv
# .env.memories_archiver — required
SECRET_KEY_BASE=
ARCHIVE_PASSWORD=
IMMICH_KEY=
LIBRARY_ID=

# Optional defaults for YYYY/MM-DD Event folders
EXTERNAL_LIBRARY_CONTAINER_PATH=/external
EXTERNAL_LIBRARY_ALBUM_LEVEL=2
```

- `SECRET_KEY_BASE`: generate once with `openssl rand -hex 64` and store the output privately. Keep it stable across restarts.
- `ARCHIVE_PASSWORD`: a separate strong password for the web UI. The Basic auth username is `leo`. Random hex avoids interpolation and quoting issues.
- `IMMICH_KEY`: a dedicated key belonging to the intended album owner. The tested permission set is listed under [Run](#run). Allow library scans, asset lookup, album reading/creation and membership changes, not asset deletion.
- `LIBRARY_ID`: the external library ID in Immich, not an album ID, name or path. Confirm the account and external library before making changes. If migrating a custom Ruby layout, carry over the matching `EXTERNAL_LIBRARY_ALBUM_LEVEL` and `EXTERNAL_LIBRARY_ALBUM_DATE_REGEX` settings.

### 4. Edit `compose.yml`

Merge this example into the existing file. **Do not duplicate the top-level keys**: copy the indented `memories-archiver:` block alongside `immich-server:`. Keep every original service and volume. The initial media mount is read-only for inspection; the `./memories-archiver-state` bind mount stays writable.

```yaml
services:
  memories-archiver:
    image: ${ARCHIVE_IMAGE:-ghcr.io/pastleo/memories-archiver:v0.4.0}
    restart: always
    env_file:
      - ./.env.memories_archiver
    environment:
      ARCHIVE_BIND: 0.0.0.0
      PORT: "8884"
      IMMICH_URL: http://immich-server:2283
      MEMORIES: /external
      ARCHIVE_DB_PATH: /var/lib/memories-archiver/memories_archiver.sqlite3
    volumes:
      - "${EXTERNAL_PATH:?Set EXTERNAL_PATH in .env}:/external:ro"
      - ./memories-archiver-state:/var/lib/memories-archiver
    ports:
      - "127.0.0.1:8884:8884"
    healthcheck:
      test: ["CMD-SHELL", "curl -s -o /dev/null -w '%{http_code}' --max-time 4 http://127.0.0.1:8884/ | grep -qx 401"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 30s
```

Add `./memories-archiver-state/` to `.gitignore` in the production directory.

**Local build alternative:** replace only the `image:` line with this block, using the absolute path to the reviewed app directory containing the Dockerfile. Build with `podman-compose build memories-archiver` instead of pulling.

```yaml
    build:
      context: /absolute/path/to/immich-setup/memories_archiver
```

### 5. Optional: import existing Ruby markers

Skip this step for a fresh ledger. Copy the Ruby lists from `ops/ext_lib_exif_datetime/checked-albums.txt` and `ops/ext_lib_folder_albums/synced-albums.txt` into `./legacy/` beside `compose.yml`. Use readable snapshots of regular files, not directories or symlinks. If one list is absent, create an empty **snapshot** for it, never truncate a live marker. Only import flags that still reflect the library.

Merge the two variables and two mounts below into the service’s **existing** `environment:` and `volumes:` sections, keeping all step 4 entries. Do not add another service or duplicate keys.

```yaml
    environment:
      CHECKED_ALBUMS_FILE: /legacy/checked-albums.txt
      SYNCED_ALBUMS_FILE: /legacy/synced-albums.txt
    volumes:
      - ./legacy/checked-albums.txt:/legacy/checked-albums.txt:ro
      - ./legacy/synced-albums.txt:/legacy/synced-albums.txt:ro
```

Startup seeds the SQLite ledger. Confirm the flags, then remove these four optional entries before recreating the service. Web actions do not update the original Ruby lists.

### 6. Start only MemoriesArchiver and inspect it

```sh
podman-compose config >/dev/null &&
podman-compose pull memories-archiver &&
podman-compose up -d --no-deps memories-archiver
podman-compose ps
podman-compose exec -T memories-archiver sh -ec 'id; exiftool -ver; test -r "$MEMORIES"; test -f "$ARCHIVE_DB_PATH"; sqlite3 -readonly "$ARCHIVE_DB_PATH" "pragma quick_check"'
curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8884/
```

Expect `ok` from SQLite and **401** without credentials. Health checks only verify the auth gate. Do not share rendered Compose output: it can contain secrets. If 8884 is occupied, change only the host port in `ports:` and adjust the host-side checks and tunnel.

From your laptop, substitute your server in `ssh -N -L 8884:127.0.0.1:8884 user@server`, then open `http://127.0.0.1:8884/` and sign in as `leo`. Alternatively use a protected private TLS proxy. Do not expose Basic auth over public HTTP. Confirm familiar albums, capture dates, imported marks and Immich matches. **Read-only media does not block SQLite changes or Immich API calls.** Avoid Check, edits, scans and syncs during inspection.

### 7. Enable edits and use normal stack commands

After verifying backups and permissions, change **only the archiver’s** media mount from `:/external:ro` to `:/external:rw`. Keep Immich’s `:ro`. Apply the edit without restarting Immich:

```sh
podman-compose config >/dev/null &&
podman-compose up -d --no-deps --force-recreate memories-archiver
```

Try the [workflow](#album-workflow) on a disposable album first. With everything in the same `compose.yml`, normal `podman-compose up -d` and `podman-compose down` now include MemoriesArchiver. **`down` stops the whole stack**; avoid it during an active review or for an archiver-only change. Never delete `./memories-archiver-state`.

### 8. Back up, update or roll back

- Stop only the app with `podman-compose stop memories-archiver` before snapshotting `./memories-archiver-state`, including SQLite journals/WAL. Keep consistent backups of the media, Immich database, protected env files and marker snapshots. Restart with `podman-compose up -d --no-deps memories-archiver`.
- To upgrade, record the old digest, update `ARCHIVE_IMAGE` in `.env`, pull as in step 6 and recreate as in step 7. Repeat the checks. For rollback, restore the previous digest and a compatible ledger snapshot if necessary. Reverting the image does not undo EXIF writes or Immich membership changes.
- To remove the app, run `podman-compose stop memories-archiver`, identify the stopped archiver container with `podman ps -a`, and run `podman rm <archiver-container-id>` **before** removing its service block. Preserve `./memories-archiver-state` and backups. Leave all Immich services and mounts intact.

## OAuth2 Proxy

Requires an image built with `ARCHIVE_AUTH` support; the original `4c19081` release requires Basic auth. Do not blank the password to disable it. Basic auth remains the default if `ARCHIVE_AUTH` is absent. In proxy mode, **every allowed email has full operator access**, including media edits and Immich API operations.

1. Keep the project `.env` and check any optional `ARCHIVE_IMAGE` override from step 2. Create `.env.memories_archiver` with mode 0600 as in step 3. Use this variant, not the Basic auth template. Keep the same `SECRET_KEY_BASE` when migrating. Fill all empty values privately.

```dotenv
ARCHIVE_AUTH=oauth2-proxy
SECRET_KEY_BASE=
IMMICH_KEY=
LIBRARY_ID=
```

2. Create a separate mode-0600 `.env.memories_archiver_proxy` beside it. Adapt your existing proxy settings; this example uses GitHub. Register the exact HTTPS callback with the provider, set a unique cookie secret (generate locally with `openssl rand -base64 32`), and replace the example hostname. Do not share Immich’s `.env` or the app’s secrets with the proxy.

```dotenv
OAUTH2_PROXY_PROVIDER=github
OAUTH2_PROXY_CLIENT_ID=
OAUTH2_PROXY_CLIENT_SECRET=
OAUTH2_PROXY_COOKIE_SECRET=
OAUTH2_PROXY_COOKIE_NAME=_memories_archiver_oauth
OAUTH2_PROXY_COOKIE_SECURE=true
OAUTH2_PROXY_REDIRECT_URL=https://archive.example.org/oauth2/callback
```

3. Create the admin-managed `../oauth2_proxies_admin/proxies/memories_archiver_oauth2_proxy/emails` file, readable by the proxy, with one authorized email per line. Do not add a wildcard email domain or skip-auth routes. Merge these services into the existing `compose.yml`. Use a free host port in place of 12008 if needed. Point the trusted HTTPS frontend on this host at `127.0.0.1:12008`, preserving the host and setting forwarded headers itself.

```yaml
services:
  memories-archiver-proxy:
    image: quay.io/oauth2-proxy/oauth2-proxy:v7.15.6
    container_name: memories_archiver_oauth2_proxy
    env_file:
      - ./.env.memories_archiver_proxy
    environment:
      OAUTH2_PROXY_HTTP_ADDRESS: "0.0.0.0:4180"
      OAUTH2_PROXY_UPSTREAMS: http://127.0.0.1:8884
      OAUTH2_PROXY_REVERSE_PROXY: "true"
      OAUTH2_PROXY_PASS_USER_HEADERS: "true"
      OAUTH2_PROXY_PASS_BASIC_AUTH: "false"
      OAUTH2_PROXY_AUTHENTICATED_EMAILS_FILE: /allowed/emails
    volumes:
      - ../oauth2_proxies_admin/proxies/memories_archiver_oauth2_proxy:/allowed:ro
    ports:
      - "127.0.0.1:12008:4180"
    restart: always

  memories-archiver:
    image: ${ARCHIVE_IMAGE:-ghcr.io/pastleo/memories-archiver:v0.4.0}
    depends_on:
      - memories-archiver-proxy
    network_mode: service:memories-archiver-proxy
    env_file:
      - ./.env.memories_archiver
    environment:
      ARCHIVE_BIND: 127.0.0.1
      PORT: "8884"
      IMMICH_URL: http://immich-server:2283
      MEMORIES: /external
      ARCHIVE_DB_PATH: /var/lib/memories-archiver/memories_archiver.sqlite3
    volumes:
      - "${EXTERNAL_PATH:?Set EXTERNAL_PATH in .env}:/external:ro"
      - ./memories-archiver-state:/var/lib/memories-archiver
    healthcheck:
      test: ["CMD-SHELL", "curl -s -o /dev/null -w '%{http_code}' --max-time 4 http://127.0.0.1:8884/ | grep -qx 403"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 30s
    restart: always
```

The two containers share **only their network namespace**. The proxy joins Immich’s network; the app listens on shared loopback and requires a nonempty `X-Forwarded-Email` from that loopback peer. The header is not a signed credential. Never publish 8884, use host networking, or put unrelated containers in that namespace or a shared pod. Use a Compose implementation supporting `network_mode: service:...` (for Podman, run without a shared pod). If switching from Basic auth, remove the old app port mapping and recreate the app. Step 5’s optional marker mounts still belong on the app only.

4. Start the pair and check both layers. Recreate the app whenever replacing the proxy so it joins the new namespace.

```sh
podman-compose config >/dev/null &&
podman-compose pull memories-archiver-proxy memories-archiver &&
podman-compose up -d memories-archiver-proxy memories-archiver
podman-compose exec -T memories-archiver curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8884/
curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:12008/
```

The app probe must return **403** without a proxy identity. The second probe should show a sign-in page or redirect, never albums. Check in a private browser via HTTPS: a denied account cannot enter, and an allowed account sees Albums without a Basic prompt. Verify the library and permissions before enabling edits as in step 7. Read-only media still permits Immich API operations. To return to Basic auth, restore the entire Basic service and its 401 health check, remove `ARCHIVE_AUTH`, and set a strong `ARCHIVE_PASSWORD`.

## Album workflow

1. Put files under `MEMORIES/YYYY/MM-DD Event/`. Folder names are authoritative. Nested files are included. Immich sees the same tree read-only under `/external` by default.
2. Open any album and choose **Check**. Only this folder and its descendants are reviewed. An interrupted nested check blocks its ancestors until completed, without invalidating siblings. The meter counts completed files, not the current file. The page samples only in-memory job state during processing; fast files may pass between updates. Without JavaScript the page refreshes every two seconds. Review a missing or outlying capture time before writing. Keeping an existing time unchanged skips the write. Stopping at a prompt does not undo earlier changes.
Use **Edit date** or **Add date** on a file to set a local capture time without changing other files. Save writes ExifTool AllDates and verifies the capture time. A write attempt clears review status before changing the file. It does not update existing Immich metadata.

3. Starting another check clears the check mark immediately, including nested checks. Cancelling or failing leaves the album unchecked. A prior sync is still recorded. Recheck after adding or changing files: these marks are not a filesystem watcher.
4. Once all albums are checked, request a library scan and wait for Immich to finish indexing. Immich may store the EXIF date on import. This gate only controls scans requested here, not other tools or scheduled scans.
5. Refresh the album after indexing. Each row shows a unique exact timeline match by path, not a guarantee that metadata is current. **Sync Immich album** needs a checked folder and a match for every file. The server repeats the lookup before creating or modifying an album. This can add and remove album memberships, never delete assets. Operations are not transactional. Only completed passes set flags; flags record historical success, not current freshness.

### File snapshot refresh

The first album list after startup discovers the directory tree. Later GET requests reuse that in-memory directory snapshot and reread completion marks, so marking or unchecking an album takes effect without a filesystem rescan. New folders and removed folders do not appear in the lists until **Scan files** is chosen. Scan files only refreshes directory names: it does not write marks or media and does not call Immich. **Scan library in Immich** also forces a fresh directory scan, rechecks the global unchecked-album gate, and only then requests an Immich scan.

A failed refresh keeps the last good directory list and shows an error with a retry action. If the first discovery fails, the next list request retries instead of treating the library as empty. A cached album whose folder has disappeared gets a recovery 404 with **Scan files** and a return-home button; invalid paths, symlinks, and missing-folder writes remain rejected.

## Album pagination

The home page renders only the first configured number of albums in each category. Headings always show the full category total, and **More** appears only when another album exists. It opens the corresponding full category page:

- `/needs-checking-albums`
- `/checked-but-not-synced-albums`
- `/done-albums`

Each category page renders only its own albums and the current page. Use `?page=N&per_page=N` to navigate; previous and next links preserve `per_page`. The per-page GET form accepts values from 1 through 200. Invalid or malformed values fall back to safe defaults, and out-of-range pages clamp to the last page (or page 1 for an empty category). Only rows on the rendered page are included in the HTML.

With `ARCHIVE_ALBUMS_PER_PAGE` unset, development defaults both the home excerpt and category pages to 5 albums. Test and production default to 20 on home and 50 on category pages. Set `ARCHIVE_ALBUMS_PER_PAGE` to an integer from 1 through 200 in the app environment to override both configured defaults; an invalid value uses the environment's default instead. The category page's GET `per_page` parameter overrides its configured default for that request.

```dotenv
ARCHIVE_ALBUMS_PER_PAGE=50
```

## Capture offsets

Each web check starts with a suggested album date and an optional UTC offset. No matching folder date means a blank required date. A saved numeric offset takes priority. For new albums or a saved Unknown, the browser suggests its offset at local noon on the album date (today until a date is entered). Selecting Unknown skips automatic offset writes for this check; the next check suggests the browser offset again. Confirming saves the default per album path in SQLite. During Check, photos that pass date validation but lack an offset receive the default, including in subfolders. Other photos use it as the initial choice during review. Videos still get date checks but skip UTC offset reads and writes. Unknown clears the saved default without erasing existing tags. Stopping does not undo completed writes. Existing `EXIF:OffsetTimeOriginal` wins. This is a fixed offset at capture, not a named time zone. Unknown is different from UTC and clearing a recorded offset removes that tag. Changing only the offset leaves clock times alone; unrelated digitization and modification offsets are not rewritten. File formats that cannot store this EXIF field may reject the edit.

## Ruby comparison

The web workflow runs a selected album and permits reruns; Ruby iterates unmarked albums. Check uses the same ordered date tags and strict ±90-day window. Unlike the scripts, it skips symlinks and `_original` backups during checks. Do not run both systems concurrently.

`python3 scripts/ruby_parity.py` compares real TIFF edits and simulated Immich membership changes with the original Ruby scripts (Ruby, Mix dependencies and `exiftool` on PATH). It does not load the live API or media. Exit 1 reports differences, not necessarily regressions. Keep these distinctions in mind:

- Missing metadata is distinct from Unix timestamp zero. Invalid calendar dates prompt for correction rather than silently rolling into another month.
- Sync requires an exact path and rejects ambiguous albums and assets. A missing search result does not remove an existing membership for a file still present locally. `/external-old` is not inside `/external`.
- A failed addition stops removals. Bulk results must match the requested IDs before marking success. Check actual Immich membership before retrying partial changes.

## Development

With the same protected environment as below, run `MIX_ENV=dev mix phx.server`. Phoenix recompiles on authenticated requests. Idle visible tabs check the loaded application revision every two seconds; checks use their own progress updates and date prompts keep your edits. Restart after configuration, dependency or supervision changes. Development reload is not included in the production release.

## Run

Elixir from `.tool-versions`, Erlang/OTP 29, ExifTool, GNU `find` (findutils), `mix deps.get`, `mix test`. `mix test --include staging` also expects Greenhouse's three example files and a working API connection. Start with `MIX_ENV=prod mix run --no-halt` after setting these variables via a protected environment file:

- `MEMORIES` absolute host directory, `EXIFTOOL` optional executable path
- `IMMICH_URL` origin without trailing slash, `LIBRARY_ID`, `IMMICH_KEY` (stage permissions: asset.read, asset.view, album.read, album.create, albumAsset.create, albumAsset.delete, library.read, library.update, library.statistics, job.read, queue.read)
- `SECRET_KEY_BASE` from `mix phx.gen.secret`, `ARCHIVE_PASSWORD` for the Basic username `leo`
- `ARCHIVE_BIND` defaults to loopback, `PORT` defaults to 8884. Only bind on an encrypted private network. No public OAuth configured.

On Greenhouse see `~/services/immich-staging/README.md` for deployment, credentials and end-to-end check.