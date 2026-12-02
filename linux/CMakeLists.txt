# Project-level configuration.
cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "lang")
# The unique GTK application identifier for this application. See:
# https://wiki.gnome.org/HowDoI/ChooseApplicationID
set(APPLICATION_ID "io.github.halffd.lang")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

# Load bundled libraries from the lib/ directory relative to the binary.
set(CMAKE_INSTALL_RPATH "$ORIGIN/lib")

# Root filesystem for cross-building.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  set(CMAKE_SYSROOT ${FLUTTER_TARGET_PLATFORM_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH ${CMAKE_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
endif()

# Define build configuration options.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE
    STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
    "Debug" "Profile" "Release")
endif()

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_14)
  target_compile_options(${TARGET} PRIVATE -Wall -Werror -Wno-deprecated-declarations -Wno-sometimes-uninitialized)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# System-level dependencies.
find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# Only the install-generated bundle's copy of the executable will launch
# correctly, since the resources must in the right relative locations. To avoid
# people trying to run the unbundled copy, put it in a subdirectory instead of
# the default top-level location.
set_target_properties(${BINARY_NAME}
  PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)

# Disable deprecated literal operator warnings for flutter_secure_storage_linux
# due to deprecated literal operator declarations in json.hpp
# Guarded: only apply when the plugin target exists (the plugin list
# regenerates on pub get; an empty list must not break configure).
if(TARGET flutter_secure_storage_linux_plugin)
  target_compile_options(flutter_secure_storage_linux_plugin PRIVATE -Wno-deprecated-literal-operator)
endif()


# === Installation ===
# By default, "installing" just makes a relocatable bundle in the build
# directory.
set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

# Start with a clean build bundle directory every time.
install(CODE "
  file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}/\")
  " COMPONENT Runtime)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

# Bundled libraries are installed under their real versioned names
# (e.g. libwpe-1.0.so.1.9.5), but their dependents reference them by
# soname (e.g. libwpe-1.0.so.1). Install each library and create the
# soname symlink in the bundle so the app is self-contained instead of
# silently resolving sonames from the host system.
#
# A bundled library also drags in its own dependencies: libWPEWebKit
# needs libjxl, libavif, libenchant and about a hundred more. The
# bundle's lib directory is on the RPATH, so the loader resolves those
# sonames there first and fails when they are missing. The whole
# dependency closure therefore has to be bundled as well, or the app
# dies at startup with "error while loading shared libraries".
#
# find_package_handle_standard_args and friends are not needed here:
# the closure is read straight out of each ELF's DT_NEEDED entries and
# resolved against the system library paths.
function(bundle_dependency_closure LIBRARY OUT_VAR)
  set(_collected ${ARGN})
  set(_pending "${LIBRARY}")
  # the sonames already claimed by a collected library, so a library
  # is never pulled in twice. The file name and the soname it declares
  # are both registered.
  set(_known_sonames "")
  while(_pending)
    # CMake 4 removed the POP_FRONT sub-command, so the queue is
    # drained with GET + REMOVE_AT instead.
    list(GET _pending 0 _current)
    list(REMOVE_AT _pending 0)
    if(_current IN_LIST _collected)
      continue()
    endif()
    list(APPEND _collected "${_current}")
    get_filename_component(_current_name "${_current}" NAME)
    list(APPEND _known_sonames "${_current_name}")

    execute_process(
      COMMAND readelf -d "${_current}"
      OUTPUT_VARIABLE _dynamic
      RESULT_VARIABLE _result
      ERROR_QUIET)
    if(NOT _result EQUAL 0)
      continue()
    endif()
    # the soname this library declares
    string(REGEX MATCH "Library soname: *\\[([^]]+)\\]" _soname_line "${_dynamic}")
    if(_soname_line)
      string(REGEX REPLACE ".*\\[([^]]+)\\]" "\\1" _current_soname "${_soname_line}")
      list(APPEND _known_sonames "${_current_soname}")
    endif()
    # each DT_NEEDED entry looks like "(NEEDED) Shared library: [libfoo.so.1]"
    string(REGEX MATCHALL "Shared library: \\[([^]]+)\\]" _needed "${_dynamic}")
    foreach(_match IN LISTS _needed)
      string(REGEX REPLACE ".*\\[([^]]+)\\]" "\\1" _soname "${_match}")
      if(_soname STREQUAL "")
        continue()
      endif()
      if(_soname IN_LIST _known_sonames)
        continue()
      endif()
      # resolve the soname to a real file on the system
      find_library(_resolved_${_soname}
        NAMES ${_soname}
        PATHS /usr/lib /usr/lib64 /usr/local/lib /usr/local/lib64
        NO_DEFAULT_PATH)
      if(_resolved_${_soname})
        list(APPEND _pending "${_resolved_${_soname}}")
      endif()
    endforeach()
  endwhile()
  set(${OUT_VAR} ${_collected} PARENT_SCOPE)
