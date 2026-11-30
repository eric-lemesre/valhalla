#!/usr/bin/env bash
# Boots systemd in a privileged container, installs valhalla-server and checks its service:
# skipped without tiles, then running as _valhalla and routing over HTTP once tiles are installed.
# Usage: packaging/test-service.sh debian-13|ubuntu-24.04 <tiles.tar> [packages dir]
set -o errexit -o pipefail -o nounset

dist=${1:?distribution}
tiles=$(realpath "${2:?tiles.tar of an extract around Le Mans, France}")
here=$(cd "$(dirname "$0")" && pwd)
pkgs=$(realpath "${3:-$here/out/$dist}")

case $dist in
  debian-13) base=debian:trixie ;;
  ubuntu-24.04) base=ubuntu:24.04 ;;
  *) echo "unknown distribution: $dist" >&2; exit 2 ;;
esac

name=valhalla-service-test-$$
trap 'docker rm -f "$name" >/dev/null 2>&1' EXIT
docker run -d --name "$name" --privileged --cgroupns=private \
  --tmpfs /run --tmpfs /run/lock -v "$pkgs:/pkgs:ro" -v "$tiles:/data/tiles.tar:ro" "$base" \
  bash -c 'apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq systemd curl procps >/dev/null && exec /lib/systemd/systemd' \
  >/dev/null
for _ in $(seq 100); do
  docker exec "$name" systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && break
  sleep 3
done

docker exec "$name" bash -c '
set -o errexit -o pipefail
cd /pkgs
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
  ./libprime-server0_*.deb ./libvalhalla3_*.deb ./valhalla-bin_*.deb ./valhalla-server_*.deb >/dev/null
echo "user: $(getent passwd _valhalla | cut -d: -f1,6,7)"
echo "unit: $(systemctl is-enabled valhalla) $(systemd-analyze verify --man=no valhalla.service && echo verify-ok)"
echo "without tiles: $(systemctl is-active valhalla || true)"
ln -s /data/tiles.tar /var/lib/valhalla/valhalla_tiles.tar
systemctl start valhalla
for _ in $(seq 30); do curl -fsS -o /dev/null http://127.0.0.1:8002/status 2>/dev/null && break; sleep 1; done
echo "with tiles: $(systemctl is-active valhalla), as $(ps -o user= -C valhalla_service | sort -u)"
curl -fsS http://127.0.0.1:8002/route \
  --data "{\"locations\":[{\"lat\":48.0061,\"lon\":0.1996},{\"lat\":47.6997,\"lon\":-0.0758}],\"costing\":\"auto\"}" \
  | grep -o "\"summary\":{[^}]*}" | tail -1
echo "extract load logged: $(journalctl -u valhalla -o cat | grep -c "Tile extract successfully loaded") time(s) for $(nproc) workers"
systemctl restart valhalla
sleep 3
echo "after restart: $(systemctl is-active valhalla), $(systemctl show valhalla -p NRestarts)"
systemd-analyze security valhalla --no-pager | tail -1
'
