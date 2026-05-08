# UFIS_NA AWG — SD card image

Author: Nils_Achermann

This folder is the complete bootable SD-card payload for the UFIS_NA AWG.
The PL bitstream baked into `BOOT.BIN` and the standalone bitstream files
at the SD-card root are both **FL032 (`fl032_pipeline_clean_2026-04-29`)** —
the final build at the time of release.

Copy the six top-level files (`BOOT.BIN`, `boot.scr`, `uEnv.txt`,
`image.ub`, `ufis_na_awg.bit`, `ufis_na_awg.bin`) onto a FAT32-formatted
micro-SD card and the board will boot straight to the AWG server.
Everything in `extras/` is optional source material for rebuilding pieces
of the image.

---

## 1. What goes on the SD card

The MicroZed boots from a **single FAT32 partition** labelled `BOOT`.
Mount the card and copy these files to its root:

| File              | Size    | md5 (head) | Role                                        |
|-------------------|---------|-----------:|---------------------------------------------|
| `BOOT.BIN`        | 3.2 MB  | `8c081a8c` | Zynq boot image: FSBL + FL032 bitstream + u-boot |
| `boot.scr`        | 3.8 KB  | `26d3b328` | u-boot script header                        |
| `uEnv.txt`        | 245 B   |            | u-boot env: bootargs + uenvcmd (PL load + image.ub boot) |
| `image.ub`        | 118 MB  | `a9ee73fb` | FIT image: kernel + dtb + rootfs            |
| `ufis_na_awg.bit` | 2.0 MB  | `e09721ba` | FL032 bitstream in `.bit` format (used by u-boot via uEnv.txt) |
| `ufis_na_awg.bin` | 2.0 MB  | `57bf508e` | FL032 bitstream in `.bin` format (used by `awg-server` runtime overlay) |

Total ~124 MB. A 256 MB or larger card is fine; 4 GB+ is recommended for
preload-slot waveforms.

---

## 2. Boot sequence (with the actual u-boot path)

```
power-on
  -> BootROM reads BOOT.BIN
  -> Stage 1: FSBL (zynq_fsbl.elf)
       -> programs FL032 bitstream into the PL  (baked into BOOT.BIN)
  -> Stage 2: u-boot.elf
       -> reads uEnv.txt
       -> uenvcmd:
            fatload mmc 0 0x08000000 ufis_na_awg.bit
            fpga loadb 0 0x08000000 ${filesize}    [reprograms PL with FL032 from SD]
            fatload mmc 0 0x13010000 image.ub
            bootm 0x13010000
  -> Linux boots (kernel + device tree + rootfs from image.ub)
  -> systemd starts awg-server
       -> awg-server reads ufis_na_awg.bin from /run/media/BOOT-mmcblk0p1/
          and reprograms the PL via /sys/class/fpga_manager (final overlay)
       -> awg-server loads /lib/firmware/awg_core1.elf into Core 1
          via remoteproc
       -> TCP server listens on port 33285
```

The bitstream is therefore programmed up to three times during boot:

1. By the FSBL from the copy embedded in `BOOT.BIN`.
2. By u-boot from the standalone `ufis_na_awg.bit` on the FAT partition.
3. By `awg-server` after Linux is up, from `ufis_na_awg.bin` on the same partition.

In the released image all three are the **same** FL032 build, so any one
of them coming up is sufficient. You can choose any subset depending on
your development needs:

- Replace only `ufis_na_awg.bin` if you want the change to take effect
  after Linux is fully up (smallest downtime).
- Replace only `ufis_na_awg.bit` (and adjust nothing else) if you want
  u-boot to load it before Linux starts.
- Rebuild `BOOT.BIN` (see section 4) only when you want the FSBL itself
  to bring up the new bitstream from the very first cycle.

---

## 3. Preparing the SD card

```bash
# Identify the SD device (e.g. /dev/sdX). Triple-check; this WILL erase the device.
sudo fdisk -l

# Wipe and create a single FAT32 partition labelled BOOT
sudo wipefs -a /dev/sdX
sudo parted -s /dev/sdX mklabel msdos
sudo parted -s /dev/sdX mkpart primary fat32 1MiB 100%
sudo parted -s /dev/sdX set 1 boot on
sudo mkfs.vfat -F 32 -n BOOT /dev/sdX1

# Mount and copy the six SD-root files
sudo mkdir -p /mnt/awg-sd
sudo mount /dev/sdX1 /mnt/awg-sd
sudo cp BOOT.BIN boot.scr uEnv.txt image.ub ufis_na_awg.bit ufis_na_awg.bin /mnt/awg-sd/
sync
sudo umount /mnt/awg-sd
```

