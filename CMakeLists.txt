cmake_minimum_required(VERSION 3.29)
project(EVERDUSK_Build NONE)

if(NOT CMAKE_GENERATOR MATCHES "Ninja")
    message(FATAL_ERROR "EVERDUSK uses Ninja. Run build.ps1, which "
      "configures CMake with -G Ninja.")
endif()

set(BUILD_MODE "Default" CACHE STRING
  "Odin optimisation profile: Default, Release, Smol, Production"
)
set_property(CACHE BUILD_MODE PROPERTY STRINGS
  Default Release Smol Production
)
option(BUILD_VET "Enable Odin vet and strict style checks" OFF)
option(BUILD_DEBUG "Enable Odin debug information and ODIN_DEBUG" OFF)
set(BUILD_VARIANT "" CACHE STRING
  "Build output/cache variant; normally supplied by build.ps1"
)

if(NOT BUILD_MODE MATCHES "^(Default|Release|Smol|Production)$")
    message(FATAL_ERROR "Invalid BUILD_MODE '${BUILD_MODE}'."
      "Use Default, Release, Smol, or Production.")
endif()

if(BUILD_VARIANT STREQUAL "")
    string(TOLOWER "${BUILD_MODE}" _mode_lower)
    set(BUILD_VARIANT "windows-${_mode_lower}")
    if(BUILD_DEBUG)
        string(APPEND BUILD_VARIANT "-debug")
    endif()
    if(BUILD_VET)
        string(APPEND BUILD_VARIANT "-vet")
    endif()
endif()

set(PROJECT_ROOT "${CMAKE_CURRENT_SOURCE_DIR}")
set(DIST_ROOT "${PROJECT_ROOT}/dist")
set(CACHE_ROOT "${DIST_ROOT}/build/cache/${BUILD_VARIANT}")
set(STAGE_ROOT "${DIST_ROOT}/build/stage")
set(ODIN_OUTPUT "${CACHE_ROOT}/EVERDUSK.exe")
set(ODIN_PDB_OUTPUT "${CACHE_ROOT}/EVERDUSK.pdb")
set(ODIN_OUTPUTS "${ODIN_OUTPUT}")
set(APP_ICON_SOURCE "${PROJECT_ROOT}/data/Common/AppIcon.svg")
set(GENERATED_DATA_ROOT "${PROJECT_ROOT}/data/Generated")
set(APP_ICON_OUTPUT "${GENERATED_DATA_ROOT}/AppIcon.png")
set(APP_ICON_ICO_OUTPUT "${GENERATED_DATA_ROOT}/AppIcon.ico")
set(APP_ICON_BIG_OUTPUT "${GENERATED_DATA_ROOT}/AppIconBig.png")
set(GRAPHICS_SOURCE_ROOT "${PROJECT_ROOT}/src/shaders/graphics")
set(COMPUTE_SOURCE_ROOT "${PROJECT_ROOT}/src/shaders/compute")
set(GRAPHICS_OUTPUT_ROOT "${GENERATED_DATA_ROOT}/shaders/graphics")
set(COMPUTE_OUTPUT_ROOT "${GENERATED_DATA_ROOT}/shaders/compute")
set(COMMON_DATA_ROOT "${PROJECT_ROOT}/data/Common")
set(WINDOWS_DATA_ROOT "${PROJECT_ROOT}/data/Windows")
set(STAGE_EXECUTABLE "${STAGE_ROOT}/EVERDUSK.exe")
set(STAGE_PDB "${STAGE_ROOT}/EVERDUSK.pdb")
set(STAGE_STAMP "${STAGE_ROOT}/.stage-stamp")

find_program(ODIN_EXECUTABLE NAMES odin odin.exe REQUIRED)
find_program(SLANGC_EXECUTABLE NAMES slangc slangc.exe
  HINTS "${PROJECT_ROOT}/tools" REQUIRED)
find_program(SHADERCROSS_EXECUTABLE NAMES shadercross shadercross.exe
  HINTS "${PROJECT_ROOT}/tools" REQUIRED)
find_program(RESVG_EXECUTABLE NAMES resvg.exe resvg
  HINTS "${PROJECT_ROOT}/tools" REQUIRED)
find_program(FFMPEG_EXECUTABLE NAMES ffmpeg ffmpeg.exe
  HINTS "${PROJECT_ROOT}/tools" REQUIRED)
