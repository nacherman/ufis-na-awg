/*
 * startup.S — Zynq Cortex-A9 Core 1 startup (bare-metal, AMP)
 *
 * Entry point when Core 0 (Linux/awg-amp-daemon) releases Core 1 from
 * the spin-table in OCRAM at 0xFFFFFFF0.  The linker script places this
 * code at 0x10000000 (Core 1 reserved DDR region).
 *
 * On entry: Core 1 is in Supervisor mode, caches are OFF (SCU enabled by Core 0).
 *
 * This startup:
 *  1. Sets SVC stack pointer to top of Core 1 reserved region (0x10FFFF00)
 *  2. Clears BSS
 *  3. Calls awg_core1_main()
 *  4. Spins forever on return (should never happen)
 *
 * Author: Nils_Achermann
 * Phase:  22
 */

    .syntax unified
    .arch armv7-a
    .arm

    .global _start
    .global awg_core1_main

    .section .text.startup, "ax"

_start:
    /* Set SVC mode, IRQ/FIQ disabled */
    mrs  r0, cpsr
    bic  r0, r0, #0x1F
    orr  r0, r0, #0xD3        /* SVC | I | F */
    msr  cpsr_c, r0

    /* Set up stack: top of Core 1 reserved region minus 256 bytes safety */
    ldr  sp, =0x10FFFF00

    /* Clear BSS */
    ldr  r0, =__bss_start
    ldr  r1, =__bss_end
    mov  r2, #0
bss_clear:
    cmp  r0, r1
    bge  bss_done
    str  r2, [r0], #4
    b    bss_clear
bss_done:

    /* Enable branch predictor ONLY — D-cache intentionally disabled.
     *
     * Phase 22 AMP protocol: Core 0 accesses IPC via /dev/mem (uncached).
     * Core 1 has no MMU and therefore cannot set memory attributes to mark
     * the IPC region as Device/Strongly-Ordered.  Enabling D-cache without
     * an MMU on Cortex-A9 yields implementation-defined caching behaviour
     * (TRM §3.2.3); writes to IPC may remain in L1 and never reach DRAM,
     * making the IPC protocol non-functional.
     *
     * Keep D-cache (C bit) CLEAR.  Performance is acceptable for polling IPC.
     * Phase 23+ will add a flat MMU page table marking IPC as Device memory
     * before enabling the D-cache.
     */
    mrc  p15, 0, r0, c1, c0, 0     /* read SCTLR */
    bic  r0, r0, #(1 << 2)          /* C bit: keep D-cache OFF */
    orr  r0, r0, #(1 << 11)         /* Z bit: branch predictor enable */
    mcr  p15, 0, r0, c1, c0, 0

    /* Jump to C main */
    bl   awg_core1_main

spin:
    wfe
    b    spin

    .size _start, . - _start
