if(NOT DEFINED PROJECT_ROOT OR NOT DEFINED STAGE_ROOT
    OR NOT DEFINED ODIN_OUTPUT OR NOT DEFINED STAGE_EXECUTABLE
    OR NOT DEFINED GENERATED_DATA_ROOT)
    message(FATAL_ERROR
        "StageAssets.cmake requires PROJECT_ROOT, STAGE_ROOT, ODIN_OUTPUT, "
        "STAGE_EXECUTABLE, and GENERATED_DATA_ROOT")
endif()

if(NOT EXISTS "${ODIN_OUTPUT}")
    message(FATAL_ERROR "Odin executable does not exist: ${ODIN_OUTPUT}")
endif()
if(NOT IS_DIRECTORY "${PROJECT_ROOT}/data/Common")
    message(FATAL_ERROR
        "Missing runtime data directory: ${PROJECT_ROOT}/data/Common")
endif()
if(NOT IS_DIRECTORY "${GENERATED_DATA_ROOT}")
    message(FATAL_ERROR
        "Generated data directory does not exist: ${GENERATED_DATA_ROOT}")
endif()

# Validate debug symbols before deleting the existing stage directory.
if(DEFINED ODIN_PDB_OUTPUT)
    if(NOT DEFINED STAGE_PDB)
        message(FATAL_ERROR "STAGE_PDB is required when staging a PDB")
    endif()
    if(NOT EXISTS "${ODIN_PDB_OUTPUT}")
        message(FATAL_ERROR "Odin PDB does not exist: ${ODIN_PDB_OUTPUT}")
    endif()
endif()

file(REMOVE_RECURSE "${STAGE_ROOT}")
file(MAKE_DIRECTORY "${STAGE_ROOT}")

# Preserve the intended executable name.
file(COPY_FILE "${ODIN_OUTPUT}" "${STAGE_EXECUTABLE}")

# Stage PDB files only for debug builds.
if(DEFINED ODIN_PDB_OUTPUT)
    file(COPY_FILE "${ODIN_PDB_OUTPUT}" "${STAGE_PDB}")
endif()

execute_process(
    COMMAND "${CMAKE_COMMAND}" -E copy_directory
        "${PROJECT_ROOT}/data/Common" "${STAGE_ROOT}"
    RESULT_VARIABLE _common_result
)
if(NOT _common_result EQUAL 0)
    message(FATAL_ERROR
        "Failed to stage data/Common (exit ${_common_result})")
endif()

if(IS_DIRECTORY "${PROJECT_ROOT}/data/Windows")
    execute_process(
        COMMAND "${CMAKE_COMMAND}" -E copy_directory
            "${PROJECT_ROOT}/data/Windows" "${STAGE_ROOT}"
        RESULT_VARIABLE _windows_result
    )
    if(NOT _windows_result EQUAL 0)
        message(FATAL_ERROR
            "Failed to stage data/Windows (exit ${_windows_result})")
    endif()
endif()

# Copy generated outputs last so they retain the same runtime paths and take
# precedence over any same-named files from Common or Windows.
execute_process(
    COMMAND "${CMAKE_COMMAND}" -E copy_directory
        "${GENERATED_DATA_ROOT}" "${STAGE_ROOT}"
    RESULT_VARIABLE _generated_result
)
if(NOT _generated_result EQUAL 0)
    message(FATAL_ERROR
        "Failed to stage data/Generated (exit ${_generated_result})")
endif()

file(WRITE "${STAGE_ROOT}/.stage-stamp" "staged\n")
