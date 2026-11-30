#!/usr/bin/env bash
# Rebuilds, for the architecture of the host it runs on, the arch-dependent binary packages of
# prime-server and valhalla from the source packages published in an APT repository
# (dpkg-buildpackage -B), so that another architecture's binaries match the published source.
# Usage: packaging/rebuild-from-repo.sh <output dir>
#   REPO=https://apt.lemesre.org SUITE=stable KEY=$REPO/gpg.key IMAGE=debian:trixie
set -o errexit -o pipefail -o nounset

out=$(realpath -m "${1:?output dir}")
repo=${REPO:-https://apt.lemesre.org}
mkdir -p "$out"
docker run --rm -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" -e REPO="$repo" \
  -e SUITE="${SUITE:-stable}" -e KEY="${KEY:-$repo/gpg.key}" -v "$out:/out" "${IMAGE:-debian:trixie}" bash -c '
set -o errexit -o pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends ca-certificates curl gpg dpkg-dev build-essential >/dev/null
curl -fsS "$KEY" | gpg --dearmor -o /usr/share/keyrings/rebuild.gpg
echo "deb-src [signed-by=/usr/share/keyrings/rebuild.gpg] $REPO $SUITE main" > /etc/apt/sources.list.d/rebuild.list
apt-get update -qq
mkdir /build && cd /build
for src in prime-server valhalla; do
  apt-get source -qq "$src" >/dev/null 2>&1
  dir=$(find . -maxdepth 1 -type d -name "$src-*" | head -1)
  apt-get build-dep -y -qq "$dir" >/dev/null
  echo "== $src $(cd "$dir" && dpkg-parsechangelog -S Version)"
  (cd "$dir" && dpkg-buildpackage -B -us -uc -j"$(nproc)" >"/build/$src.log" 2>&1) \
    || { tail -40 "/build/$src.log"; exit 1; }
  # valhalla builds against this prime-server, not against the repository one
  if [ "$src" = prime-server ]; then
    apt-get install -y -qq ./libprime-server0_*.deb ./libprime-server-dev_*.deb >/dev/null
  fi
done
cp /build/*.deb /build/*.changes /build/*.buildinfo /out/
chown "$HOST_UID:$HOST_GID" /out/*
ls /out'
