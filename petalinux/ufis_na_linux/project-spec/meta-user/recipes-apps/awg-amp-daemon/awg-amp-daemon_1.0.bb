SUMMARY = "UFIS-NA AWG AMP daemon (Phase 22)"
DESCRIPTION = "Userspace daemon that loads awg_core1.elf firmware into Zynq Core 1 \
               DDR, releases Core 1 from the spin-table, waits for STATUS=READY, \
               and provides an IPC interface via shared memory. \
               Phase 22: also runs RPMsg-compatible echo test (< 100 us roundtrip)."
LICENSE = "CLOSED"

SRC_URI = "file://awg_amp_daemon.c \
           file://Makefile \
           file://awg-amp-daemon.service \
          "

S = "${WORKDIR}"

inherit systemd

SYSTEMD_PACKAGES = "${PN}"
SYSTEMD_SERVICE:${PN} = "awg-amp-daemon.service"
SYSTEMD_AUTO_ENABLE:${PN} = "enable"

do_compile() {
    oe_runmake CC="${CC}" CFLAGS="${CFLAGS}"
}

do_install() {
    install -d ${D}${bindir}
    install -m 0755 ${S}/awg-amp-daemon ${D}${bindir}/awg-amp-daemon

    install -d ${D}${systemd_system_unitdir}
    install -m 0644 ${WORKDIR}/awg-amp-daemon.service ${D}${systemd_system_unitdir}/awg-amp-daemon.service
}

FILES:${PN} = "${bindir}/awg-amp-daemon \
               ${systemd_system_unitdir}/awg-amp-daemon.service"

RDEPENDS:${PN} = "awg-core1-firmware"
