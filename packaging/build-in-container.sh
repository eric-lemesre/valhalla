#!/usr/bin/env bash
# Runs inside a packaging image: packages prime_server, then Valhalla, into /out.
# Usage: build-in-container.sh DEB|RPM (sources mounted read-only at /src)
# $RELEASE: packaging revision; $SNAPSHOT: "<date>.<hash>" of a build off a release tag, if any.
# DEB: Debian source packages built with dpkg-buildpackage, from packaging/debian/; Valhalla's
# orig tarball, made by build.sh from the upstream base, is read from /out, its quilt patches from
# /patches. $FLAVOUR (lmsr or upstream) marks the revision: 1+lmsr1~deb13, 1~deb13.
# RPM: binary packages built with CPack.
set -o errexit -o pipefail -o nounset

gen=${1:?DEB or RPM}
packager=${PACKAGER:?maintainer of the packages, "Name <email>"}
release=${RELEASE:-1}
snapshot=${SNAPSHOT:-}
flavour=${FLAVOUR:-lmsr}
prime_server_version=0.13.1

git clone --quiet --depth 1 --branch "$prime_server_version" --recurse-submodules \
  --shallow-submodules https://github.com/kevinkreiser/prime_server /build/prime_server

if [ "$gen" = DEB ]; then
  # shellcheck disable=SC1091
  codename=$(. /etc/os-release && echo "$VERSION_CODENAME")
  # ~deb13, ~24.04: numbers keep the order of the releases, unlike their codenames
  # shellcheck disable=SC1091
  dist_suffix=$(. /etc/os-release && echo "~${ID/debian/deb}$VERSION_ID")
  dist_suffix=${dist_suffix/ubuntu/}

  # <source dir> <version> <changelog entry>: writes debian/changelog, then builds the source
  # and binary packages next to the source dir
  deb_package() {
    local dir=$1 version=$2 entry=$3 name
    name=$(sed -n 's/^Source: //p' "$dir/debian/control")
    sed -i "s|@PACKAGER@|$packager|" "$dir/debian/control"
    printf '%s (%s) %s; urgency=medium\n\n  * %s\n\n -- %s  %s\n' \
      "$name" "$version" "$codename" "$entry" "$packager" "$(date -R)" > "$dir/debian/changelog"
    # -sa: the orig tarball goes into the .changes, the revision not being a plain -1
    (cd "$dir" && dpkg-checkbuilddeps && dpkg-buildpackage --build=full -sa -us -uc)
  }

  prime_server_dir=/build/prime-server-$prime_server_version
  tar --exclude-vcs --sort=name --owner=0 --group=0 --numeric-owner \
    --mtime="@$(git -C /build/prime_server log -1 --format=%ct)" \
    --transform "s|^prime_server|prime-server-$prime_server_version|" -C /build -cf - prime_server \
    | xz -T0 > "/build/prime-server_$prime_server_version.orig.tar.xz"
  tar -xf "/build/prime-server_$prime_server_version.orig.tar.xz" -C /build
  cp -r /src/packaging/debian/prime-server "$prime_server_dir/debian"
  deb_package "$prime_server_dir" "$prime_server_version-$release$dist_suffix" \
    "prime_server $prime_server_version."
  # Valhalla's build depends on it
  apt-get install -y -q /build/libprime-server0_*.deb /build/libprime-server-dev_*.deb >/dev/null

  orig=$(find /out -maxdepth 1 -name 'valhalla_*.orig.tar.xz')
  upstream=${orig#/out/valhalla_}
  upstream=${upstream%.orig.tar.xz}
  cp "$orig" /build/
  tar -xf "$orig" -C /build
  cp -r /src/packaging/debian/valhalla "/build/valhalla-$upstream/debian"
  cp -r /patches "/build/valhalla-$upstream/debian/patches"
  if [ -n "$snapshot" ]; then
    entry="Snapshot of Valhalla's master at ${snapshot#*.}"
  else
    entry="Valhalla ${upstream%+ds}"
  fi
  revision=$release$dist_suffix
  if [ "$flavour" = lmsr ]; then
    revision=$release+lmsr1$dist_suffix
    entry="$entry, patched for gis.lemesre.org"
  fi
  deb_package "/build/valhalla-$upstream" "$upstream-$revision" "$entry."

  # debug symbols come as -dbgsym .deb on Debian, as .ddeb on Ubuntu
  shopt -s nullglob
  cp /build/*.dsc /build/*.orig.tar.xz /build/*.debian.tar.xz /build/*.changes /build/*.buildinfo \
    /build/*.deb /build/*.ddeb /out/
  chown "${HOST_UID:-0}:${HOST_GID:-0}" /out/*
  exit 0
fi

if [ -f /opt/rh/gcc-toolset-14/enable ]; then
  # shellcheck disable=SC1091
  source /opt/rh/gcc-toolset-14/enable
fi
contact=(-DCPACK_PACKAGE_CONTACT="$packager" -DCPACK_PACKAGE_VENDOR="$packager"
  -DCPACK_RPM_SPEC_MORE_DEFINE="%define packager $packager")
# the distribution's hardening flags, without -g as no debuginfo package is built, nor LTO, with
# which Valhalla's link would take hours
CFLAGS=$(rpm --define '_lto_cflags %{nil}' --eval '%{optflags}' \
  | sed 's/ -g / /; s/ -grecord-gcc-switches//')
CXXFLAGS=$CFLAGS
LDFLAGS=$(rpm --define '_lto_cflags %{nil}' --eval '%{build_ldflags}')
export CFLAGS CXXFLAGS LDFLAGS
# 3.9.3^20261122git93d37d32f-1.el9, Fedora's form for a snapshot after a release
version_suffix=${snapshot:+^${snapshot/./git}}
build_flags=(-DCMAKE_EXE_LINKER_FLAGS="$LDFLAGS -pie" -DCMAKE_SHARED_LINKER_FLAGS="$LDFLAGS"
  -DCPACK_RPM_PACKAGE_RELEASE="$release" -DCPACK_RPM_PACKAGE_RELEASE_DIST=ON)

cmake -S /build/prime_server -B /build/prime_server/build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX=/usr -DENABLE_TESTS=OFF -DENABLE_WERROR=OFF \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON "${build_flags[@]}"
cmake --build /build/prime_server/build
cmake --install /build/prime_server/build --strip --prefix /build/prime_server/stage
libdir=$(cd /build/prime_server/stage && find . -name 'libprime_server.so.*' -type f -printf '%h\n' | cut -c3-)
cmake -S /src/packaging/prime_server -B /build/prime_server/package -G Ninja \
  -DPRIME_SERVER_STAGE=/build/prime_server/stage -DPRIME_SERVER_LIBDIR="$libdir" \
  -DPRIME_SERVER_VERSION="$prime_server_version" -DCPACK_GENERATOR=RPM \
  "${contact[@]}" "${build_flags[@]}"
(cd /build/prime_server/package && cpack -G RPM -B /build/packages)
# installed so that Valhalla's packages get a dependency on it
rpm -i --nosignature /build/packages/*.rpm

cmake -S /src -B /build/valhalla -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr \
  -DBUILD_SHARED_LIBS=ON -DENABLE_MAN_PAGES=ON -DENABLE_PYTHON_BINDINGS=OFF -DENABLE_TESTS=OFF \
  -DENABLE_CCACHE=OFF -DENABLE_SINGLE_FILES_WERROR=OFF -DCPACK_GENERATOR=RPM \
  "${contact[@]}" "${build_flags[@]}" -DCPACK_PACKAGE_VERSION_SUFFIX="$version_suffix" \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON
cmake --build /build/valhalla
(cd /build/valhalla && cpack -G RPM -B /build/packages)

cp /build/packages/*.rpm /out/
chown "${HOST_UID:-0}:${HOST_GID:-0}" /out/*.rpm
