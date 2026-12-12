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

# Pure RAM-testable Itty core library (zero BIOS/DOS/OAFS dependencies)
add_library(itty_core STATIC
    core/src/itty_gc.S
    core/src/itty_map.S
    core/src/itty_arith.S
    core/src/itty_lex.S
    core/src/itty_comp_tbl.S
    core/src/itty_parse.S
    core/src/itty_compile.S
    core/src/itty_vm.S
    core/src/itty_stdlib.S
    core/src/itty_err.S
)
target_include_directories(itty_core PUBLIC
    "${CMAKE_CURRENT_SOURCE_DIR}/core/include"
)
target_link_libraries(itty_core PUBLIC
    oasis32_path
    oasis32_strings
)
target_compile_options(itty_core PRIVATE
    -march=rv32imac_zifencei
    -mabi=ilp32
    -g
)

# Pre-linked OAEX runtime stub embedded into `ittyc` via .incbin
oasis32_add_dos_executable(itty_vm_stub
    vm_stub/itty_vm_stub.S
)
target_link_libraries(itty_vm_stub-oasis32-exe PRIVATE
    itty_core
)

# Standalone DOS compiler executable (`ittyc.oasis32-exe`)
set_source_files_properties(ittyc/ittyc.S PROPERTIES
    COMPILE_OPTIONS "-Wa,-I${CMAKE_CURRENT_BINARY_DIR}"
)
oasis32_add_dos_executable(ittyc
    ittyc/ittyc.S
)
add_dependencies(ittyc-oasis32-exe itty_vm_stub-oasis32-exe)
target_link_libraries(ittyc-oasis32-exe PRIVATE
    itty_core
    oasis32_oafs
)

oasis32_add_dos_executable(ittytest
    ittytest/ittytest.S
    ittytest/test_sink_dos.S
    ittytest/itty_arith_test.S
    ittytest/itty_gc_test.S
    ittytest/itty_lex_test.S
    ittytest/itty_compile_test.S
    ittytest/itty_vm_test.S
    ittytest/itty_conformance.S
)
target_link_libraries(ittytest-oasis32-exe PRIVATE
    itty_core
    oasis32_test_harness
    oasis32_oafs
)
