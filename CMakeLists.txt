cmake_minimum_required(VERSION 3.26)
project(slimtui_python LANGUAGES CXX)

find_package(Python 3.13 REQUIRED COMPONENTS Interpreter Development.Module Development.SABIModule)
find_package(nanobind CONFIG REQUIRED)
find_program(ZIG_EXECUTABLE zig REQUIRED)

# Pass the wheel's minimum OS to Zig as well as the C++ compiler.
if(APPLE)
    if(NOT CMAKE_OSX_DEPLOYMENT_TARGET)
        execute_process(COMMAND sw_vers -productVersion OUTPUT_VARIABLE host_os
                        OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)
        string(REGEX MATCH "^[0-9]+" major "${host_os}")
        set(CMAKE_OSX_DEPLOYMENT_TARGET "${major}.0")
    endif()
    set(arch "${CMAKE_SYSTEM_PROCESSOR}")
    if(CMAKE_OSX_ARCHITECTURES AND NOT CMAKE_OSX_ARCHITECTURES STREQUAL arch)
        message(FATAL_ERROR "Build a native, single-architecture wheel")
    endif()
    if(arch STREQUAL "arm64")
        set(arch aarch64)
    endif()
    set(zig_target "-Dtarget=${arch}-macos.${CMAKE_OSX_DEPLOYMENT_TARGET}")
endif()

# Let Zig own dependency tracking, even when reusing the CMake build directory.
set(prefix "${CMAKE_CURRENT_BINARY_DIR}/native")
set(archive "${prefix}/lib/${CMAKE_STATIC_LIBRARY_PREFIX}slimtui${CMAKE_STATIC_LIBRARY_SUFFIX}")
add_custom_target(slimtui_native
    # Wheels must run on CPUs without the build host's optional instructions.
    COMMAND "${ZIG_EXECUTABLE}" build c-api -Dc-api-only -Doptimize=safe
            -Dcpu=baseline ${zig_target} --prefix "${prefix}"
    WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
    BYPRODUCTS "${archive}" "${prefix}/include/slimtui.h"
    VERBATIM)
nanobind_add_module(_native NB_STATIC STABLE_ABI python/adapter.cpp)
target_compile_features(_native PRIVATE cxx_std_17)
add_dependencies(_native slimtui_native)
target_include_directories(_native PRIVATE "${prefix}/include")
target_link_libraries(_native PRIVATE "${archive}")
install(TARGETS _native LIBRARY DESTINATION slimtui)

# Import the freshly built extension directly, independent of any installed slimtui.
# The Python Context subclass also calls _checkbox and _input_text.
nanobind_add_stub(slimtui_stubs
    MODULE _native
    OUTPUT _native.pyi
    MARKER_FILE py.typed
    PATTERN_FILE "${CMAKE_CURRENT_SOURCE_DIR}/python/stubs.pattern"
    INCLUDE_PRIVATE
    PYTHON_PATH $<TARGET_FILE_DIR:_native>
    DEPENDS _native)
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/_native.pyi"
              "${CMAKE_CURRENT_BINARY_DIR}/py.typed" DESTINATION slimtui)
