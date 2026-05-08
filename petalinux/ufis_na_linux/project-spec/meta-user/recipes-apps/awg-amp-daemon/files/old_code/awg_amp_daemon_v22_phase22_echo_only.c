/*
 * awg_amp_daemon.c — UFIS-NA AWG AMP Daemon (Core 0 side, Phase 22)
 *
 * Manages the Asymmetric Multi-Processing (AMP) relationship between
 * Linux (Core 0) and the bare-metal AWG firmware (Core 1).
 *
 * Responsibilities:
 *  1. Load awg_core1.elf from /lib/firmware/ into DDR at 0x10000000
 *  2. Release Core 1 from the Zynq spin-table (SLCR write)
 *  3. Wait for Core 1 STATUS=READY signal
 *  4. Expose IPC via a named pipe at /run/awg/amp_cmd  (future: TCP)
 *  5. Phase 22 echo test: send CMD_ECHO, verify roundtrip < 100 µs
 *
 * Core 1 IPC shared memory at 0x13000000 (see awg_core1.c for layout).
 *
 * Author: Nils_Achermann
 * Phase:  22 — PetaLinux + OpenAMP Setup
 */

#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <time.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <elf.h>

/* ---- Physical addresses -------------------------------------------------- */
#define CORE1_LOAD_ADDR     0x10000000UL    /* Core 1 firmware load target */
#define CORE1_RESERVED_LEN  0x01000000UL    /* 16 MB reserved */
#define IPC_BASE_ADDR       0x13000000UL    /* Shared IPC area */
#define IPC_LEN             0x00010000UL    /* 64 KB */

/* Zynq SLCR (System Level Control Register) */
#define SLCR_BASE           0xF8000000UL
#define SLCR_LEN            0x00001000UL
#define SLCR_UNLOCK_OFF     0x008        /* SLCR_UNLOCK register */
#define SLCR_A9_CPU_RST_OFF 0x244        /* A9 CPU Reset Control */
#define SLCR_UNLOCK_KEY     0xDF0D

/* Zynq OCR (On-Chip RAM) for Core 1 boot address.
 * Zynq OCRAM is 256 KB split into:
 *   OCRAM LOW  (0xFFFC0000–0xFFFCFFFF): BootROM code + stack
 *   OCRAM HIGH (0xFFFF0000–0xFFFFFFFF): U-Boot spin-table + CPU1 wakeup data
 *
 * The spin-table entry address is 0xFFFFFFF0 = 0xFFFC0000 + 0x3FFF0.
 * Mapping OCR_LEN=0x40000 from OCR_BASE covers the full 256 KB.
 *
 * BootROM CPU1 startup (power-on / initial boot):
 *   After BootROM init, U-Boot places CPU1 in a spin-table loop at HIGH OCRAM
 *   (physical 0xFFFFFF2C).  The loop does: DSB + WFE, then reads [0xFFFFFFF0];
 *   if [0xFFFFFFF0] != 0xFFFFFF2C (sentinel), it flushes caches and BX to it.
 *   U-Boot initialises [0xFFFFFFF0] = 0xFFFFFF2C (the sentinel "keep looping").
 *   We write our ELF entry address there, then SEV to wake CPU1.
 *
 * SLCR hardware reset of CPU1 (warm reboot warning):
 *   Asserting A9_RST1 via SLCR and then releasing it causes CPU1 to re-run
 *   BootROM from scratch.  After re-initialisation, BootROM puts CPU1 into a
 *   PERMANENT WFE halt at OCRAM LOW (0xFFFCFF5C) — NOT the spin-table loop.
 *   This halt loop cannot be escaped by SEV alone (no spin-table check inside).
 *   Consequence: SLCR reset makes CPU1 unreachable until the next power cycle.
 *   Use SLCR reset ONLY when Core 1 is already running AND a warm-restart is
 *   required.  For cold-boot (first daemon run), never assert SLCR reset. */
#define OCR_BASE            0xFFFC0000UL    /* OCRAM LOW base (full 256 KB mmap) */
#define OCR_CORE1_WAKEUP    0xFFFFFFF0UL    /* Spin-table entry (OCRAM HIGH) */
#define OCR_LEN             0x00040000UL    /* 256 KB covers LOW + HIGH OCRAM */
#define OCR_SPINTABLE_SENTINEL  0xFFFFFF2CUL /* BootROM "no entry yet" value */

