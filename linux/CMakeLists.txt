cmake_minimum_required(VERSION 3.21)
project(elis VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE RelWithDebInfo)
endif()

find_package(Qt6 6.5 REQUIRED COMPONENTS Core Widgets Network DBus Svg Sql Test)
find_package(KF6CoreAddons REQUIRED)
find_package(KF6XmlGui REQUIRED)
set(CMAKE_AUTORCC ON)

# KParts: the real package when libkf6parts-dev is installed, else headers unpacked by
# scripts/fetch-kparts-headers.sh linked against the runtime library (no root needed).
find_package(KF6Parts QUIET)
if(NOT TARGET KF6::Parts)
  find_path(KPARTS_INCLUDE_DIR kparts/readonlypart.h
    PATHS ${CMAKE_SOURCE_DIR}/.deps/usr/include/KF6/KParts NO_DEFAULT_PATH)
  find_library(KPARTS_LIBRARY NAMES libKF6Parts.so.6 KF6Parts)
  if(NOT KPARTS_INCLUDE_DIR OR NOT KPARTS_LIBRARY)
    message(FATAL_ERROR "KParts headers not found: install libkf6parts-dev or run scripts/fetch-kparts-headers.sh")
  endif()
  add_library(KF6::Parts UNKNOWN IMPORTED)
  set_target_properties(KF6::Parts PROPERTIES
    IMPORTED_LOCATION ${KPARTS_LIBRARY}
    INTERFACE_INCLUDE_DIRECTORIES ${KPARTS_INCLUDE_DIR}
    INTERFACE_LINK_LIBRARIES "KF6::CoreAddons;KF6::XmlGui")
endif()

# ElisBridge: ElisCore (shared/ElisCore, shared with the Mac) behind a C ABI, built by SwiftPM with the Swift stdlib
# linked in, so running Elis needs no Swift runtime
find_program(SWIFT swift DOC "the Swift 6.3 toolchain's swift, which builds linux/bridge")
if(NOT SWIFT)
  message(FATAL_ERROR "swift not found: install Swift 6.3 (the swift.org tarball or swiftly) and put it on PATH, or pass -DSWIFT=/path/to/swift")
