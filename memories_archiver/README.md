# MemoriesArchiver

Phoenix operator UI for one Immich external library. [Install in your existing Immich stack](#production-installation) or jump to the [album workflow](#album-workflow).

## Production installation

Keep **one `compose.yml`**. Add a service under the existing `services:` and one volume under the existing `volumes:`. No override flags or production checkout are required for the published image. The only new configuration file is `.env.memories_archiver`, next to `compose.yml`.

### 1. Check the existing stack

Run commands from the same directory, as the same Podman user and with the same project name you already use for Immich. Back up `compose.yml`, `.env`, your media, the Immich database and any Ruby marker lists. Stop concurrent Ruby checks and syncs. Test with copies first.

```sh
podman-compose ps
podman-compose config >/dev/null
```

- This template assumes the existing `immich-server` is on the default Compose network, listens on port `2283`, and mounts `${EXTERNAL_PATH}:/external:ro`. Keep that mount read-only. `EXTERNAL_PATH` must point to the existing external library, **not** `UPLOAD_LOCATION`. Check that the host directory exists and contains the intended albums before starting.
- If the server uses a custom network, join that network too. If Immich reports a different container path, set `EXTERNAL_LIBRARY_CONTAINER_PATH` to that path in the app env file. The archiver can still read its own mount at `/external`.
- The image runs as `10001:10001`. Give the mapped user permission to traverse and read the library. For edits it also needs write access to files and their containing directories. Account for rootless UID mapping; do not recursively change archive ownership or relabel a shared library blindly.

### 2. Choose an image

For the published Linux x86-64 image, use the digest from a trusted release. To publish your own, put the reviewed commit on GitHub `main`, then select **Actions → Build memories-archiver image → Run workflow → main**. The workflow needs package write access. It builds the Phoenix release, checks ExifTool, SQLite and curl, and publishes to GHCR. It does not deploy to the server. For a private package, run `podman login ghcr.io` as the deployment user with package read access. No host Elixir or ExifTool installation is needed.

Add this line to the **existing project `.env`**, replacing both placeholders with the lowercase owner and the 64 hexadecimal digits from the workflow summary. Keep the existing `EXTERNAL_PATH` and other Immich settings. Compose uses this file for YAML interpolation; the service env file in step 3 is separate.

```dotenv
ARCHIVE_IMAGE=ghcr.io/<owner>/memories-archiver@sha256:<digest>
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

Merge this example into the existing file. **Do not duplicate the top-level keys**: copy the indented `memories-archiver:` block alongside `immich-server:` and the final `memories-archiver-status:` entry alongside `model-cache:`. Keep every original service and volume. The initial media mount is read-only for inspection; the SQLite volume stays writable.

```yaml
services:
  memories-archiver:
    image: ${ARCHIVE_IMAGE:?Set ARCHIVE_IMAGE in .env}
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
      - memories-archiver-status:/var/lib/memories-archiver
    ports:
      - "127.0.0.1:8884:8884"
    healthcheck:
      test: ["CMD-SHELL", "curl -s -o /dev/null -w '%{http_code}' --max-time 4 http://127.0.0.1:8884/ | grep -qx 401"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 30s

volumes:
  memories-archiver-status:
```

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

Try the [workflow](#album-workflow) on a disposable album first. With everything in the same `compose.yml`, normal `podman-compose up -d` and `podman-compose down` now include MemoriesArchiver. **`down` stops the whole stack**; avoid it during an active review or for an archiver-only change. Never use `down -v` or prune the status volume.

### 8. Back up, update or roll back

- Stop only the app with `podman-compose stop memories-archiver` before snapshotting the entire `memories-archiver-status` volume, including SQLite journals/WAL. Keep consistent backups of the media, Immich database, protected env files and marker snapshots. Restart with `podman-compose up -d --no-deps memories-archiver`.
- To upgrade, record the old digest, update `ARCHIVE_IMAGE` in `.env`, pull as in step 6 and recreate as in step 7. Repeat the checks. For rollback, restore the previous digest and a compatible ledger snapshot if necessary. Reverting the image does not undo EXIF writes or Immich membership changes.
- To remove the app, run `podman-compose stop memories-archiver`, identify the stopped archiver container with `podman ps -a`, and run `podman rm <archiver-container-id>` **before** removing its service block. Preserve the named volume and backups. Leave all Immich services and mounts intact.

## Album workflow

1. Put files under `MEMORIES/YYYY/MM-DD Event/`. Folder names are authoritative. Nested files are included. Immich sees the same tree read-only under `/external` by default.
2. Open any album and choose **Check**. Only this folder and its descendants are reviewed. An interrupted nested check blocks its ancestors until completed, without invalidating siblings. The meter counts completed files, not the current file. The page samples only in-memory job state during processing; fast files may pass between updates. Without JavaScript the page refreshes every two seconds. Review a missing or outlying capture time before writing. Keeping an existing time unchanged skips the write. Stopping at a prompt does not undo earlier changes.
Use **Edit date** or **Add date** on a file to set a local capture time without changing other files. Save writes ExifTool AllDates and verifies the capture time. A write attempt clears review status before changing the file. It does not update existing Immich metadata.

3. Starting another check clears the check mark immediately, including nested checks. Cancelling or failing leaves the album unchecked. A prior sync is still recorded. Recheck after adding or changing files: these marks are not a filesystem watcher.
4. Once all albums are checked, request a library scan and wait for Immich to finish indexing. Immich may store the EXIF date on import. This gate only controls scans requested here, not other tools or scheduled scans.
5. Refresh the album after indexing. Each row shows a unique exact timeline match by path, not a guarantee that metadata is current. **Sync Immich album** needs a checked folder and a match for every file. The server repeats the lookup before creating or modifying an album. This can add and remove album memberships, never delete assets. Operations are not transactional. Only completed passes set flags; flags record historical success, not current freshness.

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

Elixir from `.tool-versions`, Erlang/OTP 29, ExifTool, `mix deps.get`, `mix test`. `mix test --include staging` also expects Greenhouse's three example files and a working API connection. Start with `MIX_ENV=prod mix run --no-halt` after setting these variables via a protected environment file:

- `MEMORIES` absolute host directory, `EXIFTOOL` optional executable path
- `IMMICH_URL` origin without trailing slash, `LIBRARY_ID`, `IMMICH_KEY` (stage permissions: asset.read, asset.view, album.read, album.create, albumAsset.create, albumAsset.delete, library.read, library.update, library.statistics, job.read, queue.read)
- `SECRET_KEY_BASE` from `mix phx.gen.secret`, `ARCHIVE_PASSWORD` for the Basic username `leo`
- `ARCHIVE_BIND` defaults to loopback, `PORT` defaults to 8884. Only bind on an encrypted private network. No public OAuth configured.

On Greenhouse see `~/services/immich-staging/README.md` for deployment, credentials and end-to-end check.