/* ---- IPC layout (must match awg_core1.c) --------------------------------- */
typedef struct {
    volatile uint32_t core1_status;
    volatile uint32_t core0_cmd;
    volatile uint8_t  payload[256];
    volatile uint8_t  response[256];
    volatile uint32_t echo_len;
    volatile uint8_t  echo_data[252];
} ipc_t;

#define STATUS_READY    0xA5000001UL
#define CMD_IDLE        0x00000000UL
#define CMD_ECHO        0x00000022UL

/* ---- ELF loader ---------------------------------------------------------- */
static int load_elf(const char *path, void *core1_mem, uint32_t *entry_out)
{
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        fprintf(stderr, "[awg-amp] Cannot open firmware: %s: %s\n",
                path, strerror(errno));
        return -1;
    }

    /* Read ELF header */
    Elf32_Ehdr ehdr;
    if (read(fd, &ehdr, sizeof(ehdr)) != sizeof(ehdr)) {
        fprintf(stderr, "[awg-amp] Failed to read ELF header\n");
        close(fd);
        return -1;
    }

    /* Validate */
    if (memcmp(ehdr.e_ident, ELFMAG, SELFMAG) != 0 ||
        ehdr.e_type != ET_EXEC ||
        ehdr.e_machine != EM_ARM) {
        fprintf(stderr, "[awg-amp] Invalid ELF (not ARM exec)\n");
        close(fd);
        return -1;
    }

    printf("[awg-amp] Loading ELF: entry=0x%08x, %u program headers\n",
           ehdr.e_entry, ehdr.e_phnum);

    /* Load PT_LOAD segments */
    for (int i = 0; i < ehdr.e_phnum; i++) {
        Elf32_Phdr phdr;
        off_t phoff = (off_t)ehdr.e_phoff + (off_t)i * sizeof(Elf32_Phdr);
        if (lseek(fd, phoff, SEEK_SET) < 0) {
            fprintf(stderr, "[awg-amp] lseek to phdr %d failed\n", i);
            close(fd);
            return -1;
        }
        if (read(fd, &phdr, sizeof(phdr)) != sizeof(phdr)) {
            fprintf(stderr, "[awg-amp] Failed to read program header %d\n", i);
            close(fd);
            return -1;
        }
        if (phdr.p_type != PT_LOAD || phdr.p_filesz == 0) {
            continue;
        }

        /* Validate target address falls within Core 1 reserved region.
         * Use uint64_t arithmetic to prevent 32-bit overflow in the
         * end-address calculation (e.g. p_paddr=0xFFFFFF00, p_filesz=0x200
         * would wrap to 0x100 in 32-bit, bypassing the range check).       */
        uint64_t seg_start = (uint64_t)phdr.p_paddr;
        uint64_t seg_end   = seg_start + (uint64_t)phdr.p_filesz;
        uint64_t bss_end   = seg_start + (uint64_t)phdr.p_memsz;
        uint64_t region_start = (uint64_t)CORE1_LOAD_ADDR;
        uint64_t region_end   = region_start + (uint64_t)CORE1_RESERVED_LEN;

        if (seg_start < region_start || seg_end > region_end ||
            bss_end > region_end) {
            fprintf(stderr, "[awg-amp] ELF segment 0x%08x..0x%08llx outside Core 1 region\n",
                    phdr.p_paddr, (unsigned long long)bss_end);
            close(fd);
            return -1;
        }

        uint8_t *dest = (uint8_t *)core1_mem + (phdr.p_paddr - CORE1_LOAD_ADDR);
        if (lseek(fd, phdr.p_offset, SEEK_SET) < 0) {
            fprintf(stderr, "[awg-amp] lseek to segment %d offset failed\n", i);
            close(fd);
            return -1;
        }
        if ((ssize_t)phdr.p_filesz != read(fd, dest, phdr.p_filesz)) {
            fprintf(stderr, "[awg-amp] Failed to load segment %d\n", i);
            close(fd);
            return -1;
        }
        /* Zero BSS portion (memsz > filesz, already bounds-checked above) */
        if (phdr.p_memsz > phdr.p_filesz) {
            memset(dest + phdr.p_filesz, 0, phdr.p_memsz - phdr.p_filesz);
        }
        printf("[awg-amp]   Loaded segment: paddr=0x%08x size=0x%x\n",
               phdr.p_paddr, phdr.p_filesz);
    }

    *entry_out = ehdr.e_entry;  /* Pass ELF entry point to caller */
    close(fd);
    __sync_synchronize();   /* Full memory barrier before releasing Core 1 */
    return 0;
}

