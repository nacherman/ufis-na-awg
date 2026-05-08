SUMMARY = "DAC init tool using spidev"
DESCRIPTION = "Initializes DACs over SPI using configuration scripts at boot"
LICENSE = "CLOSED"

SRC_URI = " \
    file://dac-init.c \
    file://dac-init.service \
    file://dac.conf \
    file://dac_a.hex \
    file://dac_b.hex \
"

S = "${WORKDIR}"

inherit systemd
SYSTEMD_SERVICE:${PN} = "dac-init.service"
SYSTEMD_AUTO_ENABLE:${PN} = "enable"

do_compile() {
    ${CC} ${CFLAGS} ${LDFLAGS} dac-init.c -o dac-init
}

do_install() {
    install -d ${D}${bindir}
    install -m 0755 dac-init ${D}${bindir}/dac-init

    install -d ${D}${systemd_system_unitdir}
    install -m 0644 ${WORKDIR}/dac-init.service ${D}${systemd_system_unitdir}/dac-init.service

    install -d ${D}/etc/dac
    install -m 0644 ${WORKDIR}/dac.conf ${D}/etc/dac/dac.conf
    install -m 0644 ${WORKDIR}/dac_a.hex ${D}/etc/dac/dac_a.hex
    install -m 0644 ${WORKDIR}/dac_b.hex ${D}/etc/dac/dac_b.hex
}

FILES:${PN} += "${systemd_system_unitdir}/dac-init.service /etc/dac/dac.conf /etc/dac/dac_a.hex /etc/dac/dac_b.hex"
RDEPENDS:${PN} += "bash"
