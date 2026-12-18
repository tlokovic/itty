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

if (NOT Python3_EXECUTABLE)
    find_package(Python3 COMPONENTS Interpreter REQUIRED)
endif()

# Itty PIC `.imod` native module build helper
include("${CMAKE_CURRENT_LIST_DIR}/cmake/imod.cmake")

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
    core/src/itty_imod.S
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

# PIC `.imod` native extension modules installed under `/lib/itty/`
itty_add_imod(time
    SOURCES bindings/itty_mod_time.S
)
itty_add_imod(file
    SOURCES bindings/itty_mod_file.S
    LIBS    oasis32_oafs oasis32_path oasis32_strings
)
itty_add_imod(dos
    SOURCES bindings/itty_mod_dos.S
)
itty_add_imod(video
    SOURCES bindings/itty_mod_video.S
)
itty_add_imod(input
    SOURCES bindings/itty_mod_input.S
)
itty_add_imod(misc
    SOURCES bindings/itty_mod_misc.S
)
itty_add_imod(draw
    SOURCES bindings/itty_mod_draw.S
    LIBS    oasis32_draw
)
itty_add_imod(rand
    SOURCES bindings/itty_mod_rand.S
    LIBS    oasis32_rand
)

set(ITTY_IMOD_TARGETS
    time-imod
    file-imod
    dos-imod
    video-imod
    input-imod
    misc-imod
    draw-imod
    rand-imod
)

# Pre-linked OAEX runtime stub installed at `/lib/itty/vm_stub.bin`
oasis32_add_dos_executable(itty_vm_stub
    vm_stub/itty_vm_stub.S
)
target_link_libraries(itty_vm_stub-oasis32-exe PRIVATE
    itty_core
    oasis32_oafs
)

# Standalone DOS compiler executable (`ittyc.oasis32-exe`)
oasis32_add_dos_executable(ittyc
    ittyc/ittyc.S
)
target_link_libraries(ittyc-oasis32-exe PRIVATE
    itty_core
    oasis32_oafs
)

# Test PIC `.imod` fixture embedded into `ittytest`
itty_add_imod(test_imod
    SOURCES ittytest/test_imod.S
)

set_source_files_properties(ittytest/itty_imod_test.S PROPERTIES
    COMPILE_OPTIONS "-Wa,-I${CMAKE_CURRENT_BINARY_DIR}"
    OBJECT_DEPENDS  "${CMAKE_CURRENT_BINARY_DIR}/test_imod.imod"
)

oasis32_add_dos_executable(ittytest
    ittytest/ittytest.S
    ittytest/test_sink_dos.S
    ittytest/itty_arith_test.S
    ittytest/itty_gc_test.S
    ittytest/itty_lex_test.S
    ittytest/itty_compile_test.S
    ittytest/itty_vm_test.S
    ittytest/itty_imod_test.S
    ittytest/itty_conformance.S
)
add_dependencies(ittytest-oasis32-exe test_imod-imod)
target_link_libraries(ittytest-oasis32-exe PRIVATE
    itty_core
    oasis32_test_harness
    oasis32_oafs
    oasis32_glob
)

# -----------------------------------------------------------------------------
# Self-extracting DOS installer (`itty_installer-oasis32-exe`)
# -----------------------------------------------------------------------------
set(OASIS32_UNPACK_EXE
    "${OASIS32_DIR}/build/disks/dos/install/unpack/unpack.oasis32-exe"
    CACHE FILEPATH
    "Path to Oasis32 unpack.oasis32-exe for self-extracting installer"
)

if (NOT Python3_EXECUTABLE)
    find_package(Python3 COMPONENTS Interpreter REQUIRED)
endif()

