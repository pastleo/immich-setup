# MemoriesArchiver

Phoenix operator UI for one Immich external library. Use test copies before enabling writes. See [deployment](DEPLOYMENT.md) for mounts, permissions, backups and the SQLite completion ledger.

1. Put files under `MEMORIES/YYYY/MM-DD Event/`. Folder names are authoritative. Nested files are included. Immich sees the same tree read-only under `/external` by default.
2. Open any album and choose **Check**. Only this folder and its descendants are reviewed. An interrupted nested check blocks its ancestors until completed, without invalidating siblings. The meter counts completed files, not the current file. The page samples only in-memory job state during processing; fast files may pass between updates. Without JavaScript the page refreshes every two seconds. Review a missing or outlying capture time before writing. Keeping an existing time unchanged skips the write. Stopping at a prompt does not undo earlier changes.
3. Starting another check clears the check mark immediately, including nested checks. Cancelling or failing leaves the album unchecked. A prior sync is still recorded. Recheck after adding or changing files: these marks are not a filesystem watcher.
4. Once all albums are checked, request a library scan and wait for Immich to finish indexing. Immich may store the EXIF date on import. This gate only controls scans requested here, not other tools or scheduled scans.
5. Refresh the album after indexing. Each row shows a unique exact timeline match by path, not a guarantee that metadata is current. **Sync Immich album** needs a checked folder and a match for every file. The server repeats the lookup before creating or modifying an album. This can add and remove album memberships, never delete assets. Operations are not transactional. Only completed passes set flags; flags record historical success, not current freshness.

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