endif()
set(ELIS_BRIDGE ${CMAKE_BINARY_DIR}/swift/release/libElisBridge.so)
file(GLOB_RECURSE ELIS_BRIDGE_SOURCES CONFIGURE_DEPENDS ${CMAKE_SOURCE_DIR}/bridge/Sources/*.swift ${CMAKE_SOURCE_DIR}/bridge/Sources/*.c ${CMAKE_SOURCE_DIR}/bridge/Sources/*.h ${CMAKE_SOURCE_DIR}/../shared/ElisCore/Sources/*.swift
  ${CMAKE_SOURCE_DIR}/../shared/ElisCore/Sources/*.[ch] ${CMAKE_SOURCE_DIR}/../shared/ElisCore/Sources/*.modulemap)
add_custom_command(OUTPUT ${ELIS_BRIDGE}
  # a soname, so what links it records the name and finds it on the rpath, not this build path
  COMMAND ${SWIFT} build -c release -Xswiftc -static-stdlib -Xlinker -soname=libElisBridge.so -Xlinker --strip-all --package-path ${CMAKE_SOURCE_DIR}/bridge --scratch-path ${CMAKE_BINARY_DIR}/swift --product ElisBridge
  COMMAND ${CMAKE_COMMAND} -E touch ${ELIS_BRIDGE} # SwiftPM leaves an unchanged product's time alone
  DEPENDS ${ELIS_BRIDGE_SOURCES} ${CMAKE_SOURCE_DIR}/bridge/Package.swift ${CMAKE_SOURCE_DIR}/../shared/ElisCore/Package.swift
  COMMENT "Building ElisBridge (Swift ElisCore)" USES_TERMINAL VERBATIM)
add_custom_target(elis-bridge DEPENDS ${ELIS_BRIDGE})
add_library(ElisBridge SHARED IMPORTED)
set_target_properties(ElisBridge PROPERTIES IMPORTED_LOCATION ${ELIS_BRIDGE} INTERFACE_INCLUDE_DIRECTORIES ${CMAKE_SOURCE_DIR}/bridge/include)
add_dependencies(ElisBridge elis-bridge)

set(ELIS_SWIFT_CTL ${CMAKE_BINARY_DIR}/helper/elisctl)
add_custom_command(OUTPUT ${ELIS_SWIFT_CTL}
  COMMAND ${SWIFT} build -c release -Xswiftc -static-stdlib -Xlinker --strip-all --package-path ${CMAKE_SOURCE_DIR}/bridge --scratch-path ${CMAKE_BINARY_DIR}/swift-ctl --product elisctl-linux
  COMMAND ${CMAKE_COMMAND} -E make_directory ${CMAKE_BINARY_DIR}/helper
  COMMAND ${CMAKE_COMMAND} -E copy ${CMAKE_BINARY_DIR}/swift-ctl/release/elisctl-linux ${ELIS_SWIFT_CTL}
  COMMAND ${CMAKE_COMMAND} -E touch ${ELIS_SWIFT_CTL}
  DEPENDS ${ELIS_BRIDGE_SOURCES} ${CMAKE_SOURCE_DIR}/bridge/Package.swift ${CMAKE_SOURCE_DIR}/bridge/Package.resolved ${CMAKE_SOURCE_DIR}/../shared/ElisCore/Package.swift
  COMMENT "Building Swift elisctl helper" USES_TERMINAL VERBATIM)
add_custom_target(elis-swift-ctl ALL DEPENDS ${ELIS_SWIFT_CTL})

# zmx: the Mac's patched zmx, which Live panes run under. macos/scripts/setup.sh pins it, its patches and its zig
# (ZMX_ZIG_FORMULA) and builds it here for the host arch; its stamp makes a rebuild free until a pin or patch moves.
if(CMAKE_HOST_SYSTEM_PROCESSOR MATCHES "^(x86_64|amd64|AMD64)$")
  set(ELIS_ZMX_ARCH x86_64)
elseif(CMAKE_HOST_SYSTEM_PROCESSOR MATCHES "^(aarch64|arm64)$")
  set(ELIS_ZMX_ARCH aarch64)
else()
  message(FATAL_ERROR "zmx builds for x86_64 and aarch64 only, not ${CMAKE_HOST_SYSTEM_PROCESSOR}")
endif()
file(GLOB ELIS_ZIG_HINTS $ENV{HOME}/.local/opt/zig-*-linux-0.16.*)
find_program(ZIG zig HINTS ${ELIS_ZIG_HINTS} DOC "zig 0.16, which builds zmx")
if(ZIG)
  execute_process(COMMAND ${ZIG} version OUTPUT_VARIABLE ELIS_ZIG_VERSION OUTPUT_STRIP_TRAILING_WHITESPACE)
endif()
find_program(GIT git)
find_program(SHASUM shasum)
if(NOT ZIG OR NOT ELIS_ZIG_VERSION MATCHES "^0\\.16\\." OR NOT GIT OR NOT SHASUM)
  message(FATAL_ERROR "zmx needs zig 0.16 (found: ${ZIG} ${ELIS_ZIG_VERSION}), git and shasum (perl). Unpack "
    "https://ziglang.org/download/0.16.0/zig-${ELIS_ZMX_ARCH}-linux-0.16.0.tar.xz and pass -DZIG=<dir>/zig")
endif()
set(ELIS_ZMX ${CMAKE_BINARY_DIR}/zmx)
file(GLOB ELIS_ZMX_PATCHES CONFIGURE_DEPENDS ${CMAKE_SOURCE_DIR}/../macos/scripts/zmx-patches/*.patch ${CMAKE_SOURCE_DIR}/../macos/scripts/zmx-patches/ghostty/*.patch)
# zmx.BUILD is that stamp: a Live daemon created before this state dir first ran the build predates it (session.attach)
add_custom_command(OUTPUT ${ELIS_ZMX} ${ELIS_ZMX}.BUILD
  COMMAND ${CMAKE_COMMAND} -E env ELIS_ZMX_ZIG=${ZIG} ELIS_ZMX_TARGET=${ELIS_ZMX_ARCH}-linux-musl
    ELIS_ZMX_STAGE_DIR=${CMAKE_BINARY_DIR}/zmx-stage ELIS_ZMX_STAMP_FILE=${CMAKE_BINARY_DIR}/zmx-stage.stamp
    bash ${CMAKE_SOURCE_DIR}/../macos/scripts/setup.sh --zmx-only
  COMMAND ${CMAKE_COMMAND} -E copy ${CMAKE_BINARY_DIR}/zmx-stage/zmx ${ELIS_ZMX}
  COMMAND ${CMAKE_COMMAND} -E copy ${CMAKE_BINARY_DIR}/zmx-stage.stamp ${ELIS_ZMX}.BUILD
  DEPENDS ${CMAKE_SOURCE_DIR}/../macos/scripts/setup.sh ${ELIS_ZMX_PATCHES}
  COMMENT "Building the patched zmx" USES_TERMINAL VERBATIM)
add_custom_target(elis-zmx ALL DEPENDS ${ELIS_ZMX}) # not `zmx`, the output's own name

add_library(elis-core STATIC src/core/store.cpp src/core/control.cpp src/core/launcher.cpp src/core/keymap.cpp src/core/hooks.cpp src/core/restore.cpp src/core/commands.cpp src/core/installers.cpp src/core/zmx.cpp src/core/transcript.cpp src/core/upload.cpp src/core/ci.cpp src/core/assistant.cpp)
target_include_directories(elis-core PUBLIC src/core)
target_link_libraries(elis-core PUBLIC Qt6::Core ElisBridge PRIVATE Qt6::Sql)

find_package(KF6Config REQUIRED)
find_package(KF6WidgetsAddons REQUIRED)
add_library(elis-ui STATIC src/app/mainwindow.cpp src/app/config.cpp src/app/settingsdialog.cpp src/app/sidebar.cpp src/app/palette.cpp src/app/overlay.cpp src/app/dashboard.cpp src/app/library.cpp src/app/remote.cpp src/app/remoteviewer.cpp src/app/presentation.cpp src/app/remotemirror.cpp src/app/attention.cpp src/app/konsoleprivate.cpp src/app/controlui.cpp src/app/help.cpp src/app/smoothwheel.cpp src/app/phone.cpp src/app/assistantrunner.cpp src/app/assistantview.cpp src/app/detectedlaunchers.cpp src/app/paneleadcover.cpp src/app/cipanel.cpp src/ctl/qrcodegen/qrcodegen.cpp
  resources/resources.qrc)
target_include_directories(elis-ui PUBLIC src/app)
find_package(KF6Notifications REQUIRED)
find_package(KF6SyntaxHighlighting REQUIRED)
find_package(KF6WindowSystem REQUIRED)
target_link_libraries(elis-ui PUBLIC elis-core Qt6::Widgets Qt6::DBus Qt6::Svg KF6::Parts KF6::Notifications KF6::SyntaxHighlighting KF6::WindowSystem KF6::ConfigCore KF6::WidgetsAddons ${CMAKE_DL_LIBS})

# Page overlays (session.overlay.open --html/--url) need Qt WebEngine; without it the build refuses them as before.
set(ELIS_WEBENGINE AUTO CACHE STRING "Build page overlays with Qt WebEngine: AUTO, ON or OFF")
set_property(CACHE ELIS_WEBENGINE PROPERTY STRINGS AUTO ON OFF)
if(NOT ELIS_WEBENGINE STREQUAL "OFF")
  find_package(Qt6 QUIET COMPONENTS WebEngineWidgets WebChannel)
  if(ELIS_WEBENGINE STREQUAL "ON" AND NOT TARGET Qt6::WebEngineWidgets)
    message(FATAL_ERROR "ELIS_WEBENGINE=ON but Qt6WebEngineWidgets was not found: install qt6-webengine-dev")
  endif()
endif()
if(NOT ELIS_WEBENGINE STREQUAL "OFF" AND TARGET Qt6::WebEngineWidgets)
  message(STATUS "Page overlays: on (Qt WebEngine)")
  target_compile_definitions(elis-core PUBLIC ELIS_HAS_WEBENGINE)
  target_sources(elis-ui PRIVATE src/app/pageoverlay.cpp src/app/pagecontent.cpp src/app/textpage.cpp src/app/links.cpp)
  target_link_libraries(elis-ui PUBLIC Qt6::WebEngineWidgets Qt6::WebChannel)
else()
  message(STATUS "Page overlays: off (no Qt WebEngine)")
endif()
add_executable(elis src/app/main.cpp)
target_link_libraries(elis PRIVATE elis-ui Qt6::Network KF6::ConfigCore)

add_dependencies(elis elis-zmx) # spawned from the app's own directory

add_executable(elisctl src/ctl/elisctl.cpp)
target_link_libraries(elisctl PRIVATE elis-core Qt6::Network)
add_dependencies(elisctl elis-swift-ctl)

# shared with the Mac app; installed as share/elis/agent-status and share/elis/skill/elis
set(ELIS_AGENT_STATUS ${CMAKE_SOURCE_DIR}/../shared/agent-status)
set(ELIS_SKILL ${CMAKE_SOURCE_DIR}/../plugins/elis/skills/elis)
set(ELIS_MARKDOWN ${CMAKE_SOURCE_DIR}/../shared/page-assets/markdown) # the page renderers, as share/elis/markdown

enable_testing()
add_executable(test_core tests/test_core.cpp)
target_link_libraries(test_core PRIVATE elis-core Qt6::Sql Qt6::Test)
target_compile_definitions(test_core PRIVATE ELIS_SOURCE_AGENT_STATUS="${ELIS_AGENT_STATUS}" ELIS_SOURCE_ASSISTANT_FIXTURES="${CMAKE_SOURCE_DIR}/../shared/fixtures/assistant")
add_dependencies(test_core elis-zmx) # Zmx::executable() is beside the binary
add_test(NAME core COMMAND test_core)
add_executable(test_remote tests/test_remote.cpp)
target_link_libraries(test_remote PRIVATE elis-core Qt6::Test)
add_test(NAME remote COMMAND test_remote)
add_executable(test_ui tests/test_ui.cpp)
target_link_libraries(test_ui PRIVATE elis-ui Qt6::Network Qt6::Test)
target_compile_definitions(test_ui PRIVATE ELIS_TEST_FIXTURES="${CMAKE_SOURCE_DIR}/tests/fixtures"
  ELIS_TEST_ASSISTANT_FIXTURES="${CMAKE_SOURCE_DIR}/../shared/fixtures/assistant")
add_test(NAME ui COMMAND test_ui)
# Chromium refuses to run as root with its sandbox (CI containers), and draws nothing offscreen without software GL
set_tests_properties(ui PROPERTIES ENVIRONMENT
  "QT_QPA_PLATFORM=offscreen;ELIS_STATE_DIR=/tmp/elis-test-ui;QTWEBENGINE_DISABLE_SANDBOX=1;QTWEBENGINE_CHROMIUM_FLAGS=--disable-gpu;QT_QUICK_BACKEND=software")

target_sources(elis-core PRIVATE src/core/filetree.cpp src/core/fileicons.cpp)
target_sources(elis-ui PRIVATE src/app/filepanel.cpp src/app/fileviewer.cpp resources/fileicons.qrc)
add_executable(test_filepanel tests/test_filepanel.cpp)
target_link_libraries(test_filepanel PRIVATE elis-ui Qt6::Test)
add_test(NAME filepanel COMMAND test_filepanel)
set_tests_properties(filepanel PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")

include(GNUInstallDirs)
install(TARGETS elis elisctl RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(PROGRAMS ${ELIS_ZMX} DESTINATION ${CMAKE_INSTALL_LIBEXECDIR}/elis) # off PATH, as the Mac's bundle keeps it
install(FILES ${ELIS_ZMX}.BUILD DESTINATION ${CMAKE_INSTALL_LIBEXECDIR}/elis)
install(PROGRAMS ${CMAKE_BINARY_DIR}/helper/elisctl DESTINATION ${CMAKE_INSTALL_LIBEXECDIR}/elis)
file(RELATIVE_PATH ELIS_LIBEXEC_FROM_BIN ${CMAKE_INSTALL_PREFIX}/${CMAKE_INSTALL_BINDIR} ${CMAKE_INSTALL_PREFIX}/${CMAKE_INSTALL_LIBEXECDIR}/elis)
target_compile_definitions(elis-core PUBLIC ELIS_LIBEXEC_FROM_BIN="${ELIS_LIBEXEC_FROM_BIN}")
install(FILES ${CMAKE_BINARY_DIR}/zmx-stage/LICENSE DESTINATION ${CMAKE_INSTALL_DOCDIR} RENAME zmx-LICENSE)
install(FILES ${ELIS_BRIDGE} DESTINATION ${CMAKE_INSTALL_LIBDIR}/elis)
file(RELATIVE_PATH ELIS_BRIDGE_RPATH ${CMAKE_INSTALL_PREFIX}/${CMAKE_INSTALL_BINDIR} ${CMAKE_INSTALL_PREFIX}/${CMAKE_INSTALL_LIBDIR}/elis)
set_target_properties(elis elisctl PROPERTIES INSTALL_RPATH "$ORIGIN/${ELIS_BRIDGE_RPATH}")
configure_file(packaging/elis.desktop.in elis.desktop @ONLY) # Exec is absolute: the Plasma menu does not see ~/.local/bin
install(FILES ${CMAKE_CURRENT_BINARY_DIR}/elis.desktop DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
install(DIRECTORY resources/icons/ DESTINATION ${CMAKE_INSTALL_DATADIR}/icons)
install(DIRECTORY ${ELIS_AGENT_STATUS} USE_SOURCE_PERMISSIONS DESTINATION ${CMAKE_INSTALL_DATADIR}/elis)
install(DIRECTORY ${ELIS_SKILL} USE_SOURCE_PERMISSIONS DESTINATION ${CMAKE_INSTALL_DATADIR}/elis/skill)
install(DIRECTORY ${ELIS_MARKDOWN} DESTINATION ${CMAKE_INSTALL_DATADIR}/elis)
# a build-tree run finds the shipped agent-status package and skill in the source tree
target_compile_definitions(elis-ui PRIVATE ELIS_SOURCE_AGENT_STATUS="${ELIS_AGENT_STATUS}" ELIS_SOURCE_SKILL="${ELIS_SKILL}"
  ELIS_SOURCE_MARKDOWN="${ELIS_MARKDOWN}")

# `cpack -G DEB -D CPACK_PACKAGE_VERSION=X.Y.Z` (or `-G RPM`) from a build configured with -DCMAKE_INSTALL_PREFIX=/usr.
# Depends comes from dpkg-shlibdeps, so the package installs only beside the Qt/KF6 it was built against.
set(CPACK_PACKAGE_NAME elis)
set(CPACK_PACKAGE_CONTACT "NaikSoftware <https://github.com/NaikSoftware/elis/issues>")
set(CPACK_PACKAGE_DESCRIPTION_SUMMARY "Terminal workspace for AI coding agents")
set(CPACK_DEBIAN_PACKAGE_HOMEPAGE "https://naiksoftware.github.io/elis/")
set(CPACK_DEBIAN_PACKAGE_SECTION x11)
set(CPACK_DEBIAN_FILE_NAME DEB-DEFAULT)
set(CPACK_DEBIAN_PACKAGE_SHLIBDEPS ON)
# loaded as a plugin or run as a command, so dpkg-shlibdeps cannot see them
set(CPACK_DEBIAN_PACKAGE_DEPENDS "konsole-kpart, openssl")
set(CPACK_DEBIAN_PACKAGE_RECOMMENDS "wl-clipboard | xclip, bluez")
# `-G RPM` likewise: rpmbuild's automatic requirements pin the Qt/KF6 libraries it was built against
set(CPACK_RPM_FILE_NAME RPM-DEFAULT)
set(CPACK_RPM_PACKAGE_LICENSE MIT)
set(CPACK_RPM_PACKAGE_URL "https://naiksoftware.github.io/elis/")
set(CPACK_RPM_PACKAGE_REQUIRES "konsole-part, openssl")
set(CPACK_RPM_PACKAGE_SUGGESTS "wl-clipboard, bluez")
# the filesystem and hicolor packages own these
set(CPACK_RPM_EXCLUDE_FROM_AUTO_FILELIST_ADDITION /usr/libexec /usr/share/applications /usr/share/icons /usr/share/icons/hicolor)
foreach(size 16 22 24 32 48 64 128 256 512)
  list(APPEND CPACK_RPM_EXCLUDE_FROM_AUTO_FILELIST_ADDITION /usr/share/icons/hicolor/${size}x${size} /usr/share/icons/hicolor/${size}x${size}/apps)
endforeach()
include(CPack)