file(GLOB ITTY_PORTABLE_HELPFILES CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_LIST_DIR}/../helpfiles/*.txt"
)
file(GLOB ITTY_OASIS32_HELPFILES CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_LIST_DIR}/helpfiles/*.txt"
)
file(GLOB ITTY_PORTABLE_TESTS CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_LIST_DIR}/../ittytests/*.ittytest"
)
file(GLOB ITTY_OASIS32_TESTS CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_LIST_DIR}/ittytests/*.ittytest"
)

set(_itty_stage_dir "${CMAKE_CURRENT_BINARY_DIR}/itty_installer_stage")
set(_itty_pack_out  "${CMAKE_CURRENT_BINARY_DIR}/itty_install_files.oasis32-pack")
set(_itty_sfx_out   "${CMAKE_CURRENT_BINARY_DIR}/itty_installer.oasis32-exe")
set(_itty_stage_py  "${CMAKE_CURRENT_BINARY_DIR}/stage_itty_installer.py")

file(WRITE "${_itty_stage_py}"
"import os, shutil, sys\n"
"stage, ittyc_exe, vm_stub_exe, ittytest_exe, build_dir, tests_dir_a, tests_dir_b, help_dir_a, help_dir_b = sys.argv[1:10]\n"
"imods = sys.argv[10:]\n"
"if os.path.exists(stage):\n"
"    shutil.rmtree(stage)\n"
"for sub in ('bin', 'lib/itty', 'lib/itty/tests', 'lib/helpfiles'):\n"
"    os.makedirs(os.path.join(stage, sub), exist_ok=True)\n"
"def copy_lf(src, dst):\n"
"    with open(src, 'rb') as f:\n"
"        data = f.read().replace(b'\\r\\n', b'\\n')\n"
"    with open(dst, 'wb') as f:\n"
"        f.write(data)\n"
"shutil.copyfile(ittyc_exe, os.path.join(stage, 'bin', 'ittyc'))\n"
"shutil.copyfile(vm_stub_exe, os.path.join(stage, 'lib', 'itty', 'vm_stub.bin'))\n"
"for m in imods:\n"
"    shutil.copyfile(os.path.join(build_dir, m), os.path.join(stage, 'lib', 'itty', m))\n"
"shutil.copyfile(ittytest_exe, os.path.join(stage, 'lib', 'itty', 'ittytest'))\n"
"for tdir in (tests_dir_a, tests_dir_b):\n"
"    if os.path.isdir(tdir):\n"
"        for name in sorted(os.listdir(tdir)):\n"
"            if name.endswith('.ittytest'):\n"
"                copy_lf(os.path.join(tdir, name), os.path.join(stage, 'lib', 'itty', 'tests', name))\n"
"for hdir in (help_dir_a, help_dir_b):\n"
"    for name in sorted(os.listdir(hdir)):\n"
"        if name.endswith('.txt'):\n"
"            copy_lf(os.path.join(hdir, name), os.path.join(stage, 'lib', 'helpfiles', name))\n"
)

add_custom_command(
    OUTPUT "${_itty_pack_out}" "${_itty_sfx_out}"
    COMMAND ${Python3_EXECUTABLE} "${_itty_stage_py}"
        "${_itty_stage_dir}"
        "$<TARGET_FILE_DIR:ittyc-oasis32-exe>/ittyc.oasis32-exe"
        "$<TARGET_FILE_DIR:itty_vm_stub-oasis32-exe>/itty_vm_stub.oasis32-exe"
        "$<TARGET_FILE_DIR:ittytest-oasis32-exe>/ittytest.oasis32-exe"
        "${CMAKE_CURRENT_BINARY_DIR}"
        "${CMAKE_CURRENT_LIST_DIR}/../ittytests"
        "${CMAKE_CURRENT_LIST_DIR}/ittytests"
        "${CMAKE_CURRENT_LIST_DIR}/../helpfiles"
        "${CMAKE_CURRENT_LIST_DIR}/helpfiles"
        time.imod file.imod dos.imod video.imod input.imod misc.imod draw.imod rand.imod
    COMMAND ${Python3_EXECUTABLE} "${OASIS32_DIR}/tools/oasis32_pack.py"
        -r "${_itty_stage_dir}" "${_itty_pack_out}"
    COMMAND ${Python3_EXECUTABLE} -c
        "import sys; open(sys.argv[3],'wb').write(open(sys.argv[1],'rb').read()+open(sys.argv[2],'rb').read())"
        "${OASIS32_UNPACK_EXE}" "${_itty_pack_out}" "${_itty_sfx_out}"
    DEPENDS
        ittyc-oasis32-exe
        itty_vm_stub-oasis32-exe
        ittytest-oasis32-exe
        ${ITTY_IMOD_TARGETS}
        "${_itty_stage_py}"
        "${OASIS32_UNPACK_EXE}"
        "${OASIS32_DIR}/tools/oasis32_pack.py"
        "${OASIS32_DIR}/tools/pack_core.py"
        ${ITTY_PORTABLE_TESTS}
        ${ITTY_OASIS32_TESTS}
        ${ITTY_PORTABLE_HELPFILES}
        ${ITTY_OASIS32_HELPFILES}
    COMMENT "Packing itty_install_files.oasis32-pack and building self-extracting itty_installer.oasis32-exe"
    VERBATIM
)

add_custom_target(itty_installer-oasis32-exe ALL
    DEPENDS "${_itty_sfx_out}"
)

add_custom_target(send_itty_installer-oasis32-exe
    DEPENDS itty_installer-oasis32-exe
    COMMAND ${Python3_EXECUTABLE} "${OASIS32_DIR}/tools/oaxf_send.py" "${_itty_sfx_out}"
    COMMENT "Sending itty_installer.oasis32-exe to Oasis32 over serial"
    USES_TERMINAL
    VERBATIM
)