find_program(POWERSHELL_EXECUTABLE NAMES
  pwsh powershell powershell.exe REQUIRED)

if(NOT EXISTS "${PROJECT_ROOT}/src")
    message(FATAL_ERROR "Missing '${PROJECT_ROOT}/src'."
      "Configure from the EVERDUSK project root.")
endif()
if(NOT EXISTS "${APP_ICON_SOURCE}")
    message(FATAL_ERROR "Missing icon source '${APP_ICON_SOURCE}'.")
endif()
if(NOT IS_DIRECTORY "${COMMON_DATA_ROOT}")
    message(FATAL_ERROR "Missing runtime asset directory"
      "'${COMMON_DATA_ROOT}'.")
endif()

if(BUILD_MODE STREQUAL "Default")
    set(ODIN_OPTIMIZATION "-o:minimal")
elseif(BUILD_MODE STREQUAL "Release")
    set(ODIN_OPTIMIZATION "-o:speed")
elseif(BUILD_MODE STREQUAL "Smol")
    set(ODIN_OPTIMIZATION "-o:size")
elseif(BUILD_MODE STREQUAL "Production")
    set(ODIN_OPTIMIZATION "-o:aggressive")
endif()

# Compile Odin when source inputs change. Shader source files are excluded from
# this dependency list so editing a shader does not waste time rebuilding Odin.
file(GLOB_RECURSE _all_src_files LIST_DIRECTORIES FALSE
  CONFIGURE_DEPENDS "${PROJECT_ROOT}/src/*")
set(ODIN_DEPENDENCIES)
foreach(_src_file IN LISTS _all_src_files)
    cmake_path(IS_PREFIX GRAPHICS_SOURCE_ROOT "${_src_file}"
      NORMALIZE _is_graphics_shader)
    cmake_path(IS_PREFIX COMPUTE_SOURCE_ROOT "${_src_file}"
      NORMALIZE _is_compute_shader)
    if(NOT _is_graphics_shader AND NOT _is_compute_shader)
        list(APPEND ODIN_DEPENDENCIES "${_src_file}")
    endif()
endforeach()
list(APPEND ODIN_DEPENDENCIES "${PROJECT_ROOT}/src")

set(ODIN_ARGS
    build
    "${PROJECT_ROOT}/src"
    "${ODIN_OPTIMIZATION}"
    "-out:${ODIN_OUTPUT}"
    "-error-pos-style:unix"
    "-resource:${PROJECT_ROOT}/src/everdusk.rc"
)
if(BUILD_DEBUG)
    list(APPEND ODIN_ARGS
        "-debug"
        "-pdb-name:${ODIN_PDB_OUTPUT}"
    )
    list(APPEND ODIN_OUTPUTS "${ODIN_PDB_OUTPUT}")
    list(APPEND ODIN_ARGS
		"-subsystem:console"
	)
else()
	list(APPEND ODIN_ARGS
		"-subsystem:windows"
	)
endif()
if(BUILD_VET)
    list(APPEND ODIN_ARGS "-vet" "-strict-style" "-vet-tabs")
endif()

add_custom_command(
    OUTPUT ${ODIN_OUTPUTS}
    COMMAND "${CMAKE_COMMAND}" -E make_directory "${CACHE_ROOT}"
    COMMAND "${ODIN_EXECUTABLE}" ${ODIN_ARGS}
    DEPENDS
    	${ODIN_DEPENDENCIES}
     	"${APP_ICON_ICO_OUTPUT}"
      	"${ODIN_EXECUTABLE}"
    WORKING_DIRECTORY "${PROJECT_ROOT}"
    COMMENT "Compiling Odin (${BUILD_MODE})"
    VERBATIM
)

# resvg creates the 64x64 PNG under data/Generated.
add_custom_command(
    OUTPUT "${APP_ICON_OUTPUT}"
    COMMAND "${CMAKE_COMMAND}" -E make_directory "${GENERATED_DATA_ROOT}"
    COMMAND "${RESVG_EXECUTABLE}" -w 64 -h 64
      "${APP_ICON_SOURCE}" "${APP_ICON_OUTPUT}"
    DEPENDS "${APP_ICON_SOURCE}" "${RESVG_EXECUTABLE}"
    WORKING_DIRECTORY "${PROJECT_ROOT}"
    COMMENT "Generating 64x64 application icon"
    VERBATIM
)

