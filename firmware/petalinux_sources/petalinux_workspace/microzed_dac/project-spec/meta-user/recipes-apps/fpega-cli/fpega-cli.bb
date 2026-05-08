SUMMARY = "FPèGA control CLI (UIO + spidev)"
DESCRIPTION = "Userspace tool to control PL registers via UIO and program MAX5898 DACs via spidev"
LICENSE = "CLOSED"

SRC_URI = "file://fpega-cli.c"

S = "${WORKDIR}"

do_compile() {
    ${CC} ${CFLAGS} ${LDFLAGS} fpega-cli.c -o fpega-cli
}

do_install() {
    install -d ${D}${bindir}
    install -m 0755 fpega-cli ${D}${bindir}/fpega-cli
}

FILES:${PN} += "${bindir}/fpega-cli"
RDEPENDS:${PN} += "bash"