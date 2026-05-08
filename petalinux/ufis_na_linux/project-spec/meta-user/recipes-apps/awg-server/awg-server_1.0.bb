SUMMARY = "UFIS-NA AWG binary TCP server (Phase 24)"
DESCRIPTION = "Phase 24 TCP waveform server with binary framing, double-buffer \
               management, LZ4 upload compression (Enhancement I), and SD card \
               preload slots.  Replaces the Phase 23 text-protocol awg-amp-daemon \
               with a production-ready binary protocol on port 33285."
LICENSE = "CLOSED"

SRC_URI = "file://awg_server.c \
           file://Makefile \
           file://awg-server.service \
          "

S = "${WORKDIR}"

# lz4 not available in this PetaLinux scarthgap config — build without compression
# UPLOAD_LZ4 command returns CMD_ERROR when HAVE_LZ4 is not defined (graceful fallback)

inherit systemd

SYSTEMD_PACKAGES = "${PN}"
SYSTEMD_SERVICE:${PN} = "awg-server.service"
SYSTEMD_AUTO_ENABLE:${PN} = "enable"

do_compile() {
    oe_runmake CC="${CC}" CFLAGS="${CFLAGS}" LDFLAGS="${LDFLAGS}"
}

do_install() {
    install -d ${D}${bindir}
    install -m 0755 ${S}/awg-server ${D}${bindir}/awg-server

    install -d ${D}${systemd_system_unitdir}
    install -m 0644 ${WORKDIR}/awg-server.service \
                    ${D}${systemd_system_unitdir}/awg-server.service
}

FILES:${PN} = "${bindir}/awg-server \
               ${systemd_system_unitdir}/awg-server.service"

RDEPENDS:${PN} = "awg-core1-firmware"
