# dmrender — a generalised wrapper over Vulkan and Metal.
#
# One frame loop written against the abstract interfaces in render_pipeline/ produces identical
# output on Windows (Vulkan) and macOS (Metal). Exactly one backend is compiled per configure;
# which one is decided here and nowhere else, so nothing downstream needs a platform #ifdef.

cmake_minimum_required(VERSION 3.20)

project(dmrender
        VERSION 0.1.0
        DESCRIPTION "Generalised graphics wrapper over Vulkan and Metal"
        LANGUAGES C CXX)

# Objective-C++ is enabled after project() rather than listed in it: APPLE is only defined once
# project() has run, so testing it beforehand silently takes the wrong branch and the .mm files
# never get a compiler.
if(APPLE)
    enable_language(OBJCXX)
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

include(GNUInstallDirs)
include(CMakePackageConfigHelpers)

# --- Options ---------------------------------------------------------------------------------
option(DMRENDER_VALIDATION "Enable the Vulkan validation layer" OFF)
option(DMRENDER_BUILD_SAMPLES "Build the sample programs" OFF)

# Where to find the vendored dependencies. Overridable so a consumer that already checked out
# GLFW or ImGui elsewhere can point at its own copy instead of initialising our submodules.
set(DMRENDER_GLFW_DIR  "${CMAKE_CURRENT_SOURCE_DIR}/external/glfw"
        CACHE PATH "GLFW source directory")
set(DMRENDER_IMGUI_DIR "${CMAKE_CURRENT_SOURCE_DIR}/external/imgui"
        CACHE PATH "Dear ImGui source directory")

# --- Backend selection -----------------------------------------------------------------------
#
# Decided before the dependencies, because the ImGui target below has to compile the matching
# renderer backend and imgui_impl_vulkan.h includes <vulkan/vulkan.h> directly.
if(APPLE)
    set(DMRENDER_BACKEND "Metal")
elseif(WIN32)
    set(DMRENDER_BACKEND "Vulkan")
    find_package(Vulkan REQUIRED)
else()
    message(FATAL_ERROR "dmrender supports Apple (Metal) and Windows (Vulkan) only.")
endif()
message(STATUS "dmrender: ${DMRENDER_BACKEND} backend")

# --- Dependencies ----------------------------------------------------------------------------
#
# Both are guarded on the target already existing, because the common case is being pulled in with
# add_subdirectory() by a project that has its own GLFW and ImGui. Defining them twice is a hard
# error, and quietly building a second copy would be worse than the error.