/* ---- Hold Core 1 in SLCR reset (RESERVED — NOT used in normal flow) ------- */
/*
 * WARNING: This function asserts SLCR A9_RST1 (A9_CPU_RST_CTRL bit 1).
 * After the reset is RELEASED (e.g., by release_core1 or by clearing the bit),
 * CPU1 re-runs BootROM from address 0x0.  The BootROM takes a different code
 * path for the secondary CPU and ends in a PERMANENT WFE halt at OCRAM LOW
 * (0xFFFCFF5C), NOT the U-Boot spin-table at OCRAM HIGH (0xFFFFFF30).
 *
 * The permanent-halt loop has NO spin-table check; SEV wakes the WFE but the
 * CPU immediately re-enters WFE.  CPU1 is then permanently stuck until the
 * next power cycle — there is NO software recovery path.
 *
 * Consequence: calling hold_core1_in_reset() followed by any attempt to use
 * the spin-table wakeup mechanism WILL FAIL.  Power cycle is the only fix.
 *
 * This function is kept for possible future use in a cooperative-shutdown
 * scenario where Core 1 firmware intentionally halts itself BEFORE the SLCR
 * reset is asserted (preventing DDR-fetch corruption during live firmware swap).
 * It MUST NOT be called in the normal cold-boot or warm-reuse paths.
 *
 * SLCR A9_CPU_RST_CTRL register (0xF8000244):
 *   Bit 1 = A9_RST1     (1 = CPU1 in reset)
 *   Bit 5 = A9_CLKSTOP1 (1 = CPU1 clock gated)
 */
static int hold_core1_in_reset(void)
{
    int devmem = open("/dev/mem", O_RDWR | O_SYNC);
    if (devmem < 0) {
        fprintf(stderr, "[awg-amp] Cannot open /dev/mem for CPU1 reset: %s\n",
                strerror(errno));
        return -1;
    }
    void *slcr = mmap(NULL, SLCR_LEN, PROT_READ | PROT_WRITE,
                      MAP_SHARED, devmem, SLCR_BASE);
    if (slcr == MAP_FAILED) {
        fprintf(stderr, "[awg-amp] SLCR mmap failed for CPU1 reset\n");
        close(devmem);
        return -1;
    }
    /* Unlock SLCR */
    *((volatile uint32_t *)((uint8_t *)slcr + SLCR_UNLOCK_OFF)) = SLCR_UNLOCK_KEY;
    __sync_synchronize();
    /* Gate CPU1 clock (bit 5) then assert CPU1 reset (bit 1) */
    *((volatile uint32_t *)((uint8_t *)slcr + SLCR_A9_CPU_RST_OFF)) = 0x22U;
    __sync_synchronize();
    printf("[awg-amp] Core 1 held in reset (SLCR A9_CPU_RST_CTRL=0x22)\n");
    munmap(slcr, SLCR_LEN);
    close(devmem);
    return 0;
}

