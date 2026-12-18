# The host layer (CMakeLists.txt, RECOMP_HOST), included from the top
# level, so paths are relative to it.

include(FetchContent)

# iOS (iPadOS) and tvOS: ffmpeg, FreeType, glslang, SPIRV-Cross and LLVM
# are not built for them, so they are left out and their users fall back:
# no MP3 or media files (audio/source.cpp), no shaders compiled at run
# time (gfx/shader_compile.cpp), no demangled names. Build only the game's
# own target there: libraries that need one of them outright do not build.
if(CMAKE_SYSTEM_NAME STREQUAL "tvOS" OR CMAKE_SYSTEM_NAME STREQUAL "iOS")
  set(RECOMP_HOST_UIKIT ON)
else()
  set(RECOMP_HOST_UIKIT OFF)
endif()

find_package(SDL3 3.4 REQUIRED CONFIG)  # SDL_GPUVulkanOptions
find_package(Threads REQUIRED)
find_package(PkgConfig REQUIRED)
# ffmpeg (LGPL, linked dynamically): MP3 for Miles streams, Bink and
# console movies.
if(NOT RECOMP_HOST_UIKIT)
  pkg_check_modules(FFMPEG IMPORTED_TARGET
    libavformat libavcodec libavutil libswscale)
endif()
# FreeType (FTL, linked dynamically): the font engine of consoles whose
# font libraries are built on it (the PS4's libSceFontFt).
if(NOT RECOMP_HOST_UIKIT)
  find_package(Freetype REQUIRED)
endif()
if(APPLE)
  set(_llvm_default "/opt/homebrew/opt/llvm@22")  # Homebrew
else()
  set(_llvm_default "/usr/lib/llvm/22")
endif()
set(RECOMP_LLVM_ROOT "${_llvm_default}" CACHE PATH
    "LLVM install with include/llvm/Demangle and libLLVMDemangle.a in lib64 or lib")
# dxvk-native (d3d9 only, SDL3 WSI) for the D3D7 HLE's d3d9 backend. The
# game project sets the default; recomp_d3d7 exists only when it is set.
set(DXVK_NATIVE_DIR "" CACHE PATH "dxvk-native install prefix")

# Logging and dev switches (runtime/log.h, runtime/env.h).
add_library(recomp_log SHARED src/runtime/log.cpp src/runtime/env.cpp)
target_include_directories(recomp_log PUBLIC src)
target_compile_features(recomp_log PUBLIC cxx_std_20)

# HLSL (D3DX 9's dialect) to GLSL (runtime/hlsl/hlsl.h); no HLE in it,
# also used by the recomp_hlslc dev tool.
add_library(recomp_hlsl SHARED
  src/runtime/hlsl/preprocess.cpp
  src/runtime/hlsl/parse.cpp
  src/runtime/hlsl/check.cpp
  src/runtime/hlsl/glsl.cpp
  src/runtime/hlsl/hlsl.cpp
  src/runtime/hlsl/bytecode.cpp)
target_include_directories(recomp_hlsl PUBLIC src)
target_compile_features(recomp_hlsl PUBLIC cxx_std_20)
add_subdirectory(tools/hlslc)

# gfx::Device and its backends, and frame presentation with its dev aids
# (gfx/present.h); no HLE in it, shared by the graphics API modules
# below. Backends:
# - SDL_GPU (gfx/gpu_device.cpp): always; Vulkan, or Metal on macOS;
# - d3d9 through dxvk-native (gfx/d3d9_device.cpp): when DXVK_NATIVE_DIR
#   is set (Linux), with RECOMP_HAVE_D3D9 defined for its users too.
add_library(recomp_gfx SHARED
  src/runtime/gfx/format.cpp
  src/runtime/gfx/device.cpp
  src/runtime/gfx/present.cpp
  src/runtime/gfx/gpu_device.cpp
  src/runtime/gfx/shader_compile.cpp)
target_include_directories(recomp_gfx PUBLIC src)
target_compile_features(recomp_gfx PUBLIC cxx_std_20)
# Shaders translated at run time (Direct3D 9) are compiled then: glslang
# to SPIR-V, and SPIRV-Cross to MSL on macOS (gfx/shader_compile.cpp).
target_link_libraries(recomp_gfx PUBLIC SDL3::SDL3 recomp_hlsl PRIVATE recomp_log)
if(RECOMP_HOST_UIKIT)
  target_compile_definitions(recomp_gfx PRIVATE RECOMP_HAVE_SHADER_COMPILER=0)
