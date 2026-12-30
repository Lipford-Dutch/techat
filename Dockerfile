# syntax=docker/dockerfile:1
#
# techat's image: a `mix release` on a small Debian, for linux/amd64 and
# linux/arm64. docs/DEPLOY.md says how to run it; compose.yml is the plain
# case.
#
# The versions below are the ones mise.toml pins (scripts/accept.sh fails if
# they drift apart). The base images are the official hexpm/elixir build of
# exactly those versions, and the plain Debian of the same release.
ARG ELIXIR_VERSION=1.20.5
ARG OTP_VERSION=29.1.3
ARG DEBIAN_VERSION=trixie-20261123-slim

ARG BUILDER_IMAGE="hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION}"
ARG RUNNER_IMAGE="debian:${DEBIAN_VERSION}"
# techat's own version, from the VERSION file; the release workflow and
# scripts/docker-check.sh pass it, and the build fails if they disagree.
ARG TECHAT_VERSION=""

# --- build -------------------------------------------------------------------
FROM ${BUILDER_IMAGE} AS builder

# git for the two dependencies fetched from GitHub (Heroicons, daisyUI); a C
# compiler only in case a precompiled native library is not available.
RUN apt-get update -y \
 && apt-get install -y --no-install-recommends build-essential git ca-certificates \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /app
ENV MIX_ENV=prod

RUN mix local.hex --force && mix local.rebar --force

ARG TECHAT_VERSION
# mix.exs reads its version from VERSION.
COPY mix.exs mix.lock VERSION ./
RUN if [ -n "$TECHAT_VERSION" ] && [ "$TECHAT_VERSION" != "$(cat VERSION)" ]; then \
      echo "TECHAT_VERSION=$TECHAT_VERSION but VERSION says $(cat VERSION)" >&2; exit 1; \
    fi
RUN mix deps.get --only $MIX_ENV
RUN mkdir config
# Compile-time config first, so changing runtime.exs reuses this layer.
COPY config/config.exs config/${MIX_ENV}.exs config/
RUN mix deps.compile
RUN mix assets.setup

COPY priv priv
COPY lib lib
COPY assets assets
# Compiling first writes the colocated LiveView hooks the JavaScript imports.
RUN mix compile
RUN mix assets.deploy

COPY config/runtime.exs config/
COPY rel rel
# The files keep the modes they have in the checkout, which are private after
# a `umask 077`, and the app runs as another user than their owner. So
# everything in the release can be read by everyone, as it is without that:
# it holds no secret, and only its owner, root, can write to it.
RUN mix release && chmod -R a+rX _build/prod/rel/techat

# --- run ---------------------------------------------------------------------
FROM ${RUNNER_IMAGE}
ARG TECHAT_VERSION
LABEL org.opencontainers.image.title="techat" \
      org.opencontainers.image.version="${TECHAT_VERSION}"

# Only what the release needs: the C++ runtime and OpenSSL for Erlang and its
# native libraries, ncurses and SCTP (which Erlang's socket library loads at
# start) for the Erlang runtime, CA certificates for sending push
# notifications. No compiler, no git, no shell tools beyond
# Debian's own.
RUN apt-get update -y \
 && apt-get install -y --no-install-recommends libstdc++6 openssl libncurses6 libsctp1 ca-certificates \
 && rm -rf /var/lib/apt/lists/*

# A fixed, unprivileged user. It owns the data folder and nothing else: the
# release is root's and read-only to it.
RUN groupadd --system --gid 10001 techat \
 && useradd --system --uid 10001 --gid techat --home-dir /data --no-create-home \
      --shell /usr/sbin/nologin techat \
 && mkdir /data && chown techat:techat /data && chmod 0700 /data

WORKDIR /app
COPY --from=builder /app/_build/prod/rel/techat ./

ENV LANG=C.UTF-8 \
    PATH=/app/bin:$PATH \
    TECHAT_DATA=/data \
    PORT=4000 \
    # The release writes its runtime config here; the code is read-only.
    RELEASE_TMP=/tmp \
    # No Erlang distribution: nothing listens but the web port.
    RELEASE_DISTRIBUTION=none

VOLUME /data
EXPOSE 4000
USER techat:techat

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 CMD ["/app/bin/healthcheck"]

# bin/server sets PHX_SERVER and starts the release, which migrates first.
CMD ["/app/bin/server"]