Insert into the MicroZed, set boot mode to SD (JP1/JP2/JP3 = 1/0/0 on the
SOM), power on. First boot takes ~25 s.

---

## 4. The `extras/` folder

These are not strictly needed at runtime; they are the build inputs and
intermediate artefacts useful for rebuilding `BOOT.BIN`, replacing the
device tree, swapping kernels, or updating Core 1 firmware:

| File                       | Purpose                                                      |
|----------------------------|--------------------------------------------------------------|
| `ufis_na_awg_FL032.bit`    | FL032 bitstream (same content as the SD-root `ufis_na_awg.bit`); kept under a versioned filename so multiple builds can sit side by side. |
| `system.dtb`               | Compiled device tree (already inside `BOOT.BIN` at 0x100000 and `image.ub`). |
| `zynq_fsbl.elf`            | First-stage boot loader. Input to bootgen.                   |
| `u-boot.elf`               | u-boot ELF. Input to bootgen; relink if you change boot args / env. |
| `uImage`, `zImage`         | Standalone Linux kernel images (already inside `image.ub`).  |
| `bootgen_FL032.bif`        | Xilinx bootgen recipe used to produce this `BOOT.BIN`. Uses relative paths. |
| `awg_core1.elf`            | Bare-metal Core 1 firmware. Lives at `/lib/firmware/` in the rootfs (and is therefore inside `image.ub`); ship a fresh copy here if you want to overlay it via `scp` for development. |

### Rebuilding `BOOT.BIN`

`bootgen_FL032.bif` is the recipe used to produce the shipped `BOOT.BIN`:

```
the_ROM_image:
{
    [bootloader] zynq_fsbl.elf
    ufis_na_awg.bit
    u-boot.elf
    [load=0x100000] system.dtb
}
```

To rebuild after a Vivado bitstream change:

```bash
cd sd_card/extras
cp /path/to/new/ufis_na_top.bit ufis_na_awg.bit
/home/user/2025.2/Vivado/bin/bootgen \
    -arch zynq -image bootgen_FL032.bif -w on -o ../BOOT.BIN
```

### Replacing only the runtime bitstream (no reboot needed for the .bin path)

```bash
scp ufis_na_awg.bin petalinux@192.168.2.50:/run/media/BOOT-mmcblk0p1/
ssh petalinux@192.168.2.50 'sudo systemctl restart awg-server'
```

### Replacing only Core 1 firmware

```bash
scp extras/awg_core1.elf petalinux@192.168.2.50:/lib/firmware/
ssh petalinux@192.168.2.50 'sudo systemctl restart awg-server'
```

---

## 5. Rebuilding `image.ub` from source

If `image.ub` is missing or you change a kernel or rootfs recipe,
regenerate it with PetaLinux:

```bash
cd petalinux/ufis_na_linux
petalinux-build                          # 30..90 minutes on a fresh checkout
cp images/linux/image.ub ../../sd_card/  # back into this folder
```

The PetaLinux project files (`project-spec/`) are committed at
`petalinux/ufis_na_linux/project-spec/`. The Yocto fetch state
(`components/yocto/` ~ 180 MB) is regenerated by `petalinux-build` and is
intentionally not committed.

---

## 6. Build identity

| Component             | Build                                       | md5 (head)   |
|-----------------------|---------------------------------------------|--------------|
| Bitstream baked in    | FL032 / `fl032_pipeline_clean_2026-04-29`   | `e09721ba`   |
| Bitstream at SD root  | FL032 (same as above)                       | `e09721ba` (`.bit`) / `57bf508e` (`.bin`) |
| `BOOT.BIN`            | bootgen 2025.2, FL032 + zynq_fsbl + u-boot  | `8c081a8c`   |
| `image.ub`            | PetaLinux build dated 2026-04-27            | `a9ee73fb`   |
| Core 1 firmware       | `awg_core1.elf`, 2026-04-27                 | (in extras)  |

Keep this table in sync if you re-bake `BOOT.BIN` or rebuild any of
these.

---

## 7. Quick reference

```
SD partition layout                One FAT32 partition labelled BOOT
SD root files (six)                BOOT.BIN  boot.scr  uEnv.txt
                                   image.ub  ufis_na_awg.bit  ufis_na_awg.bin
First boot duration                approx 25 s
Default IP after boot              192.168.2.50
SSH login                          petalinux / petalinux
Live bitstream replacement (.bin)  scp ufis_na_awg.bin -> /run/media/BOOT-mmcblk0p1/
Bootgen recipe                     extras/bootgen_FL032.bif
Bake new BOOT.BIN                  bootgen -arch zynq -image bootgen_FL032.bif -w on -o BOOT.BIN
```