endfunction()

set(BUNDLED_LIB_SONAME_MAP "")
set(BUNDLED_LIBRARIES_WITH_DEPS "")
foreach(bundled_library ${PLUGIN_BUNDLED_LIBRARIES})
  bundle_dependency_closure("${bundled_library}" _closure)
  foreach(closure_library IN LISTS _closure)
    install(FILES "${closure_library}"
      DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
      COMPONENT Runtime)
    execute_process(
      COMMAND readelf -d "${closure_library}"
      OUTPUT_VARIABLE ELF_DYNAMIC
      RESULT_VARIABLE ELF_RESULT
      ERROR_QUIET)
    if(ELF_RESULT EQUAL 0)
      string(REGEX MATCH "Library soname: *\\[[^]]+\\]" SONAME_LINE "${ELF_DYNAMIC}")
      if(SONAME_LINE)
        string(REGEX REPLACE ".*\\[([^]]+)\\]" "\\1" BUNDLED_LIB_SONAME "${SONAME_LINE}")
        get_filename_component(BUNDLED_LIB_REAL "${closure_library}" NAME)
        if(NOT BUNDLED_LIB_SONAME STREQUAL BUNDLED_LIB_REAL)
          list(APPEND BUNDLED_LIB_SONAME_MAP "${BUNDLED_LIB_SONAME}:${BUNDLED_LIB_REAL}")
        endif()
      endif()
    endif()
  endforeach(closure_library)
endforeach(bundled_library)
if(BUNDLED_LIB_SONAME_MAP)
  list(REMOVE_DUPLICATES BUNDLED_LIB_SONAME_MAP)
  install(CODE "
    foreach(entry IN ITEMS ${BUNDLED_LIB_SONAME_MAP})
      string(REGEX MATCH \"^([^:]+):(.+)$\" _m \"\${entry}\")
      set(_soname \"\${CMAKE_MATCH_1}\")
      set(_real \"\${CMAKE_MATCH_2}\")
      file(CREATE_LINK \"\${_real}\" \"\${CMAKE_INSTALL_PREFIX}/lib/\${_soname}\" SYMBOLIC)
      message(STATUS \"symlink \${CMAKE_INSTALL_PREFIX}/lib/\${_soname} -> \${_real}\")
    endforeach()
    " COMPONENT Runtime)
endif()

# tray_manager links against Ayatana appindicator/dbusmenu, which the plugin's
# bundled_libraries list does not include. Those sonames are resolved from the
# build host, so a bundle copied to a machine without the dev packages dies at
# startup with "error while loading shared libraries". Install them beside the
# plugins, with soname links, so the bundle stays self-contained.
if(TARGET tray_manager_plugin)
  set(TRAY_RUNTIME_SONAMES
    libayatana-appindicator3.so.1
    libayatana-indicator3.so.7
    libayatana-ido3-0.4.so.0
    libdbusmenu-glib.so.4
    libdbusmenu-gtk3.so.4
  )
  foreach(tray_soname IN LISTS TRAY_RUNTIME_SONAMES)
    string(MAKE_C_IDENTIFIER "${tray_soname}" tray_var)
    # Default search covers distro multiarch paths (/usr/lib/x86_64-linux-gnu).
    find_library(${tray_var} NAMES "${tray_soname}")
    if(NOT ${tray_var})
      message(FATAL_ERROR
        "tray_manager needs ${tray_soname} at build time; install libayatana-appindicator3-dev")
    endif()
    get_filename_component(tray_real "${${tray_var}}" REALPATH)
    get_filename_component(tray_real_name "${tray_real}" NAME)
    install(FILES "${tray_real}"
      DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
    install(CODE "
      file(CREATE_LINK \"${tray_real_name}\" \"\${CMAKE_INSTALL_PREFIX}/lib/${tray_soname}\" SYMBOLIC)
      " COMPONENT Runtime)
  endforeach()
endif()

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/linux/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Produce distributable packages at the end of every release build, not only
# when the unified script drives it. Debug builds have no AOT library, so they
# cannot be packaged. scripts/lang.sh later repackages once lang-cli has been
# compiled, so the final artifacts always include it.
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(CODE "
    execute_process(
      COMMAND \"${PROJECT_SOURCE_DIR}/../scripts/package_linux.sh\" \"\${CMAKE_INSTALL_PREFIX}\"
      RESULT_VARIABLE _package_result
    )
    if(NOT _package_result EQUAL 0)
      message(WARNING \"Linux packaging failed: \${_package_result}\")
    endif()
    " COMPONENT Runtime)
endif()

