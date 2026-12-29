cmake_minimum_required(VERSION 3.21)
if(CMAKE_HOST_APPLE AND NOT CMAKE_OSX_DEPLOYMENT_TARGET)
    set(CMAKE_OSX_DEPLOYMENT_TARGET "14.0" CACHE STRING "Minimum macOS version for the Swift engine")
endif()
project(AgentMeterDesktop LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
option(AGENTMETER_CLI_ONLY "Build a headless reporter without Qt Widgets or a display server" OFF)
find_package(Qt6 6.8 REQUIRED COMPONENTS Core Network)
qt_standard_project_setup(REQUIRES 6.8)
if(NOT AGENTMETER_CLI_ONLY)
    find_package(Qt6 6.8 REQUIRED COMPONENTS Widgets Concurrent)
endif()

# Use the same SwiftPM product as the native tests. SwiftPM tracks its own
# inputs, including generated files and changes to the shared C headers.
find_program(SWIFT_EXECUTABLE swift REQUIRED)
set(swift_build
    "${SWIFT_EXECUTABLE}" build -c release
    --package-path "${CMAKE_CURRENT_SOURCE_DIR}/.."
    --scratch-path "${CMAKE_CURRENT_BINARY_DIR}/swift")
execute_process(
    COMMAND ${swift_build} --show-bin-path
    OUTPUT_VARIABLE engine_dir
    OUTPUT_STRIP_TRAILING_WHITESPACE
    COMMAND_ERROR_IS_FATAL ANY)
file(TO_CMAKE_PATH "${engine_dir}" engine_dir)
set(engine_file "${engine_dir}/${CMAKE_SHARED_LIBRARY_PREFIX}AgentMeterEngine${CMAKE_SHARED_LIBRARY_SUFFIX}")
add_library(AgentMeterEngine SHARED IMPORTED)
set_target_properties(AgentMeterEngine PROPERTIES
    IMPORTED_LOCATION "${engine_file}"
    INTERFACE_INCLUDE_DIRECTORIES "${CMAKE_CURRENT_SOURCE_DIR}/../SharedCore/include")
if(WIN32)
    set(engine_import "${engine_dir}/AgentMeterEngine.lib")
    set_target_properties(AgentMeterEngine PROPERTIES IMPORTED_IMPLIB "${engine_import}")
    list(APPEND swift_build -Xlinker "/IMPLIB:${engine_import}")
elseif(APPLE)
    set_target_properties(AgentMeterEngine PROPERTIES IMPORTED_SONAME "@rpath/libAgentMeterEngine.dylib")
elseif(UNIX)
    # SwiftPM emits a library without a SONAME. Never embed a builder's
    # absolute path in DT_NEEDED in the AppImage or standalone CLI.
    set_target_properties(AgentMeterEngine PROPERTIES IMPORTED_NO_SONAME TRUE)
    set(CMAKE_BUILD_RPATH_USE_ORIGIN TRUE)
endif()
add_custom_target(build_swift_engine
    COMMAND ${swift_build} --product AgentMeterEngine
    BYPRODUCTS "${engine_file}" ${engine_import}
    VERBATIM)
add_dependencies(AgentMeterEngine build_swift_engine)
if(WIN32)
    # All executables share a directory. Copy once per build, including
    # Swift-only changes for which the import library may be unchanged.
    add_custom_command(TARGET build_swift_engine POST_BUILD
        COMMAND "${CMAKE_COMMAND}" -E make_directory "$<TARGET_FILE_DIR:agentmeter>"
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${engine_file}" "$<TARGET_FILE_DIR:agentmeter>"
        VERBATIM)
    install(FILES "${engine_file}" DESTINATION "${CMAKE_INSTALL_BINDIR}")
else()
    install(FILES "${engine_file}" DESTINATION "${CMAKE_INSTALL_LIBDIR}")
endif()

# Both entry points link one reader, sampler, quota policy and query implementation.
qt_add_library(MeterEngine STATIC ../SharedCore/FleetSetup.c ../SharedCore/PhoneServer.c cli.cpp live.h limits.h meter.h meter.cpp counters.cpp)
target_sources(MeterEngine PRIVATE testprofile.cpp testprofile.h)
target_include_directories(MeterEngine PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/../SharedCore/include")
target_link_libraries(MeterEngine PUBLIC AgentMeterEngine Qt6::Core Qt6::Network)
if(APPLE)
    target_sources(MeterEngine PRIVATE ../SharedCore/GPU.c ../SharedCore/Tasks.c)
    target_link_libraries(MeterEngine PRIVATE "-framework IOKit" "-framework CoreFoundation")
endif()
if(WIN32)
    target_link_libraries(MeterEngine PRIVATE psapi advapi32 pdh ws2_32)
endif()
if(MSVC)
    target_compile_options(MeterEngine PUBLIC /utf-8)
endif()
enable_testing()
qt_add_executable(agentmeter console.cpp)
target_link_libraries(agentmeter PRIVATE MeterEngine)
if(APPLE)
    set_property(TARGET agentmeter APPEND PROPERTY INSTALL_RPATH "@loader_path/../${CMAKE_INSTALL_LIBDIR}")
endif()
install(TARGETS agentmeter RUNTIME DESTINATION "${CMAKE_INSTALL_BINDIR}")
add_test(NAME headless COMMAND agentmeter --version --json)
qt_add_executable(engine_abi ../Tests/EngineABI.c)
target_link_libraries(engine_abi PRIVATE AgentMeterEngine)
add_test(NAME swift-engine-abi COMMAND engine_abi)
# The synthetic reader benchmark keeps the real desktop reader alive across
# polls. Build it explicitly and run it through Tests/index_reader.py.
qt_add_executable(index_reader_benchmark ../Tests/IndexReader.cpp)
target_link_libraries(index_reader_benchmark PRIVATE MeterEngine)
set_target_properties(index_reader_benchmark PROPERTIES EXCLUDE_FROM_ALL TRUE)
if(WIN32)
    # The child process is a fixture in the same executable. No provider is started.
    qt_add_executable(quota_terminal_test
        ../Tests/QuotaTerminal.c
        ../SharedCore/QuotaTerminal.c)
    target_include_directories(quota_terminal_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../SharedCore/include")
    add_test(NAME quota-terminal COMMAND quota_terminal_test)
    set_tests_properties(quota-terminal PROPERTIES TIMEOUT 15)
    # Replace the Windows event/counter sources at compile time. This test
    # never opens a machine-wide trace or collects the runner's disk traffic.
    add_executable(disk_audit_windows_test ../Tests/DiskAuditWindows.c ../SharedCore/StorageDiskAudit.c)
    set_target_properties(disk_audit_windows_test PROPERTIES
        C_STANDARD 11 C_STANDARD_REQUIRED TRUE AUTOMOC OFF AUTOUIC OFF)
    target_include_directories(disk_audit_windows_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../SharedCore/include")
    target_link_libraries(disk_audit_windows_test PRIVATE advapi32)
    add_test(NAME disk-audit-windows COMMAND disk_audit_windows_test)
    set_tests_properties(disk-audit-windows PROPERTIES TIMEOUT 15)
endif()
if(AGENTMETER_CLI_ONLY)
    return()
endif()

qt_add_executable(AgentMeterDesktop WIN32 MACOSX_BUNDLE main.cpp insights.h)
target_link_libraries(AgentMeterDesktop PRIVATE MeterEngine Qt6::Widgets Qt6::Concurrent)
if(WIN32)
    target_sources(AgentMeterDesktop PRIVATE ../Packaging/Qt/icon.rc)
    target_include_directories(AgentMeterDesktop PRIVATE ../Packaging/Qt)
endif()
add_test(NAME desktop COMMAND AgentMeterDesktop --self-test)
set_tests_properties(desktop PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
add_test(NAME ipc COMMAND AgentMeterDesktop --ipc-test)
find_package(Python3 QUIET COMPONENTS Interpreter)
if(Python3_Interpreter_FOUND)
    add_test(NAME isolated-desktop
        COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/../Tests/desktop_profile.py"
            "$<TARGET_FILE:AgentMeterDesktop>" "$<TARGET_FILE:agentmeter>")
    set_tests_properties(isolated-desktop PROPERTIES TIMEOUT 90)
endif()

# Exercise the actual panel widgets against a temporary Swift history.
qt_add_executable(panel_tests ../Tests/PanelTests.cpp)
target_compile_definitions(panel_tests
    PRIVATE STORAGE_PANEL_FIXTURE="${CMAKE_CURRENT_SOURCE_DIR}/../Tests/storage-panel.fixture")
target_link_libraries(panel_tests
    PRIVATE
        MeterEngine
        Qt6::Widgets
        Qt6::Concurrent)
add_test(NAME panels COMMAND panel_tests)
set_tests_properties(panels PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")

# Raster resources keep SVG plugins out of the runtime packages.
qt_add_resources(AgentMeterDesktop "providers" PREFIX "/" FILES
    icons/antigravity.png icons/claude.png icons/codex.png icons/gemini.png icons/grok.png)

qt_add_resources(AgentMeterDesktop "brand" PREFIX "/" BASE "../Packaging" FILES "../Packaging/AgentMeter.png")

# Test-only probe. It is never installed or included in desktop packages.
qt_add_executable(resource_tests resource_tests.cpp)
target_compile_definitions(resource_tests
    PRIVATE PROCESS_ATTRIBUTION_FIXTURE="${CMAKE_CURRENT_SOURCE_DIR}/../Tests/process-attribution.tsv")
target_link_libraries(resource_tests PRIVATE MeterEngine)
add_test(NAME resources COMMAND resource_tests)
add_test(NAME agent-policy COMMAND resource_tests --agent-policy)
