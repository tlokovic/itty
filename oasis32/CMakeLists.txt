cmake_minimum_required(VERSION 3.20)

# Path to the Oasis32 SDK repository (defaults to sibling ../../Oasis32)
set(OASIS32_DIR "${CMAKE_CURRENT_LIST_DIR}/../../Oasis32" CACHE PATH
    "Path to the Oasis32 repository")
get_filename_component(OASIS32_DIR "${OASIS32_DIR}" ABSOLUTE)

if (NOT EXISTS "${OASIS32_DIR}/cmake/oasis32.cmake")
    message(FATAL_ERROR
        "Oasis32 SDK not found at '${OASIS32_DIR}'. "
        "Pass -DOASIS32_DIR=/path/to/Oasis32.")
endif()

# Default to Oasis32's bare-metal RISC-V toolchain unless overridden on CLI/kit.
if (NOT DEFINED CMAKE_TOOLCHAIN_FILE)
    set(CMAKE_TOOLCHAIN_FILE "${OASIS32_DIR}/cmake/riscv32_toolchain.cmake")
endif()

project(itty_oasis32 LANGUAGES C ASM)

# Oasis32 shared ABI target & bare-metal build helpers
include("${OASIS32_DIR}/cmake/oasis32.cmake")

# Pull in Oasis32 public user-space libraries on demand (without building BIOS/disks)
add_subdirectory("${OASIS32_DIR}/lib" oasis32_lib EXCLUDE_FROM_ALL)

oasis32_add_dos_executable(ittyc
    ittyc/ittyc.S
)

oasis32_add_dos_executable(ittytest
    ittytest/ittytest.S
)
