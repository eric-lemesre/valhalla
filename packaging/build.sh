#!/usr/bin/env bash
# Builds the Valhalla and prime_server packages for one distribution in a container.
# Usage: packaging/build.sh debian-13|ubuntu-24.04|fedora-45|rocky-9 [output dir]
# The maintainer of the packages is $PACKAGER, "Name <email>", by default git's user.
# $RELEASE is the packaging revision (default 1): bump it to rebuild the same sources. A build off
# a release tag is a snapshot, versioned after the last release with the date and hash of HEAD.
# Debian packages are built from source packages whose orig tarball holds the upstream commit HEAD
# is based on, the merge base with $UPSTREAM (default upstream/master): the changes of HEAD become
# quilt patches (packaging/debian/make-patches.sh), from committed sources only. $FLAVOUR picks
# the patches: lmsr (default) all of them, upstream only those the packaging needs, written by
# default to out/<dist>-upstream.
set -o errexit -o pipefail -o nounset

dist=${1:?distribution: debian-13, ubuntu-24.04, fedora-45 or rocky-9}
here=$(cd "$(dirname "$0")" && pwd)
src=$(dirname "$here")
flavour=${FLAVOUR:-lmsr}
case $flavour in
  lmsr) out_name=$dist ;;
  upstream) out_name=$dist-upstream ;;
  *) echo "unknown flavour: $flavour" >&2; exit 2 ;;
esac
out=$(realpath -m "${2:-$here/out/$out_name}")
packager=${PACKAGER:-"$(git -C "$src" config user.name) <$(git -C "$src" config user.email)>"}
release=${RELEASE:-1}
snapshot=""
if ! git -C "$src" describe --tags --exact-match HEAD >/dev/null 2>&1; then
  snapshot=$(git -C "$src" log -1 --abbrev=7 --format=%cd.%h --date=format:%Y%m%d)
fi

case $dist in
  debian-13) base=debian:trixie gen=DEB ;;
  ubuntu-24.04) base=ubuntu:24.04 gen=DEB ;;
  fedora-45) base=fedora:45 gen=RPM ;;
  rocky-9) base=rockylinux/rockylinux:9 gen=RPM ;;
  *) echo "unknown distribution: $dist" >&2; exit 2 ;;
esac
if [ "$gen" = RPM ] && [ "$flavour" != lmsr ]; then
  echo "FLAVOUR only applies to the Debian packages" >&2
  exit 2
fi

image=valhalla-packaging:$dist
docker build -f "$here/${gen,,}.Dockerfile" --build-arg BASE="$base" -t "$image" "$here"
mkdir -p "$out"
rm -f "$out"/*.deb "$out"/*.ddeb "$out"/*.rpm "$out"/*.dsc "$out"/*.changes "$out"/*.buildinfo \
  "$out"/*.tar.xz

docker_args=()
if [ "$gen" = DEB ]; then
  base_commit=$(git -C "$src" merge-base HEAD "${UPSTREAM:-upstream/master}")
  snapshot=""
  if ! git -C "$src" describe --tags --exact-match "$base_commit" >/dev/null 2>&1; then
    # HEAD's date keeps the versions increasing as the branch moves; the hash names the upstream
    # commit
    snapshot=$(git -C "$src" log -1 --format=%cd --date=format:%Y%m%d HEAD).$(
      git -C "$src" log -1 --abbrev=7 --format=%h "$base_commit")
  fi
  tar_dir=$(mktemp -d)
  trap 'rm -rf "$tar_dir"' EXIT
  "$here/debian/make-patches.sh" "$base_commit" HEAD "$flavour" "$tar_dir/patches"
  docker_args=(-v "$tar_dir/patches:/patches:ro")

  # orig tarball: the upstream base and its top-level submodules, without rapidjson's non-free
  # jsonchecker (see packaging/debian/valhalla/copyright)
  version=$(git -C "$src" show "$base_commit:valhalla/valhalla.h" \
    | sed -n 's/^#define VALHALLA_VERSION_\(MAJOR\|MINOR\|PATCH\) //p' | paste -sd.)
  # +ds: repackaged, rapidjson's jsonchecker being left out
  upstream=$version${snapshot:++git$snapshot}+ds
  top=valhalla-$upstream
  git -C "$src" archive --format=tar --prefix="$top/" "$base_commit" > "$tar_dir/orig.tar"
  git -C "$src" ls-tree -r "$base_commit" | awk '$2 == "commit" {print $3, $4}' \
    | while read -r commit path; do
      git -C "$src/$path" archive --format=tar --prefix="$top/$path/" "$commit" > "$tar_dir/sub.tar"
      tar --concatenate -f "$tar_dir/orig.tar" "$tar_dir/sub.tar"
    done
  tar --delete -f "$tar_dir/orig.tar" "$top/third_party/rapidjson/bin/jsonchecker"
  xz -T0 -c "$tar_dir/orig.tar" > "$out/valhalla_$upstream.orig.tar.xz"
  rm "$tar_dir/orig.tar" "$tar_dir/sub.tar"
fi

docker run --rm -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" -e PACKAGER="$packager" \
  -e RELEASE="$release" -e SNAPSHOT="$snapshot" -e FLAVOUR="$flavour" "${docker_args[@]}" \
  -v "$src:/src:ro" -v "$out:/out" "$image" /src/packaging/build-in-container.sh "$gen"
ls -l "$out"
