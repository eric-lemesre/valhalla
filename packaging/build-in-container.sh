#!/usr/bin/env bash
# Runs inside a packaging image: packages prime_server, then Valhalla, into /out.
# Usage: build-in-container.sh DEB|RPM (sources mounted read-only at /src)
# $RELEASE: packaging revision; $SNAPSHOT: "<date>.<hash>" of a build off a release tag, if any.
set -o errexit -o pipefail -o nounset

gen=${1:?DEB or RPM}
packager=${PACKAGER:?maintainer of the packages, "Name <email>"}
contact=(-DCPACK_PACKAGE_CONTACT="$packager")
if [ "$gen" = RPM ]; then
  contact+=(-DCPACK_PACKAGE_VENDOR="$packager" -DCPACK_RPM_SPEC_MORE_DEFINE="%define packager $packager")
fi
release=${RELEASE:-1}
snapshot=${SNAPSHOT:-}
prime_server_version=0.12.0
if [ -f /opt/rh/gcc-toolset-14/enable ]; then
  # shellcheck disable=SC1091
  source /opt/rh/gcc-toolset-14/enable
fi

# the distribution's hardening flags, without -g as no debug symbol package is built
case $gen in
  DEB)
    eval "$(DEB_BUILD_MAINT_OPTIONS=hardening=+all DEB_CFLAGS_MAINT_STRIP=-g \
      DEB_CXXFLAGS_MAINT_STRIP=-g dpkg-buildflags --export=sh)"
    # CMake doesn't read CPPFLAGS
    CFLAGS="$CFLAGS $CPPFLAGS"
    CXXFLAGS="$CXXFLAGS $CPPFLAGS"
    # 3.9.3+git20261122.93d37d32f-1
    version_suffix=${snapshot:++git$snapshot}
    ;;
  RPM)
    # without LTO either, Valhalla's link would take hours
    CFLAGS=$(rpm --define '_lto_cflags %{nil}' --eval '%{optflags}' \
      | sed 's/ -g / /; s/ -grecord-gcc-switches//')
    CXXFLAGS=$CFLAGS
    LDFLAGS=$(rpm --define '_lto_cflags %{nil}' --eval '%{build_ldflags}')
    # 3.9.3^20261122git93d37d32f-1.el9, Fedora's form for a snapshot after a release
    version_suffix=${snapshot:+^${snapshot/./git}}
    ;;
esac
export CFLAGS CXXFLAGS LDFLAGS
build_flags=(-DCMAKE_EXE_LINKER_FLAGS="$LDFLAGS -pie" -DCMAKE_SHARED_LINKER_FLAGS="$LDFLAGS"
  -DCPACK_DEBIAN_PACKAGE_RELEASE="$release" -DCPACK_RPM_PACKAGE_RELEASE="$release"
  -DCPACK_RPM_PACKAGE_RELEASE_DIST=ON)

git clone --quiet --depth 1 --branch "$prime_server_version" --recurse-submodules \
  --shallow-submodules https://github.com/kevinkreiser/prime_server /build/prime_server
cmake -S /build/prime_server -B /build/prime_server/build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX=/usr -DENABLE_TESTS=OFF -DENABLE_WERROR=OFF \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON "${build_flags[@]}"
cmake --build /build/prime_server/build
cmake --install /build/prime_server/build --strip --prefix /build/prime_server/stage
libdir=$(cd /build/prime_server/stage && find . -name 'libprime_server.so.*' -type f -printf '%h\n' | cut -c3-)
cmake -S /src/packaging/prime_server -B /build/prime_server/package -G Ninja \
  -DPRIME_SERVER_STAGE=/build/prime_server/stage -DPRIME_SERVER_LIBDIR="$libdir" \
  -DPRIME_SERVER_VERSION="$prime_server_version" -DPRIME_SERVER_LICENSE=/build/prime_server/LICENSE.md \
  -DCPACK_GENERATOR="$gen" "${contact[@]}" "${build_flags[@]}"
(cd /build/prime_server/package && cpack -G "$gen" -B /build/packages)

# installed so that Valhalla's packages get a dependency on it
case $gen in
  DEB) dpkg -i /build/packages/*.deb ;;
  RPM) rpm -i --nosignature /build/packages/*.rpm ;;
esac

cmake -S /src -B /build/valhalla -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr \
  -DBUILD_SHARED_LIBS=ON -DENABLE_MAN_PAGES=ON -DENABLE_PYTHON_BINDINGS=OFF -DENABLE_TESTS=OFF \
  -DENABLE_CCACHE=OFF -DENABLE_SINGLE_FILES_WERROR=OFF -DCPACK_GENERATOR="$gen" \
  "${contact[@]}" "${build_flags[@]}" -DCPACK_PACKAGE_VERSION_SUFFIX="$version_suffix" \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON
cmake --build /build/valhalla
(cd /build/valhalla && cpack -G "$gen" -B /build/packages)

# CPack writes ldconfig calls into postinst and postrm unless the package brings its own: the
# library packages bring empty ones, their ldconfig trigger doing that work, dropped here
if [ "$gen" = DEB ]; then
  for deb in /build/packages/*.deb; do
    tree=$(mktemp -d)
    dpkg-deb -R "$deb" "$tree"
    emptied=""
    for script in postinst postrm; do
      if [ -f "$tree/DEBIAN/$script" ] && ! grep -qvE '^(#!/bin/sh|set -e)?$' "$tree/DEBIAN/$script"; then
        rm "$tree/DEBIAN/$script"
        emptied=1
      fi
    done
    if [ -n "$emptied" ]; then
      dpkg-deb --root-owner-group -b "$tree" "$deb" >/dev/null
    fi
    rm -rf "$tree"
  done
fi

cp /build/packages/*."${gen,,}" /out/
chown "${HOST_UID:-0}:${HOST_GID:-0}" /out/*."${gen,,}"
