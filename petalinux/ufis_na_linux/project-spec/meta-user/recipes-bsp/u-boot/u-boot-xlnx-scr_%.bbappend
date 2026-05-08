# Override FIT image load address for UFIS-NA AWG (Zynq Z-7010, MicroZed SOM).
#
# The default 0x10000000 falls inside the device tree's /reserved-memory nodes:
#   core1@10000000      (0x10000000-0x10FFFFFF) — RPU core1 firmware (OpenAMP)
#   waveform_a@11000000 (0x11000000-0x11FFFFFF) — waveform buffer A
#   waveform_b@12000000 (0x12000000-0x12FFFFFF) — waveform buffer B
#   ipc@13000000        (0x13000000-0x1300FFFF) — IPC shared memory (64KB)
#
# U-Boot parses /reserved-memory at startup and creates LMB reservations for all
# four regions BEFORE any fatload runs. This causes:
#   "** Reading file would overwrite reserved memory **"
# and boot.scr silently fails — the FIT image is never loaded.
#
# Fix: use 0x13010000, the first byte after all four reserved regions.
# The image.ub (124MB) fits comfortably: 0x13010000 + 0x7670343 = 0x1A680343 (~420MB),
# well below the U-Boot stack at 0x3DACD200. DDR is 1GB (0x40000000).
# Override at both generic and machine-specific scope to ensure plnxtool.conf
# machine-specific entry does not take precedence.
FIT_IMAGE_OFFSET = "0x13010000"
FIT_IMAGE_OFFSET:${MACHINE} = "0x13010000"
