SUMMARY = "UFIS-NA AWG Core 1 bare-metal firmware (Phase 22)"
DESCRIPTION = "Bare-metal firmware for Zynq Cortex-A9 Core 1. \
               Loaded into DDR at 0x10000000 by awg-amp-daemon. \
               Implements IPC shared-memory protocol and RPMsg echo test."
LICENSE = "CLOSED"

# Pre-built ELF — built from firmware/core1/ using Vitis arm-none-eabi-gcc
SRC_URI = "file://awg_core1.elf"

S = "${WORKDIR}"

# No configure or compile steps — install the pre-built ELF
do_configure[noexec] = "1"
do_compile[noexec] = "1"

do_install() {
    install -d ${D}${nonarch_base_libdir}/firmware
    install -m 0644 ${WORKDIR}/awg_core1.elf ${D}${nonarch_base_libdir}/firmware/awg_core1.elf
}

FILES:${PN} = "${nonarch_base_libdir}/firmware/awg_core1.elf"

# Required by awg-amp-daemon at runtime
RDEPENDS:${PN} = ""
