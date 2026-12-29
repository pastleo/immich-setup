FROM docker.io/library/elixir:1.20.2-otp-28-slim AS build
ENV MIX_ENV=prod
WORKDIR /src
RUN apt-get update && apt-get install -y --no-install-recommends build-essential git ca-certificates && rm -rf /var/lib/apt/lists/*
RUN mix local.hex --force && mix local.rebar --force
COPY mix.exs mix.lock ./
COPY config ./config
RUN mix deps.get --only prod && mix deps.compile
COPY . .
RUN mix release

FROM docker.io/library/debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates libssl3t64 libncurses6 libstdc++6 libimage-exiftool-perl sqlite3 curl && rm -rf /var/lib/apt/lists/* \
    && install -d -o 10001 -g 10001 /var/lib/memories-archiver
ENV LANG=C.UTF-8
WORKDIR /app
COPY --from=build /src/_build/prod/rel/memories_archiver/ ./
USER 10001:10001
CMD ["bin/memories_archiver", "start"]
