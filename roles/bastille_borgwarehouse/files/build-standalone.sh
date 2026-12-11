#!/bin/sh
# Build the BorgWarehouse Next.js standalone bundle on Linux, because
# Next.js ships no FreeBSD SWC binary. The jail rebuilds better-sqlite3.
# Usage: build-standalone.sh OUTDIR [VERSION]
set -eu

OUT=$(cd "${1:?usage: build-standalone.sh OUTDIR [VERSION]}" && pwd)
VERSION=${2:-3.8.1}
IMAGE=node:24-bookworm-slim
TARBALL="borgwarehouse-${VERSION}-standalone.tar.gz"

# Docker first: rootless podman needs a subuid range, which FreeIPA
# users on the workstation do not have. CONTAINER_RUNTIME overrides.
if [ -n "${CONTAINER_RUNTIME:-}" ]; then
  RUN=$CONTAINER_RUNTIME
elif docker info >/dev/null 2>&1; then
  RUN=docker
elif command -v podman >/dev/null 2>&1; then
  RUN=podman
else
  echo "need podman or docker" >&2
  exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
curl -fsSL -o "$WORK/src.tar.gz" \
  "https://codeload.github.com/Ravinou/borgwarehouse/tar.gz/refs/tags/v${VERSION}"
mkdir "$WORK/src"
tar -xzf "$WORK/src.tar.gz" -C "$WORK/src" --strip-components=1

# Same steps as the upstream Dockerfile's builder stage, then the runner
# stage's file layout, packed as one tarball.
"$RUN" run --rm -v "$WORK/src:/src:ro" -v "$OUT:/out" \
  -e TARBALL="$TARBALL" -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
  "$IMAGE" sh -euc '
    cp -a /src /build && cd /build
    sed -i "s/images:/output: '"'"'standalone'"'"',images:/" next.config.ts
    corepack enable
    corepack prepare pnpm@12 --activate
    pnpm install --frozen-lockfile
    NEXT_TELEMETRY_DISABLED=1 pnpm run build
    stage=/tmp/stage
    mkdir -p "$stage/.next" "$stage/helpers"
    cp -a .next/standalone/. "$stage/"
    cp -a public "$stage/public"
    cp -a .next/static "$stage/.next/static"
    cp -a helpers/shells "$stage/helpers/shells"
    cp LICENSE docker/sshd_config "$stage/"
    tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner \
      -C "$stage" -czf "/out/$TARBALL" .
    chown "$HOST_UID:$HOST_GID" "/out/$TARBALL"
    ls "$stage/node_modules/.pnpm" | sed -n "s/^better-sqlite3@/better-sqlite3 /p"
  '
echo "sha256 $(sha256sum "$OUT/$TARBALL" | cut -d" " -f1)"
