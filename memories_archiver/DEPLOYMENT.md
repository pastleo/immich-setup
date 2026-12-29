# Add MemoriesArchiver to an existing Immich deployment

The prebuilt `compose.memories_archiver.image.yml` override (or `compose.memories_archiver.yml` for a local build) adds one Phoenix service and one named SQLite volume. Keep the **original Compose file first**, its working directory, project name (`-p` if used), `.env`, network, mounts, and Immich version unchanged. Do not replace the base file with the example or run `down`. No production settings or credentials need to be copied into Git.

## Prebuilt image (Linux x86-64)

1. On the GitHub mirror, after the reviewed commit is on `main`, select **Actions → Build memories-archiver image → Run workflow → main**. The job needs permission to write packages. It builds the Phoenix release, checks ExifTool, SQLite and curl in the resulting image, then publishes to GHCR. No production credentials, server access or automatic rollout are involved.
2. Copy `compose.memories_archiver.image.yml` and `memories_archiver.env.example` from that revision beside the existing Immich `compose.yml`. Complete **Prepare** below (skip `ARCHIVE_BUILD_CONTEXT`). You don't need a checkout, Elixir or host ExifTool. If the package is private, authenticate the deployment account to `ghcr.io` with read-only package access using `docker login` and a credential helper.
3. Add `ARCHIVE_IMAGE=ghcr.io/<lowercase-owner>/memories-archiver@sha256:<digest>` to the **Compose project `.env`**, using the actual digest from the workflow summary. Keep app secrets in the separate `memories_archiver.env`. Run in the existing project directory with the same project options as Immich:

```bash
stack=(docker compose -f compose.yml -f compose.memories_archiver.image.yml)
# If importing markers, append their override as described below before continuing.
"${stack[@]}" config --quiet &&
  "${stack[@]}" pull memories-archiver &&
  "${stack[@]}" up -d --no-deps memories-archiver
"${stack[@]}" ps memories-archiver
"${stack[@]}" exec -T memories-archiver sh -ec 'exiftool -ver; test -r "$MEMORIES"; test -f "$ARCHIVE_DB_PATH"; sqlite3 -readonly "$ARCHIVE_DB_PATH" "pragma quick_check"'
```

Verify the loopback auth gate and library as below. Use this same file pair for future stack operations. To update or roll back, set `ARCHIVE_IMAGE` to the new or previous known-good digest and repeat the pull/start commands after backing up state. Do not also load the local-build override.

## Prepare

