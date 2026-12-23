cmake_minimum_required(VERSION 3.20)
project(MarkdownTableEditor VERSION 1.0.1 LANGUAGES CXX OBJCXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_OBJCXX_STANDARD 17)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_OSX_DEPLOYMENT_TARGET "11.0")
set(CMAKE_OSX_ARCHITECTURES "arm64;x86_64")
if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()

# Host plugin interface + Scintilla headers (read-only; NO host changes).
set(NPP_MACOS_DIR      "${CMAKE_SOURCE_DIR}/../../notepad-plus-plus-macos")
set(NPP_PLUGIN_INCLUDE "${NPP_MACOS_DIR}/src")
set(SCINTILLA_INCLUDE  "${NPP_MACOS_DIR}/scintilla/include")

# Upstream code (krotname/NppMarkdownTableEditor 16ab7cf): the core, the
# coordinator and the localization tables are byte-identical; PluginLogic is
# the platform-independent half of the upstream PluginDefinition.cpp,
# extracted verbatim; PluginSettings keeps the upstream interface over a
# portable INI reader. MarkdownTableEditor.mm is the macOS platform layer.
set(MDTE_PORTABLE_SOURCES
    src/MarkdownTableCore.cpp
    src/AutoFormatCoordinator.cpp
    src/PluginLocalization.cpp
    src/PluginSettings.cpp
    src/PluginLogic.cpp)

add_library(MarkdownTableEditor SHARED
    src/MarkdownTableEditor.mm
    ${MDTE_PORTABLE_SOURCES})
target_include_directories(MarkdownTableEditor PRIVATE src ${NPP_PLUGIN_INCLUDE} ${SCINTILLA_INCLUDE})
target_link_libraries(MarkdownTableEditor PRIVATE "-framework Cocoa")
target_compile_options(MarkdownTableEditor PRIVATE
    -Wall -Wno-unused-parameter -fvisibility=hidden
    $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
set_target_properties(MarkdownTableEditor PROPERTIES PREFIX "" SUFFIX ".dylib")
target_link_options(MarkdownTableEditor PRIVATE "-Wl,-current_version,${PROJECT_VERSION}")
target_compile_definitions(MarkdownTableEditor PRIVATE MDTE_VERSION_STR="${PROJECT_VERSION}")

# ── Upstream test suites (all pure C++; run with ctest) ──────────────────
enable_testing()

# CoreSmoke drives the scenario and golden-fixture suites; the fixture is
# found relative to the repo root.
add_executable(mdte_core_tests
    tests/CoreSmoke.cpp
    tests/ScenarioTests.cpp
    tests/GoldenFixtureTests.cpp
    src/MarkdownTableCore.cpp
    src/PluginLogic.cpp)
target_include_directories(mdte_core_tests PRIVATE src tests)
add_test(NAME mdte_core_tests COMMAND mdte_core_tests WORKING_DIRECTORY "${CMAKE_SOURCE_DIR}")

add_executable(mdte_coordinator_tests
    tests/AutoFormatCoordinatorTests.cpp
    tests/CoordinatorTestsMain.cpp
    src/AutoFormatCoordinator.cpp)
target_include_directories(mdte_coordinator_tests PRIVATE src tests)
add_test(NAME mdte_coordinator_tests COMMAND mdte_coordinator_tests)

# The upstream CI performance guards; slower, so not part of the default
# ctest label but built and runnable (./build/mdte_perf_tests).
add_executable(mdte_perf_tests
    tests/CorePerformance.cpp
    src/MarkdownTableCore.cpp)
target_include_directories(mdte_perf_tests PRIVATE src tests)

# ── Toolbar icon generator (run manually; the PNGs are committed) ─────────
add_executable(mdte_icons tools/make_toolbar_icons.mm)
target_include_directories(mdte_icons PRIVATE src)
target_link_libraries(mdte_icons PRIVATE "-framework Cocoa")
target_compile_options(mdte_icons PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)

# Install layout (loader rule: <folder>/<folder>.dylib). The icon PNGs go to
# resources/, where the host's toolbar hint lookup finds them.
set(PLUGIN_INSTALL_DIR "$ENV{HOME}/Library/Application Support/Nextpad++/plugins/MarkdownTableEditor"
    CACHE PATH "Install folder of the plugin")
install(TARGETS MarkdownTableEditor DESTINATION "${PLUGIN_INSTALL_DIR}")
install(FILES "${CMAKE_SOURCE_DIR}/LICENSE" DESTINATION "${PLUGIN_INSTALL_DIR}")
install(DIRECTORY "${CMAKE_SOURCE_DIR}/resources/icons/" DESTINATION "${PLUGIN_INSTALL_DIR}/resources"
        FILES_MATCHING PATTERN "*.png")