else()
  find_package(glslang CONFIG REQUIRED)
  target_link_libraries(recomp_gfx PRIVATE
    glslang::glslang glslang::SPIRV glslang::glslang-default-resource-limits)
endif()
if(APPLE AND NOT RECOMP_HOST_UIKIT)
  # SPIRV-Cross's per-module configs do not find their dependencies.
  find_package(spirv_cross_core CONFIG REQUIRED)
  find_package(spirv_cross_glsl CONFIG REQUIRED)
  find_package(spirv_cross_msl CONFIG REQUIRED)
  target_link_libraries(recomp_gfx PRIVATE spirv-cross-msl)
endif()
# SDL_GPU's shaders, one GLSL source per stage (gfx/shaders): glslang
# compiles it to SPIR-V for Vulkan; for Metal, SPIRV-Cross turns a build
# with Metal's binding order (METAL defined) into MSL source. Either way
# the result is embedded in a header (ff_<stage>.h, array kFf<Stage>).
find_program(RECOMP_GLSLANG glslangValidator REQUIRED)
if(APPLE)
  find_program(RECOMP_SPIRV_CROSS spirv-cross REQUIRED)
endif()
set(_shader_dir "${CMAKE_CURRENT_BINARY_DIR}/gfx_shaders")
# ff.frag is built twice: kFfFragAlphaTest with ALPHA_TEST defined.
set(_shader_name_vert kFfVert)
set(_shader_name_frag kFfFrag)
set(_shader_name_frag_at kFfFragAlphaTest)
set(_shader_src_vert vert)
set(_shader_src_frag frag)
set(_shader_src_frag_at frag)
set(_shader_defs_frag_at -DALPHA_TEST)
if(APPLE)
  # 16-bit colour arithmetic on Metal (ff.frag, HALF).
  set(_shader_defs_frag -DHALF)
  list(APPEND _shader_defs_frag_at -DHALF)
endif()
foreach(_stage vert frag frag_at)
  set(_src "${CMAKE_CURRENT_SOURCE_DIR}/src/runtime/gfx/shaders/ff.${_shader_src_${_stage}}")
  set(_out "${_shader_dir}/ff_${_stage}.h")
  if(APPLE)
    add_custom_command(
      OUTPUT "${_out}"
      COMMAND "${CMAKE_COMMAND}" -E make_directory "${_shader_dir}"
      COMMAND "${RECOMP_GLSLANG}" -V --quiet -DMETAL ${_shader_defs_${_stage}}
              -S ${_shader_src_${_stage}} -o "${_shader_dir}/ff_${_stage}.spv" "${_src}"
      COMMAND "${RECOMP_SPIRV_CROSS}" --msl --msl-version 20100
              --msl-decoration-binding --msl-no-clip-distance-user-varying
              "${_shader_dir}/ff_${_stage}.spv" --output "${_shader_dir}/ff_${_stage}.metal"
      COMMAND "${CMAKE_COMMAND}" -DIN=${_shader_dir}/ff_${_stage}.metal -DOUT=${_out}
              -DNAME=${_shader_name_${_stage}}
              -P "${CMAKE_CURRENT_SOURCE_DIR}/cmake/embed_text.cmake"
      DEPENDS "${_src}" "${CMAKE_CURRENT_SOURCE_DIR}/cmake/embed_text.cmake" VERBATIM)
  else()
    add_custom_command(
      OUTPUT "${_out}"
      COMMAND "${CMAKE_COMMAND}" -E make_directory "${_shader_dir}"
      COMMAND "${RECOMP_GLSLANG}" -V --target-env vulkan1.0 --quiet ${_shader_defs_${_stage}}
              -S ${_shader_src_${_stage}} --vn ${_shader_name_${_stage}} -o "${_out}" "${_src}"
      DEPENDS "${_src}" VERBATIM)
  endif()
  target_sources(recomp_gfx PRIVATE "${_out}")
endforeach()
# ff.frag's source too: gpu_device.cpp compiles variants of it per state.
add_custom_command(
  OUTPUT "${_shader_dir}/ff_frag_glsl.h"
  COMMAND "${CMAKE_COMMAND}" -E make_directory "${_shader_dir}"
  COMMAND "${CMAKE_COMMAND}" -DIN=${CMAKE_CURRENT_SOURCE_DIR}/src/runtime/gfx/shaders/ff.frag
          -DOUT=${_shader_dir}/ff_frag_glsl.h -DNAME=kFfFragGlsl
          -P "${CMAKE_CURRENT_SOURCE_DIR}/cmake/embed_text.cmake"
  DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/src/runtime/gfx/shaders/ff.frag"
          "${CMAKE_CURRENT_SOURCE_DIR}/cmake/embed_text.cmake" VERBATIM)
