#!/usr/bin/env bash
# Signs the packages built for one distribution and turns them into a signed repository.
# Usage: packaging/sign.sh debian-13|ubuntu-24.04|fedora-45|rocky-9 <key id> [packages dir] [repo dir]
# The secret key stays in the host's gpg-agent: RPMs are signed in a container that only gets
# the agent's restricted socket, so the passphrase is asked on the host.
set -o errexit -o pipefail -o nounset

dist=${1:?distribution: debian-13, ubuntu-24.04, fedora-45 or rocky-9}
key=${2:?id of the signing key}
here=$(cd "$(dirname "$0")" && pwd)
pkgs=$(realpath "${3:-$here/out/$dist}")
repo=$(realpath -m "${4:-$here/repo/$dist}")

case $dist in
  debian-13) base=debian:trixie codename=trixie ;;
  ubuntu-24.04) base=ubuntu:24.04 codename=noble ;;
  fedora-45) base=fedora:45 ;;
  rocky-9) base=rockylinux/rockylinux:9 ;;
  *) echo "unknown distribution: $dist" >&2; exit 2 ;;
esac

rm -rf "$repo"
mkdir -p "$repo"
gpg --armor --export "$key" > "$repo/valhalla-packaging.asc"
if [ ! -s "$repo/valhalla-packaging.asc" ]; then
  echo "no public key for $key" >&2
  exit 1
fi

if [ -n "${codename:-}" ]; then
  # a flat repository: deb [signed-by=...] <url> ./
  cp "$pkgs"/*.deb "$repo/"
  (
    cd "$repo"
    dpkg-scanpackages --multiversion . > Packages
    gzip -9nk Packages
    apt-ftparchive -o APT::FTPArchive::Release::Origin=valhalla-packaging \
      -o APT::FTPArchive::Release::Suite="$codename" \
      -o APT::FTPArchive::Release::Codename="$codename" release . > Release
    gpg --batch --yes --local-user "$key" --digest-algo SHA256 --clearsign -o InRelease Release
    gpg --batch --yes --local-user "$key" --digest-algo SHA256 --armor --detach-sign -o Release.gpg Release
  )
else
  cp "$pkgs"/*.rpm "$repo/"
  docker run --rm -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" -e KEY="$key" \
    -v "$(gpgconf --list-dirs agent-extra-socket):/root/.gnupg/S.gpg-agent" \
    -v "$repo:/repo" "$base" bash -c '
set -o errexit -o pipefail
dnf install -y -q gnupg2 rpm-sign createrepo_c >/dev/null
chmod 700 /root/.gnupg
gpg --batch --quiet --no-autostart --import /repo/valhalla-packaging.asc
cd /repo
rpmsign --define "_gpg_name $KEY" --define "_gpg_digest_algo sha256" \
  --define "_gpg_sign_cmd_extra_args --no-autostart" --addsign ./*.rpm
rpmkeys --import valhalla-packaging.asc
rpmkeys --checksig ./*.rpm
createrepo_c --quiet .
gpg --batch --yes --no-autostart --local-user "$KEY" --digest-algo SHA256 --armor \
  --detach-sign -o repodata/repomd.xml.asc repodata/repomd.xml
chown -R "$HOST_UID:$HOST_GID" /repo
'
fi
ls -l "$repo"