# Generate a multi-resolution Windows ICO from the source SVG.
add_custom_command(
    OUTPUT "${APP_ICON_ICO_OUTPUT}" "${APP_ICON_BIG_OUTPUT}"
    COMMAND "${CMAKE_COMMAND}" -E make_directory "${GENERATED_DATA_ROOT}"
    COMMAND "${RESVG_EXECUTABLE}" -w 256 -h 256
        "${APP_ICON_SOURCE}" "${APP_ICON_BIG_OUTPUT}"
    COMMAND "${FFMPEG_EXECUTABLE}" -y
    	-hide_banner -loglevel error
        -i "${APP_ICON_BIG_OUTPUT}"
        -filter_complex
        "[0:v]split=6[s256][s128][s64][s48][s32][s16];\
[s256]scale=256:256[v256];[s128]scale=128:128[v128];\
[s64]scale=64:64[v64];[s48]scale=48:48[v48];\
[s32]scale=32:32[v32];[s16]scale=16:16[v16]"
        -map "[v256]" -map "[v128]" -map "[v64]"
        -map "[v48]" -map "[v32]" -map "[v16]"
        "${APP_ICON_ICO_OUTPUT}"
    DEPENDS
        "${APP_ICON_SOURCE}"
        "${RESVG_EXECUTABLE}"
        "${FFMPEG_EXECUTABLE}"
    WORKING_DIRECTORY "${PROJECT_ROOT}"
    COMMENT "Generating multi-resolution Windows application icon"
    VERBATIM
)