target_sources(recomp_gfx PRIVATE "${_shader_dir}/ff_frag_glsl.h")
target_include_directories(recomp_gfx PRIVATE "${_shader_dir}")
# Per-pixel host paths: optimised in every build type.
set_source_files_properties(src/runtime/gfx/format.cpp
  TARGET_DIRECTORY recomp_gfx PROPERTIES COMPILE_OPTIONS "-O2")
if(DXVK_NATIVE_DIR)
  find_library(RECOMP_DXVK_D3D9 dxvk_d3d9
    PATHS "${DXVK_NATIVE_DIR}/lib64" "${DXVK_NATIVE_DIR}/lib" NO_DEFAULT_PATH REQUIRED)
  target_sources(recomp_gfx PRIVATE src/runtime/gfx/d3d9_device.cpp)
  target_link_libraries(recomp_gfx PUBLIC "${RECOMP_DXVK_D3D9}")
  target_compile_definitions(recomp_gfx PUBLIC RECOMP_HAVE_D3D9)
  # Only the d3d9 backend sees dxvk's Windows/D3D9 headers.
  set_source_files_properties(src/runtime/gfx/d3d9_device.cpp
    TARGET_DIRECTORY recomp_gfx PROPERTIES
    INCLUDE_DIRECTORIES "${DXVK_NATIVE_DIR}/include/dxvk"
    COMPILE_DEFINITIONS "DXVK_WSI_SDL3")
endif()

if(RECOMP_UI)
  # Pictures the runtime draws itself (runtime/ui/canvas.h): system
  # dialogs over a game's frames. fontconfig (MIT, linked dynamically)
  # finds the host's user interface font.
  find_package(Fontconfig REQUIRED)
  add_library(recomp_ui SHARED src/runtime/ui/canvas.cpp)
  target_include_directories(recomp_ui PUBLIC src)
  target_compile_features(recomp_ui PUBLIC cxx_std_20)
  target_link_libraries(recomp_ui PRIVATE recomp_log Freetype::Freetype Fontconfig::Fontconfig)
  set_source_files_properties(src/runtime/ui/canvas.cpp
    TARGET_DIRECTORY recomp_ui PROPERTIES COMPILE_OPTIONS "-O2")
endif()

if(FFMPEG_FOUND OR RECOMP_HOST_UIKIT)
  # The software mixer, its sources, the EAX model and the reverb; no HLE
  # in it.
  add_library(recomp_audio SHARED
    src/runtime/audio/source.cpp
    src/runtime/audio/mixer.cpp
    src/runtime/audio/reverb.cpp
    src/runtime/audio/digital_reverb.cpp
    src/runtime/audio/miles65.cpp
    src/runtime/audio/eax.cpp)
  target_include_directories(recomp_audio PUBLIC src)
  target_compile_features(recomp_audio PUBLIC cxx_std_20)
  target_link_libraries(recomp_audio PUBLIC SDL3::SDL3 recomp_log)
  if(FFMPEG_FOUND)
    target_link_libraries(recomp_audio PUBLIC PkgConfig::FFMPEG)
  else()
    target_compile_definitions(recomp_audio PRIVATE RECOMP_HAVE_FFMPEG=0)
  endif()
  # Per-sample host paths: optimised in every build type.
  set_source_files_properties(src/runtime/audio/mixer.cpp
    src/runtime/audio/source.cpp TARGET_DIRECTORY recomp_audio
    PROPERTIES COMPILE_OPTIONS "-O2")
  # The digital reverb and Miles 6.5's levels round like the original
  # only without contraction into FMA.
  set_source_files_properties(src/runtime/audio/digital_reverb.cpp
    src/runtime/audio/miles65.cpp TARGET_DIRECTORY recomp_audio
    PROPERTIES COMPILE_OPTIONS "-O2;-ffp-contract=off")
endif()

# LLVM's demanglers (llvm/Demangle/Demangle.h), static.
add_library(recomp_demangle INTERFACE)
if(NOT RECOMP_HOST_UIKIT)
  find_library(RECOMP_LLVM_DEMANGLE libLLVMDemangle.a
    PATHS "${RECOMP_LLVM_ROOT}/lib64" "${RECOMP_LLVM_ROOT}/lib" NO_DEFAULT_PATH REQUIRED)
  target_link_libraries(recomp_demangle INTERFACE "${RECOMP_LLVM_DEMANGLE}")
  target_include_directories(recomp_demangle INTERFACE "${RECOMP_LLVM_ROOT}/include")
endif()