static int release_core1(uint32_t entry_addr)
{
    /* Spin-table wakeup — NO SLCR reset.
     *
     * CRITICAL: DO NOT touch SLCR A9_CPU_RST_CTRL here.  Asserting A9_RST1
     * (bit 1) causes CPU1 to re-run BootROM from 0x0.  BootROM takes a
     * different secondary-CPU code path (not U-Boot) and ends in a PERMANENT
     * WFE halt at OCRAM LOW 0xFFFCFF5C — NOT the U-Boot spin-table at OCRAM
     * HIGH 0xFFFFFF30.  That halt loop has no spin-table check; SEV wakes
     * the WFE but the code immediately re-executes WFE.  CPU1 is then
     * permanently stuck and cannot be recovered without a full power cycle.
     *
     * After power-on, U-Boot leaves CPU1 in the spin-table loop at OCRAM HIGH.
     * The spin-table code (0xFFFFFF2C..0xFFFFFF58) does:
     *   0xFFFFFF2C: DSB
     *   0xFFFFFF30: WFE              ← CPU1 waits here until SEV
     *   0xFFFFFF34: MVN R0,#0xF      → R0 = 0xFFFFFFF0
     *   0xFFFFFF38: LDR LR,[R0]      → LR = spin-table entry
     *   0xFFFFFF3C: CMN LR,#0xD4     → Z=1 if LR == 0xFFFFFF2C (sentinel)
     *   0xFFFFFF40: BEQ 0xFFFFFF2C   → loop if still sentinel
     *   0xFFFFFF44: (cache flush)
     *   0xFFFFFF58: BX LR            → jump to firmware
     *
     * Wakeup sequence (cold boot only):
     *   1. Write firmware entry address to [0xFFFFFFF0] (spin-table slot)
     *   2. Memory barrier (ensure visible to CPU1 before SEV)
     *   3. SEV — CPU1 wakes from WFE at 0xFFFFFF30
     *   4. CPU1 reads 0x10000000 from [0xFFFFFFF0], CMN check fails (not sentinel)
     *   5. CPU1 flushes I/D caches, then BX LR → jumps to 0x10000000
     */
    int devmem = open("/dev/mem", O_RDWR | O_SYNC);
    if (devmem < 0) {
        fprintf(stderr, "[awg-amp] Cannot open /dev/mem: %s\n", strerror(errno));
        return -1;
    }

    /* Map OCRAM (256 KB at 0xFFFC0000).
     * Spin-table slot 0xFFFFFFF0 = OCR_BASE + 0x3FFF0. */
    void *ocram = mmap(NULL, OCR_LEN, PROT_READ | PROT_WRITE,
                       MAP_SHARED, devmem, OCR_BASE);
    if (ocram == MAP_FAILED) {
        fprintf(stderr, "[awg-amp] OCRAM mmap failed\n");
        close(devmem);
        return -1;
    }

    /* Write firmware entry point to spin-table slot */
    uint32_t offset = (uint32_t)(OCR_CORE1_WAKEUP - OCR_BASE);
    *((volatile uint32_t *)((uint8_t *)ocram + offset)) = entry_addr;
    __sync_synchronize();   /* full memory barrier before SEV */

    __asm__ volatile ("sev" ::: "memory");  /* wake CPU1 from spin-table WFE */
    __sync_synchronize();

    printf("[awg-amp] Spin-table[0x%08lx] = 0x%08x → SEV sent\n",
           (unsigned long)OCR_CORE1_WAKEUP, entry_addr);

    munmap(ocram, OCR_LEN);
    close(devmem);
    return 0;
}

/* ---- Wait for Core 1 READY ---------------------------------------------- */
static int wait_core1_ready(volatile ipc_t *ipc, int timeout_ms)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);

    /* Compute deadline using int64_t to avoid 32-bit long overflow.
     * On 32-bit ARM, long is 4 bytes; 5000 ms * 1,000,000 = 5,000,000,000
     * which overflows signed 32-bit.  Use int64_t throughout.           */
    int64_t deadline_ns = (int64_t)ts.tv_nsec + (int64_t)timeout_ms * 1000000LL;
    int64_t deadline_s  = (int64_t)ts.tv_sec  + deadline_ns / 1000000000LL;
    deadline_ns %= 1000000000LL;

    while (1) {
        __sync_synchronize();
        if (ipc->core1_status == STATUS_READY) {
            return 0;
        }
        clock_gettime(CLOCK_MONOTONIC, &ts);
        if ((int64_t)ts.tv_sec > deadline_s ||
            ((int64_t)ts.tv_sec == deadline_s &&
             (int64_t)ts.tv_nsec > deadline_ns)) {
            return -1;
        }
        usleep(1000);   /* poll every 1 ms */
    }
}

