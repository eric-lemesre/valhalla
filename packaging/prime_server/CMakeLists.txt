# Packages prime_server, whose own project doesn't include CPack, as RPMs: a library and a -devel
# package (the Debian packages come from packaging/debian/prime-server). Configure with
# -DPRIME_SERVER_STAGE=<dir prime_server was installed to with --prefix>
# -DPRIME_SERVER_LIBDIR=<its lib dir, relative> -DPRIME_SERVER_VERSION=<x.y.z>, then run cpack.
cmake_minimum_required(VERSION 3.15)
project(prime_server_package NONE)

set(stage "${PRIME_SERVER_STAGE}")
set(libdir "${PRIME_SERVER_LIBDIR}")

# keeps the library executable, rpm only reads the sonames of executable files
install(DIRECTORY "${stage}/${libdir}/" DESTINATION "${libdir}" COMPONENT runtime USE_SOURCE_PERMISSIONS
  FILES_MATCHING PATTERN "libprime_server.so.*" PATTERN "cmake" EXCLUDE PATTERN "pkgconfig" EXCLUDE)
install(DIRECTORY "${stage}/include/" DESTINATION include COMPONENT devel)
install(DIRECTORY "${stage}/${libdir}/" DESTINATION "${libdir}" COMPONENT devel
  FILES_MATCHING PATTERN "libprime_server.so" PATTERN "*.pc" PATTERN "*.cmake")

set(CPACK_PACKAGING_INSTALL_PREFIX "/usr")
set(CPACK_PACKAGE_NAME "prime_server")
set(CPACK_PACKAGE_VERSION "${PRIME_SERVER_VERSION}")
if(NOT CPACK_PACKAGE_CONTACT)
  message(FATAL_ERROR "CPACK_PACKAGE_CONTACT must name the maintainer of these packages")
endif()
set(CPACK_PACKAGE_DESCRIPTION_SUMMARY "Non-blocking web server API for distributed computing")
set(CPACK_COMPONENTS_ALL runtime devel)

set(CPACK_RPM_COMPONENT_INSTALL ON)
set(CPACK_RPM_FILE_NAME "RPM-DEFAULT")
set(CPACK_RPM_PACKAGE_LICENSE "BSD-2-Clause")
set(CPACK_RPM_PACKAGE_URL "https://github.com/kevinkreiser/prime_server")
set(CPACK_RPM_PACKAGE_DESCRIPTION "An HTTP server and a pipeline of workers communicating over ZeroMQ,
as used by the Valhalla routing services.")
set(CPACK_RPM_RUNTIME_PACKAGE_NAME "prime_server")
set(CPACK_RPM_DEVEL_PACKAGE_NAME "prime_server-devel")
set(CPACK_RPM_DEVEL_PACKAGE_REQUIRES "prime_server = ${PRIME_SERVER_VERSION}")

include(CPack)
