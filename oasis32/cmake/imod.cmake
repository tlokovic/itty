# =============================================================================
# Itty PIC `.imod` Native Extension Module Build Helper (`imod.cmake`)
# =============================================================================
# Usage:
#   itty_add_imod(<name>
#       SOURCES <src1.S> [<src2.S> ...]
#       [LIBS <static_lib1> ...]
#   )
#
# Produces:
#   - Target `<name>-imod` (links `<name>_imod.elf` at base 0 with `-mno-relax
#     -Wl,--no-relax`, flattens to `${CMAKE_CURRENT_BINARY_DIR}/<name>.imod`,
#     and verifies zero .bss / zero relocations / valid "IMOD" header).
# =============================================================================

set(ITTY_IMOD_LD_TEMPLATE "${CMAKE_CURRENT_LIST_DIR}/imod.ld.S")
set(ITTY_IMOD_VERIFY_PY   "${CMAKE_CURRENT_LIST_DIR}/verify_imod.py")

function(itty_add_imod NAME)
    cmake_parse_arguments(IMOD "" "" "SOURCES;LIBS" ${ARGN})
    if (NOT IMOD_SOURCES)
        message(FATAL_ERROR "itty_add_imod(${NAME}): SOURCES is required")
    endif()

    set(_elf_target "${NAME}-imod")
    set(_ld_out     "${CMAKE_CURRENT_BINARY_DIR}/${NAME}_imod.ld")
    set(_imod_out   "${CMAKE_CURRENT_BINARY_DIR}/${NAME}.imod")
    set(_map_out    "${CMAKE_CURRENT_BINARY_DIR}/${NAME}_imod.map")
    set(_dis_out    "${CMAKE_CURRENT_BINARY_DIR}/${NAME}_imod.dis")

    add_custom_command(
        OUTPUT "${_ld_out}"
        COMMAND "${CMAKE_C_COMPILER}" -E -P -x c
            -I"${CMAKE_CURRENT_SOURCE_DIR}/core/include"
            -I"${OASIS32_DIR}/include"
            "${ITTY_IMOD_LD_TEMPLATE}"
            -o "${_ld_out}"
        DEPENDS "${ITTY_IMOD_LD_TEMPLATE}"
        COMMENT "Preprocessing ${_ld_out}"
        VERBATIM
    )

    add_executable("${_elf_target}"
        ${IMOD_SOURCES}
        "${_ld_out}"
    )

    set_target_properties("${_elf_target}" PROPERTIES
        OUTPUT_NAME "${NAME}_imod"
        SUFFIX ".elf"
        LINK_DEPENDS "${_ld_out}"
    )

    target_include_directories("${_elf_target}" PRIVATE
        "${CMAKE_CURRENT_SOURCE_DIR}/core/include"
    )

    target_compile_options("${_elf_target}" PRIVATE
        -march=rv32imac_zifencei
        -mabi=ilp32
        -mno-relax
        -g
    )

    target_link_libraries("${_elf_target}" PRIVATE
        oasis32_abi
        oasis32_dos_abi
        ${IMOD_LIBS}
    )

    target_link_options("${_elf_target}" PRIVATE
        -march=rv32imac_zifencei
        -mabi=ilp32
        -nostdlib
        -nostartfiles
        -nodefaultlibs
        -Wl,--build-id=none
        -Wl,--gc-sections
        -Wl,--no-relax
        "-Wl,-T,${_ld_out}"
        "-Wl,-Map,${_map_out}"
    )

    add_custom_command(
        TARGET "${_elf_target}" POST_BUILD
        COMMAND "${CMAKE_OBJCOPY}" -Obinary
            "$<TARGET_FILE:${_elf_target}>"
            "${_imod_out}"
        COMMAND "${CMAKE_OBJDUMP}" -d -S
            "$<TARGET_FILE:${_elf_target}>"
            > "${_dis_out}"
        COMMAND "${Python3_EXECUTABLE}" "${ITTY_IMOD_VERIFY_PY}"
            "$<TARGET_FILE:${_elf_target}>"
            "${_imod_out}"
        BYPRODUCTS "${_imod_out}" "${_dis_out}" "${_map_out}"
        COMMENT "Flattening and verifying ${NAME}.imod"
        VERBATIM
    )
endfunction()