if(NOT TARGET glfw)
    if(NOT EXISTS "${DMRENDER_GLFW_DIR}/CMakeLists.txt")
        message(FATAL_ERROR
                "GLFW not found at ${DMRENDER_GLFW_DIR}.\n"
                "Run: git submodule update --init --recursive\n"
                "or set DMRENDER_GLFW_DIR to an existing checkout.")
    endif()
    set(GLFW_BUILD_DOCS OFF CACHE BOOL "" FORCE)
    set(GLFW_BUILD_TESTS OFF CACHE BOOL "" FORCE)
    set(GLFW_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
    add_subdirectory("${DMRENDER_GLFW_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/glfw" EXCLUDE_FROM_ALL)
endif()

# ImGui ships no CMakeLists, so the target is assembled here. It carries the platform backend
# (always GLFW) and the *renderer* backend for whichever graphics API this configure selected —
# imgui_impl_vulkan and imgui_impl_metal are precisely the kind of per-backend branch this
# library exists to keep out of application code.
if(NOT TARGET imgui)
    if(NOT EXISTS "${DMRENDER_IMGUI_DIR}/imgui.cpp")
        message(FATAL_ERROR
                "Dear ImGui not found at ${DMRENDER_IMGUI_DIR}.\n"
                "Run: git submodule update --init --recursive\n"
                "or set DMRENDER_IMGUI_DIR to an existing checkout.")
    endif()

    set(_imgui_sources
            "${DMRENDER_IMGUI_DIR}/imgui.cpp"
            "${DMRENDER_IMGUI_DIR}/imgui_draw.cpp"
            "${DMRENDER_IMGUI_DIR}/imgui_tables.cpp"
            "${DMRENDER_IMGUI_DIR}/imgui_widgets.cpp"
            "${DMRENDER_IMGUI_DIR}/backends/imgui_impl_glfw.cpp")
    if(APPLE)
        list(APPEND _imgui_sources "${DMRENDER_IMGUI_DIR}/backends/imgui_impl_metal.mm")
    else()
        list(APPEND _imgui_sources "${DMRENDER_IMGUI_DIR}/backends/imgui_impl_vulkan.cpp")
    endif()

    add_library(imgui STATIC ${_imgui_sources})
    target_include_directories(imgui PUBLIC
            "${DMRENDER_IMGUI_DIR}"
            "${DMRENDER_IMGUI_DIR}/backends")
    target_link_libraries(imgui PUBLIC glfw)
    if(APPLE)
        target_link_libraries(imgui PUBLIC "-framework Metal" "-framework QuartzCore")
    else()
        # imgui_impl_vulkan.h includes <vulkan/vulkan.h>, so this is a compile requirement of the
        # backend header and not only a link one.
        target_link_libraries(imgui PUBLIC Vulkan::Vulkan)
    endif()
    set_target_properties(imgui PROPERTIES POSITION_INDEPENDENT_CODE ON)
endif()

# --- Sources ---------------------------------------------------------------------------------

file(GLOB DMRENDER_PUBLIC_HEADERS "${CMAKE_CURRENT_SOURCE_DIR}/render_pipeline/*.hpp")
file(GLOB DMRENDER_INTERFACE_SRC  "${CMAKE_CURRENT_SOURCE_DIR}/render_pipeline/*.cpp")

if(DMRENDER_BACKEND STREQUAL "Metal")
    file(GLOB DMRENDER_BACKEND_SRC
            "${CMAKE_CURRENT_SOURCE_DIR}/render_metal/*.hpp"
            "${CMAKE_CURRENT_SOURCE_DIR}/render_metal/*.mm")
    set(DMRENDER_BACKEND_DIR "${CMAKE_CURRENT_SOURCE_DIR}/render_metal")
else()
    file(GLOB DMRENDER_BACKEND_SRC
            "${CMAKE_CURRENT_SOURCE_DIR}/render_vulkan/*.hpp"
            "${CMAKE_CURRENT_SOURCE_DIR}/render_vulkan/*.cpp")
    set(DMRENDER_BACKEND_DIR "${CMAKE_CURRENT_SOURCE_DIR}/render_vulkan")
endif()

add_library(dmrender STATIC
        ${DMRENDER_PUBLIC_HEADERS}
        ${DMRENDER_INTERFACE_SRC}
        ${DMRENDER_BACKEND_SRC})
add_library(dmrender::dmrender ALIAS dmrender)

# --- Interface -------------------------------------------------------------------------------
#
# Only render_pipeline/ is public. The backend directory is deliberately PRIVATE: no public header
# includes a Vulkan, Metal, GLFW or ImGui header — GLFWwindow appears solely as a forward
# declaration — so a consumer compiles against the abstraction and nothing else.
#
# Two spellings are offered for installed use, `"Device.hpp"` and `<dmrender/Device.hpp>`, so the
# existing flat includes keep working while new code can qualify them.
target_include_directories(dmrender
        PUBLIC
            $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/render_pipeline>
            $<INSTALL_INTERFACE:${CMAKE_INSTALL_INCLUDEDIR}/dmrender>
            $<INSTALL_INTERFACE:${CMAKE_INSTALL_INCLUDEDIR}>
        PRIVATE
            ${DMRENDER_BACKEND_DIR}
            # The backend translation units include each other two ways — flat
            # ("VulkanDevice.hpp") and root-relative (<render_vulkan/VulkanDevice.hpp>) — so both
            # the backend directory and the source root have to be reachable. Private: none of it
            # appears in a public header.
            ${CMAKE_CURRENT_SOURCE_DIR})

# PRIVATE, and wrapped in BUILD_INTERFACE, for two separate reasons.
#
# PRIVATE is the honest answer: no public header includes a GLFW or ImGui header — GLFWwindow is a
# forward declaration and the ImGui helpers take only wrapper types — so a consumer needs neither
# on its include path to compile against this library. Static-library PRIVATE dependencies still
# propagate for *linking*, which is what makes the final executable resolve.
#
# BUILD_INTERFACE keeps them out of the exported interface. They are vendored here as a
# convenience for source builds; an installed consumer brings its own GLFW and ImGui, and
# dmrenderConfig.cmake says so rather than letting it fail at link time.
target_link_libraries(dmrender PRIVATE
        $<BUILD_INTERFACE:glfw>
        $<BUILD_INTERFACE:imgui>)

if(APPLE)
    target_link_libraries(dmrender PUBLIC
            "-framework Cocoa"
            "-framework QuartzCore"
            "-framework Metal"
            "-framework Foundation")
elseif(WIN32)
    target_link_libraries(dmrender PUBLIC Vulkan::Vulkan)
endif()

target_compile_definitions(dmrender PRIVATE
        ENABLE_VALIDATION_LAYER=$<BOOL:${DMRENDER_VALIDATION}>)

if(MSVC)
    # /bigobj: the backend translation units exceed the default section limit.
    target_compile_options(dmrender PRIVATE /bigobj)
endif()

set_target_properties(dmrender PROPERTIES
        POSITION_INDEPENDENT_CODE ON
        VERSION ${PROJECT_VERSION})

if(DMRENDER_BUILD_SAMPLES AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/samples/CMakeLists.txt")
    add_subdirectory(samples)
endif()

# --- Install / export ------------------------------------------------------------------------
#
# Lets the library be consumed three ways: add_subdirectory or FetchContent for local work, and
# find_package(dmrender) once installed. Only dmrender itself is exported — GLFW and ImGui are
# built here for convenience and an installed consumer is expected to bring its own, which is why
# the package config re-finds them rather than assuming.

install(TARGETS dmrender
        EXPORT dmrenderTargets
        ARCHIVE DESTINATION ${CMAKE_INSTALL_LIBDIR}
        LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR}
        RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})

install(FILES ${DMRENDER_PUBLIC_HEADERS}
        DESTINATION ${CMAKE_INSTALL_INCLUDEDIR}/dmrender)

install(EXPORT dmrenderTargets
        FILE dmrenderTargets.cmake
        NAMESPACE dmrender::
        DESTINATION ${CMAKE_INSTALL_LIBDIR}/cmake/dmrender)

write_basic_package_version_file(
        "${CMAKE_CURRENT_BINARY_DIR}/dmrenderConfigVersion.cmake"
        VERSION ${PROJECT_VERSION}
        COMPATIBILITY SameMinorVersion)

configure_package_config_file(
        "${CMAKE_CURRENT_SOURCE_DIR}/cmake/dmrenderConfig.cmake.in"
        "${CMAKE_CURRENT_BINARY_DIR}/dmrenderConfig.cmake"
        INSTALL_DESTINATION ${CMAKE_INSTALL_LIBDIR}/cmake/dmrender)

install(FILES
        "${CMAKE_CURRENT_BINARY_DIR}/dmrenderConfig.cmake"
        "${CMAKE_CURRENT_BINARY_DIR}/dmrenderConfigVersion.cmake"
        DESTINATION ${CMAKE_INSTALL_LIBDIR}/cmake/dmrender)
