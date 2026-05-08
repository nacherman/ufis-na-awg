/*
 * lscript.ld — Linker script for UFIS-NA AWG Core 1 bare-metal firmware
 *
 * Places the entire firmware in Core 1 reserved DDR region starting at
 * 0x10000000 (16 MB reserved by Linux via device tree reserved-memory).
 *
 * Stack: grows down from 0x10FFFF00 (set in startup.S)
 *
 * Author: Nils_Achermann
 * Phase:  22
 */

OUTPUT_FORMAT("elf32-littlearm")
OUTPUT_ARCH(arm)
ENTRY(_start)

MEMORY {
    /* Core 1 reserved DDR: 16 MB at 256 MB physical */
    CORE1_DDR (rwx) : ORIGIN = 0x10000000, LENGTH = 0x01000000
}

SECTIONS {
    /* Code */
    .text : {
        KEEP(*(.text.startup))    /* startup.S must be first */
        *(.text*)
        *(.rodata*)
        . = ALIGN(4);
    } > CORE1_DDR

    /* Initialized data */
    .data : {
        *(.data*)
        . = ALIGN(4);
    } > CORE1_DDR

    /* Zero-initialized data */
    __bss_start = .;
    .bss : {
        *(.bss*)
        *(COMMON)
        . = ALIGN(4);
    } > CORE1_DDR
    __bss_end = .;

    /* Discard exception tables — not used in bare-metal AMP */
    /DISCARD/ : {
        *(.ARM.exidx*)
        *(.ARM.extab*)
    }
}