1. Back up the media, Immich database and the Ruby marker files before enabling writes. Stop concurrent Ruby check/sync jobs. Test with copies first. Removing the web service does not undo EXIF edits or Immich API changes.
2. From the existing **production project directory**, set `ARCHIVE_BUILD_CONTEXT` to the absolute path of the reviewed checkout's `memories_archiver/` if the checkout is elsewhere. The existing `EXTERNAL_PATH` must resolve to the same library Immich sees at `/external`; do not use its managed upload directory. The web process uses the default project network and `http://immich-server:2283`. Do not change the Immich service's mount or publish a database port.
3. `install -m 600 /path/to/checkout/memories_archiver.env.example memories_archiver.env` **only for a new install**. Fill in the existing app's `ARCHIVE_PASSWORD` (Basic username `leo`), a private `SECRET_KEY_BASE` (e.g. `openssl rand -hex 64`), the external `LIBRARY_ID` and a dedicated least-privilege `IMMICH_KEY` for the intended album owner. The key needs library scan, asset lookup, album read/create, and album membership add/remove permissions (`albumAsset.create` and `albumAsset.delete`); do not grant asset deletion. Sync can remove stale **album memberships**, not media. Keep `EXTERNAL_LIBRARY_CONTAINER_PATH` aligned with the original paths reported by Immich (default `/external`). Set any non-default Ruby album-depth and date-format settings in `memories_archiver.env` under the same `EXTERNAL_LIBRARY_ALBUM_*` names. Use `ARCHIVE_ENV_FILE` for another absolute path. Do not share rendered config, logs containing private paths, or env files.
4. Media is **read/write for the archiver** so an operator can apply an EXIF repair. Use filesystem permissions/ACLs to limit UID:GID `10001:10001` to the intended tree (account for user namespace mappings on rootless hosts). It needs write permission on album directories as well as files for replacements. Do not recursively change media ownership. For a review-only trial, set `read_only: true` on the media bind and do not invoke repairs. SQLite lives at `ARCHIVE_DB_PATH=/var/lib/memories-archiver/memories_archiver.sqlite3`, on its own writable named volume; keep the complete directory, including journal/WAL files.
5. **Legacy status (optional):** add `compose.memories_archiver.markers.yml` after the main override on every command if importing checked/synced albums. It mounts only the two individual files, read-only. The defaults are `ops/ext_lib_exif_datetime/checked-albums.txt` and `ops/ext_lib_folder_albums/synced-albums.txt` **relative to the base Compose directory**, equivalent to `../ops/...` from `memories_archiver/`. If elsewhere, set `CHECKED_MARKER_SOURCE` and `SYNCED_MARKER_SOURCE` to absolute paths of readable snapshots. Confirm each is a regular file; if only one exists, use an empty **separate snapshot** for the other. Never create or truncate a live list to satisfy a mount. Import seeds the SQLite flags on startup; subsequent web actions do not update the Ruby files. Omit this override if there are no markers.

## Local build alternative: validate and start only the archiver

Example for Bash and Docker Compose on the production host. Substitute the **existing base filename**, original project options, and actual checkout path. These are operator steps, not commands to run against Greenhouse staging.

```bash
repo=/absolute/path/to/immich-setup
export ARCHIVE_BUILD_CONTEXT="$repo/memories_archiver"
stack=(docker compose -f compose.yml -f "$repo/compose.memories_archiver.yml")
# With legacy markers:
# stack+=(-f "$repo/compose.memories_archiver.markers.yml")
"${stack[@]}" config --quiet
"${stack[@]}" build memories-archiver
"${stack[@]}" up -d --no-deps memories-archiver
"${stack[@]}" ps memories-archiver
"${stack[@]}" exec -T memories-archiver sh -ec 'test -r "$MEMORIES"; test -f "$ARCHIVE_DB_PATH"; sqlite3 -readonly "$ARCHIVE_DB_PATH" "pragma quick_check"'
```

On a managed Greenhouse **deployment**, use `podman compose --in-pod=false` rather than `docker compose`, render with `config >/dev/null`, and launch only that service via `systemd-run --user --scope --working-directory="$PWD" "${stack[@]}" up -d --no-deps memories-archiver`. Do not replace the native staging unit.

The Phoenix listener is bound inside the container on 8884, published **only to host loopback**. Set `ARCHIVE_HOST_PORT` if the port is taken. Use an SSH tunnel or an authenticated private TLS proxy; never expose Basic auth over public/plain HTTP. An unauthenticated `curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8884/` should return **401**. Sign in, compare known folders and imported flags with your snapshots, and confirm the intended Immich account/library before scanning or writing. Health only verifies the auth gate, not API permissions or media access.

## Backup and rollback

Stop only `memories-archiver` before a filesystem snapshot of its entire status volume, or use SQLite's online backup command and verify the resulting copy with `PRAGMA quick_check`. Back up the status snapshot, media and Immich database together for a consistent recovery point. Keep env files and marker snapshots separately protected.

To disable: `"${stack[@]}" stop memories-archiver`, then `"${stack[@]}" rm -f memories-archiver`. Leave the status volume, legacy files and original stack intact. To revert an app revision, select the previous checkout, restore its compatible status snapshot if needed, rebuild and start only this service. Never use `down -v`, `volume prune`, or run Ruby jobs on the assumption that the web UI wrote their markers.