set(ALL_SHADER_OUTPUTS)
set(EXPECTED_SHADER_OUTPUTS)
file(MAKE_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/shader-deps")

# Compile one SPIR-V output, then generate the JSON, MSL, and DXIL products.
function(add_everdusk_shader SOURCE_FILE STAGE OUTPUT_DIRECTORY SHADER_KEY)
    get_filename_component(_stem "${SOURCE_FILE}" NAME_WE)
    set(_spv "${OUTPUT_DIRECTORY}/${_stem}.spv")
    set(_json "${OUTPUT_DIRECTORY}/${_stem}.json")
    set(_msl "${OUTPUT_DIRECTORY}/${_stem}.msl")
    set(_dxil "${OUTPUT_DIRECTORY}/${_stem}.dxil")
    string(SHA256 _hash "${SHADER_KEY}|${SOURCE_FILE}|${STAGE}")
    string(SUBSTRING "${_hash}" 0 20 _hash)
    set(_depfile "${CMAKE_CURRENT_BINARY_DIR}/shader-deps/${_hash}.d")

    add_custom_command(
        OUTPUT "${_spv}"
        COMMAND "${CMAKE_COMMAND}" -E make_directory
          "${OUTPUT_DIRECTORY}"
        COMMAND "${CMAKE_COMMAND}" -E make_directory
          "${CMAKE_CURRENT_BINARY_DIR}/shader-deps"
        COMMAND "${SLANGC_EXECUTABLE}" "${SOURCE_FILE}"
            -profile glsl_450
            -target spirv
            -stage "${STAGE}"
            -depfile "${_depfile}"
            -o "${_spv}"
        DEPENDS "${SOURCE_FILE}" "${SLANGC_EXECUTABLE}"
        DEPFILE "${_depfile}"
        WORKING_DIRECTORY "${PROJECT_ROOT}"
        COMMENT "Compiling ${STAGE} shader: ${SOURCE_FILE}"
        VERBATIM
    )

    # Generate all cross-compiled outputs in one clean step.
    add_custom_command(
        OUTPUT "${_json}" "${_msl}" "${_dxil}"
        COMMAND "${SHADERCROSS_EXECUTABLE}" -t "${STAGE}" -e main
                "${_spv}" -o "${_json}"
        COMMAND "${POWERSHELL_EXECUTABLE}" -NoProfile -ExecutionPolicy Bypass
            -Command "Start-Sleep -Milliseconds 100"
        COMMAND "${POWERSHELL_EXECUTABLE}" -NoProfile -ExecutionPolicy Bypass
            -File "${PROJECT_ROOT}/cmake/PrettyJson.ps1" -Path "${_json}"
        COMMAND "${SHADERCROSS_EXECUTABLE}" -t "${STAGE}" -e main
                "${_spv}" -o "${_msl}"
        COMMAND "${SHADERCROSS_EXECUTABLE}" -t "${STAGE}" -e main
                "${_spv}" -o "${_dxil}"
        DEPENDS "${_spv}" "${SHADERCROSS_EXECUTABLE}"
                "${PROJECT_ROOT}/cmake/PrettyJson.ps1"
        WORKING_DIRECTORY "${PROJECT_ROOT}"
        COMMENT "Generating and formatting shader assets for ${SOURCE_FILE}"
        VERBATIM
    )

    set(ALL_SHADER_OUTPUTS ${ALL_SHADER_OUTPUTS}
        "${_spv}" "${_json}" "${_msl}" "${_dxil}"
        PARENT_SCOPE
    )
    set(EXPECTED_SHADER_OUTPUTS ${EXPECTED_SHADER_OUTPUTS}
        "${_spv}" "${_json}" "${_msl}" "${_dxil}"
        PARENT_SCOPE
    )
endfunction()

# Graphics shaders are organised as src/shaders/graphics/<name>/vertex.slang
# and fragment.slang. Directories ending in '_' are intentionally ignored.
file(GLOB _graphics_entries LIST_DIRECTORIES TRUE
  CONFIGURE_DEPENDS "${GRAPHICS_SOURCE_ROOT}/*")
foreach(_entry IN LISTS _graphics_entries)
    if(NOT IS_DIRECTORY "${_entry}")
        continue()
    endif()
    get_filename_component(_shader_name "${_entry}" NAME)
    if(_shader_name MATCHES "_$")
        message(STATUS "Skipping hidden graphics shader"
          " directory: ${_shader_name}")
        continue()
    endif()
    foreach(_stage IN ITEMS vertex fragment)
        set(_source "${_entry}/${_stage}.slang")
        if(EXISTS "${_source}")
            add_everdusk_shader("${_source}" "${_stage}"
              "${GRAPHICS_OUTPUT_ROOT}/${_shader_name}"
              "graphics-${_shader_name}")
        endif()
    endforeach()
endforeach()

# Compute shaders live directly in src/shaders/compute. A source stem ending
# in '_' is treated as a disabled/hidden shader.
file(GLOB _compute_entries LIST_DIRECTORIES FALSE
  CONFIGURE_DEPENDS "${COMPUTE_SOURCE_ROOT}/*")
foreach(_source IN LISTS _compute_entries)
    if(IS_DIRECTORY "${_source}")
        continue()
    endif()
    get_filename_component(_extension "${_source}" EXT)
    if(NOT _extension STREQUAL ".slang")
        continue()
    endif()
    get_filename_component(_stem "${_source}" NAME_WE)
    if(_stem MATCHES "_$")
        message(STATUS "Skipping hidden compute shader: ${_stem}")
        continue()
    endif()
    add_everdusk_shader("${_source}" "compute"
      "${COMPUTE_OUTPUT_ROOT}" "compute-${_stem}")
endforeach()

include("${PROJECT_ROOT}/cmake/PruneStaleShaders.cmake")
prune_generated_shader_outputs("${GRAPHICS_OUTPUT_ROOT}")
prune_generated_shader_outputs("${COMPUTE_OUTPUT_ROOT}")

add_custom_target(everdusk_build ALL DEPENDS
    ${ODIN_OUTPUTS}
    "${APP_ICON_OUTPUT}"
    "${APP_ICON_ICO_OUTPUT}"
    "${APP_ICON_BIG_OUTPUT}"
    ${ALL_SHADER_OUTPUTS}
)

# Stage the executable and runtime assets only on request (-Run).
# Assets are flattened into the stage root to preserve the runtime paths:
# Contents of data/Common, data/Windows, and data/Generated all copied.
file(GLOB_RECURSE COMMON_ASSET_FILES LIST_DIRECTORIES FALSE
  CONFIGURE_DEPENDS "${COMMON_DATA_ROOT}/*")
file(GLOB_RECURSE WINDOWS_ASSET_FILES LIST_DIRECTORIES FALSE
  CONFIGURE_DEPENDS "${WINDOWS_DATA_ROOT}/*")
set(STAGE_SOURCE_ASSETS ${COMMON_ASSET_FILES} ${WINDOWS_ASSET_FILES})
set(STAGE_DEPENDENCIES
    ${ODIN_OUTPUTS}
    "${APP_ICON_OUTPUT}"
    ${ALL_SHADER_OUTPUTS}
    ${STAGE_SOURCE_ASSETS}
)

set(STAGE_BYPRODUCTS "${STAGE_EXECUTABLE}")
if(BUILD_DEBUG)
    list(APPEND STAGE_BYPRODUCTS "${STAGE_PDB}")
endif()
foreach(_asset IN LISTS COMMON_ASSET_FILES)
    file(RELATIVE_PATH _relative "${COMMON_DATA_ROOT}" "${_asset}")
    list(APPEND STAGE_BYPRODUCTS "${STAGE_ROOT}/${_relative}")
endforeach()
foreach(_asset IN LISTS WINDOWS_ASSET_FILES)
    file(RELATIVE_PATH _relative "${WINDOWS_DATA_ROOT}" "${_asset}")
    list(APPEND STAGE_BYPRODUCTS "${STAGE_ROOT}/${_relative}")
endforeach()
foreach(_asset IN LISTS EXPECTED_SHADER_OUTPUTS)
    file(RELATIVE_PATH _relative "${GENERATED_DATA_ROOT}" "${_asset}")
    list(APPEND STAGE_BYPRODUCTS "${STAGE_ROOT}/${_relative}")
endforeach()
file(RELATIVE_PATH _icon_relative "${GENERATED_DATA_ROOT}" "${APP_ICON_OUTPUT}")
list(APPEND STAGE_BYPRODUCTS "${STAGE_ROOT}/${_icon_relative}")
list(REMOVE_DUPLICATES STAGE_BYPRODUCTS)

set(_runtime_manifest_content "")
foreach(_asset IN LISTS STAGE_SOURCE_ASSETS ALL_SHADER_OUTPUTS)
    string(APPEND _runtime_manifest_content "${_asset}\n")
endforeach()
string(APPEND _runtime_manifest_content "${APP_ICON_OUTPUT}\n${ODIN_OUTPUT}\n")
if(BUILD_DEBUG)
    string(APPEND _runtime_manifest_content "${ODIN_PDB_OUTPUT}\n")
endif()
file(GENERATE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/runtime-assets.txt"
  CONTENT "${_runtime_manifest_content}")

set(STAGE_SCRIPT_ARGS
    "-DPROJECT_ROOT=${PROJECT_ROOT}"
    "-DSTAGE_ROOT=${STAGE_ROOT}"
    "-DODIN_OUTPUT=${ODIN_OUTPUT}"
    "-DSTAGE_EXECUTABLE=${STAGE_EXECUTABLE}"
    "-DGENERATED_DATA_ROOT=${GENERATED_DATA_ROOT}"
)
if(BUILD_DEBUG)
    list(APPEND STAGE_SCRIPT_ARGS
        "-DODIN_PDB_OUTPUT=${ODIN_PDB_OUTPUT}"
        "-DSTAGE_PDB=${STAGE_PDB}"
    )
endif()

add_custom_command(
    OUTPUT "${STAGE_STAMP}"
    BYPRODUCTS ${STAGE_BYPRODUCTS}
    COMMAND "${CMAKE_COMMAND}" ${STAGE_SCRIPT_ARGS}
        -P "${PROJECT_ROOT}/cmake/StageAssets.cmake"
    DEPENDS ${STAGE_DEPENDENCIES}
      "${CMAKE_CURRENT_BINARY_DIR}/runtime-assets.txt"
      "${PROJECT_ROOT}/cmake/StageAssets.cmake"
    WORKING_DIRECTORY "${PROJECT_ROOT}"
    COMMENT "Staging EVERDUSK executable and runtime assets"
    VERBATIM
)
add_custom_target(stage DEPENDS "${STAGE_STAMP}")

message(STATUS "EVERDUSK mode: ${BUILD_MODE} (${ODIN_OPTIMIZATION})")
message(STATUS "Odin vet: ${BUILD_VET}; debug: ${BUILD_DEBUG}")
message(STATUS "Build variant: ${BUILD_VARIANT}")
message(STATUS "Odin output: ${ODIN_OUTPUT}")
message(STATUS "Generated data: ${GENERATED_DATA_ROOT}")
