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
target_sources(MeterEngine PRIVATE testprofile.cpp testprofile.h ../SharedCore/QuotaMark.c)
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    target_sources(MeterEngine PRIVATE ../SharedCore/LinuxStorageIO.c ../SharedCore/LinuxRuntime.c)
endif()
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
add_executable(storage_folder_evidence ../Tests/StorageFoldersEvidence.c ../SharedCore/StorageFolders.c)
set_target_properties(storage_folder_evidence PROPERTIES
    C_STANDARD 11 C_STANDARD_REQUIRED TRUE AUTOMOC OFF AUTOUIC OFF)
target_include_directories(storage_folder_evidence PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../SharedCore/include")
add_test(NAME storage-folder-evidence COMMAND storage_folder_evidence)
if(APPLE OR CMAKE_SYSTEM_NAME STREQUAL "Linux")
    # Use synthetic procfs and sysfs directories only. The test observes no
    # live process, drive or credentials, including on a developer's Mac.
    add_executable(storage_linux_io ../Tests/StorageLinuxIO.c ../SharedCore/LinuxStorageIO.c)
    set_target_properties(storage_linux_io PROPERTIES
        C_STANDARD 11 C_STANDARD_REQUIRED TRUE AUTOMOC OFF AUTOUIC OFF)
    target_include_directories(storage_linux_io PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../SharedCore/include")
    target_compile_definitions(storage_linux_io PRIVATE AM_LINUX_IO_FIXTURE=1)
    add_test(NAME linux-storage-counters COMMAND storage_linux_io)
    add_executable(linux_runtime ../Tests/LinuxRuntime.c ../SharedCore/LinuxRuntime.c ../SharedCore/LinuxStorageIO.c)
    set_target_properties(linux_runtime PROPERTIES
        C_STANDARD 11 C_STANDARD_REQUIRED TRUE AUTOMOC OFF AUTOUIC OFF)
    target_include_directories(linux_runtime PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../SharedCore/include")
    target_compile_definitions(linux_runtime PRIVATE AM_LINUX_RUNTIME_FIXTURE=1 AM_LINUX_IO_FIXTURE=1)
    add_test(NAME linux-runtime-counters COMMAND linux_runtime)
endif()
# The synthetic reader benchmark keeps the real desktop reader alive across
# polls. Build it explicitly and run it through Tests/index_reader.py.
qt_add_executable(index_reader_benchmark ../Tests/IndexReader.cpp)
target_link_libraries(index_reader_benchmark PRIVATE MeterEngine)
set_target_properties(index_reader_benchmark PROPERTIES EXCLUDE_FROM_ALL TRUE)

# Isolated OS-counter smoke test. These helpers are never installed or
# linked into AgentMeter. The small writer has no Qt or Swift dependency.
add_executable(storage_process_worker ../Tests/StorageProcessWorker.c)
set_target_properties(storage_process_worker PROPERTIES
    C_STANDARD 11 C_STANDARD_REQUIRED TRUE AUTOMOC OFF AUTOUIC OFF)
qt_add_executable(storage_process_probe ../Tests/StorageProcessProbe.cpp counters.cpp)
target_compile_definitions(storage_process_probe PRIVATE AM_STORAGE_PROCESS_PROBE=1)
target_include_directories(storage_process_probe PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../SharedCore/include")
target_link_libraries(storage_process_probe PRIVATE Qt6::Core)
if(APPLE)
    target_sources(storage_process_probe PRIVATE ../SharedCore/Tasks.c)
    target_link_libraries(storage_process_probe PRIVATE "-framework IOKit" "-framework CoreFoundation")
elseif(WIN32)
    target_link_libraries(storage_process_probe PRIVATE psapi advapi32 pdh)
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    target_sources(storage_process_probe PRIVATE ../SharedCore/LinuxStorageIO.c ../SharedCore/LinuxRuntime.c)
endif()
if(MSVC)
    set_property(TARGET storage_process_worker PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
    target_compile_options(storage_process_probe PRIVATE /utf-8)
endif()
find_package(Python3 QUIET COMPONENTS Interpreter)
if(Python3_Interpreter_FOUND)
    add_test(NAME storage-processes
        COMMAND "${Python3_EXECUTABLE}" -B "${CMAKE_CURRENT_SOURCE_DIR}/../Tests/storage_processes.py"
            "$<TARGET_FILE:storage_process_probe>" "$<TARGET_FILE:storage_process_worker>"
            --cli "$<TARGET_FILE:agentmeter>" --scratch "${CMAKE_CURRENT_BINARY_DIR}")
    set_tests_properties(storage-processes PROPERTIES TIMEOUT 60)
endif()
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
    # Synthetic PnP list and IOCTL replies, including removal and timeout.
    # No device discovery, PowerShell checks or physical disk access.
    add_executable(storage_device_windows_test ../Tests/StorageDeviceWindows.c
        ../SharedCore/StorageDevice.c ../SharedCore/FleetPrivacy.c)
    set_target_properties(storage_device_windows_test PROPERTIES
        C_STANDARD 11 C_STANDARD_REQUIRED TRUE AUTOMOC OFF AUTOUIC OFF)
    target_include_directories(storage_device_windows_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../SharedCore/include")
    target_link_libraries(storage_device_windows_test PRIVATE bcrypt)
    add_test(NAME storage-device-windows COMMAND storage_device_windows_test)
    set_tests_properties(storage-device-windows PROPERTIES TIMEOUT 15)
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
if(Python3_Interpreter_FOUND)
    add_test(NAME isolated-desktop
        COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/../Tests/desktop_profile.py"
            "$<TARGET_FILE:AgentMeterDesktop>" "$<TARGET_FILE:agentmeter>")
    set_tests_properties(isolated-desktop PROPERTIES TIMEOUT 90)
endif()

# Exercise the actual panel widgets against a temporary Swift history.
qt_add_executable(panel_tests ../Tests/PanelTests.cpp)
target_compile_definitions(panel_tests PRIVATE AGENTMETER_PRIVATE_TESTS)

# Keep key creation, decryption and interactive challenges out of the engine,
# packaged CLI and headless build. Tests never ask for real user credentials.
qt_add_executable(guard_recipient ../Tests/GuardRecipient.cpp)
target_link_libraries(guard_recipient PRIVATE Qt6::Core)
add_test(NAME guard-recipient COMMAND guard_recipient)
set_tests_properties(guard-recipient PROPERTIES TIMEOUT 30)
if(UNIX AND NOT APPLE)
    find_package(OpenSSL 3.0 QUIET COMPONENTS Crypto)
endif()
foreach(viewer AgentMeterDesktop panel_tests guard_recipient)
    target_sources(${viewer} PRIVATE GuardRecipient.cpp)
    if(WIN32)
        target_link_libraries(${viewer} PRIVATE user32 ncrypt bcrypt)
    elseif(UNIX AND NOT APPLE AND TARGET OpenSSL::Crypto)
        target_link_libraries(${viewer} PRIVATE OpenSSL::Crypto)
        target_compile_definitions(${viewer} PRIVATE AGENTMETER_GUARD_OPENSSL)
    endif()
endforeach()
if(WIN32)
    qt_add_executable(private_review_windows ../Tests/PrivateReviewWindows.cpp)
    add_test(NAME private-review-windows COMMAND private_review_windows -platform offscreen)
    set_tests_properties(private-review-windows PROPERTIES TIMEOUT 10)
    foreach(viewer AgentMeterDesktop panel_tests private_review_windows)
        target_sources(${viewer} PRIVATE PrivateReviewWindows.cpp)
        target_link_libraries(${viewer} PRIVATE Qt6::Widgets windowsapp wtsapi32 runtimeobject user32)
    endforeach()
endif()
if(MSVC)
    # The dashboard and its widget tests instantiate the complete set of
    # views. Their optimized C++ objects can exceed the COFF section limit.
    target_compile_options(AgentMeterDesktop PRIVATE "$<$<COMPILE_LANGUAGE:CXX>:/bigobj>")
    target_compile_options(panel_tests PRIVATE "$<$<COMPILE_LANGUAGE:CXX>:/bigobj>")
endif()
qt_add_resources(panel_tests "storage_qa"
    PREFIX "/qa" BASE "${CMAKE_CURRENT_SOURCE_DIR}/../Tests"
    FILES "${CMAKE_CURRENT_SOURCE_DIR}/../Tests/storage-panel.fixture")
target_compile_definitions(panel_tests PRIVATE STORAGE_PANEL_FIXTURE=":/qa/storage-panel.fixture")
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
