#!/usr/bin/env bash
# Installs the built packages in a clean container and routes on a tile extract.
# Usage: packaging/test-install.sh debian-13|ubuntu-24.04|fedora-45|rocky-9 <tiles.tar> [packages dir]
# A signed repository (InRelease or repodata/, with its key in cle-publique.asc) is installed
# as a repository, checking its signatures.
set -o errexit -o pipefail -o nounset

dist=${1:?distribution}
tiles=$(realpath "${2:?tiles.tar of an extract around Le Mans, France}")
here=$(cd "$(dirname "$0")" && pwd)
pkgs=$(realpath "${3:-$here/out/$dist}")

case $dist in
  debian-13) base=debian:trixie ;;
  ubuntu-24.04) base=ubuntu:24.04 ;;
  fedora-45) base=fedora:45 ;;
  rocky-9) base=rockylinux/rockylinux:9 ;;
  *) echo "unknown distribution: $dist" >&2; exit 2 ;;
esac

docker run --rm -v "$pkgs:/pkgs:ro" -v "$tiles:/data/tiles.tar:ro" "$base" bash -c '
set -o errexit -o pipefail
if command -v apt-get >/dev/null; then
  if [ -f /pkgs/InRelease ]; then
    apt-get update -qq && apt-get install -y -qq --no-install-recommends gpg >/dev/null
    gpg --dearmor -o /usr/share/keyrings/valhalla-packaging.gpg /pkgs/cle-publique.asc
    printf "%s\n" "deb [signed-by=/usr/share/keyrings/valhalla-packaging.gpg] file:/pkgs ./" \
      "deb-src [signed-by=/usr/share/keyrings/valhalla-packaging.gpg] file:/pkgs ./" \
      > /etc/apt/sources.list.d/valhalla.list
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends valhalla-server dpkg-dev >/dev/null
    echo "installed from the signed repository"
    (cd /tmp && apt-get source -qq valhalla >/dev/null && echo "source: $(ls -d /tmp/valhalla-*/)")
  else
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends /pkgs/*.deb >/dev/null
  fi
else
  if grep -q "^ID=\"\?rocky" /etc/os-release; then dnf install -y -q epel-release >/dev/null; fi
  if [ -d /pkgs/repodata ]; then
    printf "[valhalla]\nname=valhalla\nbaseurl=file:///pkgs\ngpgcheck=1\nrepo_gpgcheck=1\ngpgkey=file:///pkgs/cle-publique.asc\n" \
      > /etc/yum.repos.d/valhalla.repo
    dnf install -y -q valhalla >/dev/null
    echo "installed from the signed repository"
  else
    dnf install -y -q --nogpgcheck /pkgs/*.rpm >/dev/null
  fi
fi
for tool in valhalla_build_config valhalla_build_elevation valhalla_build_extract; do
  echo "$tool: $(head -c 4 "$(command -v $tool)" | tr -dc "[:print:]") $($tool --help >/dev/null && echo help-ok)"
done
valhalla_build_config --mjolnir-tile-extract /data/tiles.tar --mjolnir-tile-dir /nonexistent > /tmp/valhalla.json
valhalla_service /tmp/valhalla.json route \
  "{\"locations\":[{\"lat\":48.0061,\"lon\":0.1996},{\"lat\":47.6997,\"lon\":-0.0758}],\"costing\":\"auto\"}" \
  2>/dev/null | grep -o "\"summary\":{[^}]*}" | head -1
'
