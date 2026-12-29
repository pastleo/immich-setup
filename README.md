Immich app setup & ops
===

See [memories_archiver/](memories_archiver/) for the Phoenix operator UI and the [single-file production setup](memories_archiver/README.md#production-installation) to add it without replacing the Immich stack. The existing Ruby procedure remains available.

## Folder-structured immich albums

1. `./ops/ext_lib_exif_datetime/check-interactive-fix.rb`
2. in external library, `Scan` and wait until all `Jobs` done
3. `./ops/ext_lib_folder_albums/sync.rb`

## Setup

https://docs.immich.app/install/docker-compose

```bash
git clone https://github.com/pastleo/immich-setup immich-app
cd immich-app

wget -O compose.yml https://github.com/immich-app/immich/releases/latest/download/docker-compose.yml
wget -O .env https://github.com/immich-app/immich/releases/latest/download/example.env

vi .env
# UPLOAD_LOCATION=./upload
# EXTERNAL_PATH=/path/to/memories
# IMMICH_VERSION=... from https://github.com/immich-app/immich/releases
# DB_PASSWORD=xxxxxxxxxx from openssl rand -hex xx

docker compose up -d
docker-compose logs --tail=300 -f
```

### Setup `ops/.env`

```bash
cd ops/
cp example.env .env
vi .env # get IMMICH_KEY from immich web interface under "Account Settings"
```