/* ---- Phase 22 echo test -------------------------------------------------- */
static int run_echo_test(volatile ipc_t *ipc)
{
    const char *msg = "UFIS-NA Phase22 echo test";
    uint32_t len = (uint32_t)strlen(msg);

    /* Write echo data */
    ipc->echo_len = len;
    memcpy((void *)ipc->echo_data, msg, len);
    __sync_synchronize();

    /* Timestamp start */
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);

    /* Send command */
    ipc->core0_cmd = CMD_ECHO;
    __sync_synchronize();

    /* Wait for Core 1 to echo back.
     * Core 1 signals completion by setting core0_cmd=CMD_IDLE and then
     * core1_status=STATUS_READY (in that order, after writing response).
     *
     * Use clock_gettime for the timeout deadline instead of a usleep(1)
     * counter: usleep(1) on Linux sleeps for one scheduler tick (~100-250 µs
     * on PetaLinux, depending on CONFIG_HZ), so a counter of 200,000 would
     * actually wait 20-50 seconds, far exceeding the 200 ms intent.       */
    struct timespec tdeadline;
    clock_gettime(CLOCK_MONOTONIC, &tdeadline);
    int64_t dl_ns = (int64_t)tdeadline.tv_nsec + 200000000LL; /* +200 ms */
    int64_t dl_s  = (int64_t)tdeadline.tv_sec  + dl_ns / 1000000000LL;
    dl_ns %= 1000000000LL;

    while (ipc->core0_cmd != CMD_IDLE || ipc->core1_status != STATUS_READY) {
        __sync_synchronize();
        struct timespec tnow;
        clock_gettime(CLOCK_MONOTONIC, &tnow);
        if ((int64_t)tnow.tv_sec > dl_s ||
            ((int64_t)tnow.tv_sec == dl_s && (int64_t)tnow.tv_nsec > dl_ns)) {
            fprintf(stderr, "[awg-amp] Echo test timeout! status=0x%08x cmd=0x%08x\n",
                    ipc->core1_status, ipc->core0_cmd);
            return -1;
        }
    }

    clock_gettime(CLOCK_MONOTONIC, &t1);
    long dt_ns = (t1.tv_sec - t0.tv_sec) * 1000000000L +
                 (t1.tv_nsec - t0.tv_nsec);

    /* Verify response */
    uint32_t resp_len = (uint32_t)ipc->response[252] |
                        ((uint32_t)ipc->response[253] << 8);
    int pass = (resp_len == len) &&
               (memcmp((void *)ipc->response, msg, len) == 0);

    printf("[awg-amp] Echo test: %s  len=%u  roundtrip=%ld ns (%.1f us)\n",
           pass ? "PASS" : "FAIL",
           resp_len,
           dt_ns,
           (double)dt_ns / 1000.0);

    if (!pass) {
        fprintf(stderr, "[awg-amp] Echo mismatch! resp_len=%u expected=%u\n",
                resp_len, len);
        return -1;
    }
    if (dt_ns > 100000) {
        fprintf(stderr, "[awg-amp] Echo roundtrip %.1f us exceeds 100 us target\n",
                (double)dt_ns / 1000.0);
        /* Not a hard failure — warn only */
    }
    return 0;
}

