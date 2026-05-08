SUMMARY = "Custom branding and utilities for UFIS-NA Linux image"
SECTION = "PETALINUX/apps"
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/MIT;md5=0835ade698e0bcf8506ecda2f7b4f302"

SRC_URI = "file://ufis_status.sh \
           file://ufis_net_init.sh \
           file://ufis-net-init.service \
           file://10-end0.network \
           file://90-ufis-disable.preset \
          "

S = "${WORKDIR}"

inherit systemd

SYSTEMD_PACKAGES = "${PN}"
# ufis-net-init MUST stay disabled: it races with systemd-networkd's management of
# end0 (ip addr flush briefly removes the IP). systemd-networkd alone handles
# 192.168.2.50/24 via /etc/systemd/network/10-end0.network.
SYSTEMD_SERVICE:${PN} = "ufis-net-init.service"
SYSTEMD_AUTO_ENABLE:${PN} = "disable"

# sudo-lib owns /etc/sudoers.d/ — write our drop-in at first boot to avoid
# RPM directory-ownership conflict at rootfs assembly time.
RDEPENDS:${PN} += "sudo"

pkg_postinst_ontarget:${PN}() {
#!/bin/sh
# Lab system: AI-agent access — no sudo password required.
mkdir -p /etc/sudoers.d
printf 'Defaults !requiretty\npetalinux ALL=(ALL) NOPASSWD: ALL\n' \
    > /etc/sudoers.d/ufis-nopasswd
chmod 0440 /etc/sudoers.d/ufis-nopasswd

# AI-agent SSH key — allows passwordless SSH from the dev machine.
# Key: ufis_na_debug (ED25519) — ~/.ssh/id_ed25519 on the build host.
PUBKEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJogYYziTQkGZ3BzgfdBOkm0sRez/0XCBfIfo0H6Pfm1 ufis_na_debug"
for HOMEDIR in /home/petalinux /root; do
    mkdir -p "${HOMEDIR}/.ssh"
    chmod 700 "${HOMEDIR}/.ssh"
    if ! grep -qF "ufis_na_debug" "${HOMEDIR}/.ssh/authorized_keys" 2>/dev/null; then
        echo "${PUBKEY}" >> "${HOMEDIR}/.ssh/authorized_keys"
    fi
    chmod 600 "${HOMEDIR}/.ssh/authorized_keys"
done
}

do_install() {
    install -d ${D}${bindir}
    install -m 0755 ${WORKDIR}/ufis_status.sh ${D}${bindir}/ufis_status
    # Manual rescue tool only — systemd-networkd owns end0 via 10-end0.network.
    # Running ufis_net_init while networkd manages the interface would race and
    # briefly drop the IP (observed ARP failure during Phase 24 bring-up).
    install -m 0755 ${WORKDIR}/ufis_net_init.sh ${D}${bindir}/ufis_net_init

    # Service file — present on disk as rescue tool but DISABLED via preset below.
    install -d ${D}${systemd_unitdir}/system
    install -m 0644 ${WORKDIR}/ufis-net-init.service \
                    ${D}${systemd_unitdir}/system/ufis-net-init.service

    # Static network config — systemd-networkd matches end0 and holds 192.168.2.50/24
    install -d ${D}${sysconfdir}/systemd/network
    install -m 0644 ${WORKDIR}/10-end0.network ${D}${sysconfdir}/systemd/network/10-end0.network

    # Systemd preset: disable ufis-net-init (conflicts with networkd) and other broken services.
    # IMPORTANT: file must be named 90-*.preset (< 98) so it takes priority over
    # auto-generated 98-nisl-achermann-branding.preset from the systemd bbclass.
    install -d ${D}${systemd_unitdir}/system-preset
    install -m 0644 ${WORKDIR}/90-ufis-disable.preset \
                    ${D}${systemd_unitdir}/system-preset/90-ufis-disable.preset
}

FILES:${PN} += "${sysconfdir}/systemd/network/10-end0.network \
                ${systemd_unitdir}/system/ufis-net-init.service \
                ${systemd_unitdir}/system-preset/90-ufis-disable.preset"
