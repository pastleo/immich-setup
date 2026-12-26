# Memories — staging prototype

A Phoenix operator page for one Immich v4 external library. No separate database. Start with reviewed test copies, **not production**. The Ruby scripts are unchanged.

1. Place supported photo/video files under `MEMORIES/YYYY/MM-DD Event/`. Nested files join the second-level album. The Immich external library must see the same directory at `/external` (read-only). No integration with public uploads by design.
2. Open `/` and inspect the read-only ExifTool comparison (DateTimeOriginal, CreateDate, MediaCreateDate). Missing/mismatched dates are advisory; use the original workflow for editing. The prototype reads the entire tree on refresh and is intended for small fixtures.
3. Click Scan, then Refresh. Sync waits for exact paths and idle library, metadata and background queues. It does not wait for unrelated jobs. This is not an automatic scan-to-sync worker.
4. Sync creates or reuses albums by exact name and adds missing assets, never deleting. Use a dedicated user; an existing album with a matching name can be updated. Duplicate names stop the run. Operations are not transactional; review status and retry after partial failures. Membership uses metadata search with albumIds (v4 album details omit assets).

## Run

Elixir from `.tool-versions`, Erlang/OTP 29, ExifTool, `mix deps.get`, `mix test`. `mix test --include staging` also expects Greenhouse's three example files and a working API connection. Start with `MIX_ENV=prod mix run --no-halt` after setting these variables via a protected environment file:

- `MEMORIES` absolute host directory, `EXIFTOOL` optional executable path
- `IMMICH_URL` origin without trailing slash, `LIBRARY_ID`, `IMMICH_KEY` (stage permissions: asset.read, asset.view, album.read, album.create, albumAsset.create, library.read, library.update, library.statistics, job.read, queue.read)
- `SECRET_KEY_BASE` from `mix phx.gen.secret`, `ARCHIVE_PASSWORD` for the Basic username `leo`
- `ARCHIVE_BIND` defaults to loopback, `PORT` defaults to 8884. Only bind on an encrypted private network. No public OAuth configured.

On Greenhouse see `~/services/immich-staging/README.md` for deployment, credentials and end-to-end check.