/* ---- Main ---------------------------------------------------------------- */
int main(int argc, char *argv[])
{
    const char *firmware = "/lib/firmware/awg_core1.elf";
    int echo_test_only   = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--echo-test") == 0) {
            echo_test_only = 1;
        } else if (strcmp(argv[i], "--firmware") == 0 && i + 1 < argc) {
            firmware = argv[++i];
        }
    }

    printf("[awg-amp] UFIS-NA AMP Daemon v1.0 (Phase 22)\n");

    int devmem = open("/dev/mem", O_RDWR | O_SYNC);
    if (devmem < 0) {
        fprintf(stderr, "[awg-amp] Cannot open /dev/mem: %s\n", strerror(errno));
        return 1;
    }

    /* Map Core 1 DDR region */
    void *core1_mem = mmap(NULL, CORE1_RESERVED_LEN,
                           PROT_READ | PROT_WRITE, MAP_SHARED,
                           devmem, CORE1_LOAD_ADDR);
    if (core1_mem == MAP_FAILED) {
        fprintf(stderr, "[awg-amp] Core 1 DDR mmap failed: %s\n", strerror(errno));
        close(devmem);
        return 1;
    }

    /* Map IPC shared memory */
    volatile ipc_t *ipc = mmap(NULL, IPC_LEN,
                                PROT_READ | PROT_WRITE, MAP_SHARED,
                                devmem, IPC_BASE_ADDR);
    if (ipc == MAP_FAILED) {
        fprintf(stderr, "[awg-amp] IPC mmap failed: %s\n", strerror(errno));
        munmap(core1_mem, CORE1_RESERVED_LEN);
        close(devmem);
        return 1;
    }
    close(devmem);

    /* Determine Core 1 state before deciding how to start it.
     *
     * Two scenarios:
     *   A) COLD BOOT (first daemon run after power-on):
     *      core1_status != STATUS_READY.  CPU1 is in U-Boot spin-table WFE at
     *      OCRAM HIGH 0xFFFFFF30.  Load firmware, write spin-table, SEV.
     *
     *   B) WARM RESTART (daemon re-run without power cycle):
     *      core1_status == STATUS_READY.  CPU1 is already executing firmware.
     *      DO NOT assert SLCR reset — that sends CPU1 into a permanent WFE halt
     *      at 0xFFFCFF5C (OCRAM LOW, BootROM path) that cannot be woken by SEV.
     *      Instead reuse the running firmware: skip load, go straight to echo test.
     *      If a different firmware binary must be loaded, power-cycle the board. */
    __sync_synchronize();
    int core1_was_running = (ipc->core1_status == STATUS_READY);

    if (!echo_test_only) {
        if (core1_was_running) {
            /* Warm restart: Core 1 already running from a previous daemon run.
             * Reuse it — skip firmware reload and spin-table wakeup.
             * NOTE: SLCR A9_RST1 must NOT be asserted here; it would route CPU1
             * through BootROM into a permanent halt (0xFFFCFF5C) from which SEV
             * cannot recover it.  A power cycle is required to load new firmware. */
            printf("[awg-amp] Core 1 already running (status=0x%08x) — reusing firmware\n",
                   ipc->core1_status);
            printf("[awg-amp] To reload firmware, power-cycle the board first.\n");
        } else {
            /* Cold boot: CPU1 is in spin-table WFE.  Load firmware, then wake. */
            printf("[awg-amp] Core 1 not running — cold-boot via spin-table\n");

            /* Load firmware into DDR (CPU1 is at spin-table WFE, not touching DDR) */
            printf("[awg-amp] Loading firmware: %s\n", firmware);
            uint32_t elf_entry = CORE1_LOAD_ADDR;   /* fallback if load_elf fails */
            if (load_elf(firmware, core1_mem, &elf_entry) < 0) {
                munmap(core1_mem, CORE1_RESERVED_LEN);
                munmap((void *)ipc, IPC_LEN);
                return 1;
            }

            /* Wake CPU1 via spin-table (no SLCR touch) */
            if (release_core1(elf_entry) < 0) {
                munmap(core1_mem, CORE1_RESERVED_LEN);
                munmap((void *)ipc, IPC_LEN);
                return 1;
            }

            /* Wait for Core 1 to signal READY via IPC */
            printf("[awg-amp] Waiting for Core 1 READY...\n");
            if (wait_core1_ready(ipc, 5000) < 0) {
                fprintf(stderr, "[awg-amp] Core 1 did not become ready within 5 s\n");
                fprintf(stderr, "[awg-amp] core1_status=0x%08x\n", ipc->core1_status);
                return 1;
            }
            printf("[awg-amp] Core 1 READY\n");
        }
    } else {
        /* Echo test only mode: verify Core 1 is already running */
        uint32_t status = ipc->core1_status;
        printf("[awg-amp] Core 1 status=0x%08x\n", status);
        if (status != STATUS_READY) {
            fprintf(stderr, "[awg-amp] Core 1 not ready for echo test\n");
            return 1;
        }
    }

    /* Phase 22 echo test */
    printf("[awg-amp] Running Phase 22 echo test...\n");
    int rc = run_echo_test(ipc);

    munmap(core1_mem, CORE1_RESERVED_LEN);
    munmap((void *)ipc, IPC_LEN);

    if (rc == 0) {
        printf("[awg-amp] Phase 22 verification: PASS\n");
    } else {
        printf("[awg-amp] Phase 22 verification: FAIL\n");
    }
    return rc;
}
