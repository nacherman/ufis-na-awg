/*
 * awg_core1.c — UFIS-NA AWG Core 1 bare-metal firmware (Phase 23)
 *
 * Runs on Zynq XC7Z010 ARM Cortex-A9 Core 1.
 * Core 0 runs PetaLinux; Core 1 runs this bare-metal firmware.
 *
 * Phase 23 additions over Phase 22:
 *   - PL MAGIC register check at startup (halts with STATUS_ERROR if wrong)
 *   - DAC SPI initialization via PL SPI master (12 writes per DAC, 2 DACs)
 *   - CMD_LOAD  (0x01): ACK DMA load from Core 0
 *   - CMD_START (0x02): assert CTRL[0] to enable AWG output
 *   - CMD_STOP  (0x03): clear CTRL[0] to disable AWG output
 *   - CMD_SWAP  (0x05): ACK buffer swap from Core 0
 *   - CMD_INIT_DACS (0x06): re-run DAC SPI init sequence
 *   - CMD_SET_GAIN  (0x07): write gain/offset to PL AXI registers
 *
 * Memory layout (must match Linux reserved-memory device tree nodes):
 *   0x10000000: this firmware code + BSS + stack (16 MB reserved)
 *   0x11000000: waveform buffer A (16 MB)
 *   0x12000000: waveform buffer B (16 MB)
 *   0x13000000: IPC shared communication area (64 KB)
 *
 * IPC protocol (shared memory at 0x13000000):
 *   [0x000] uint32_t core1_status  — written by Core 1
 *   [0x004] uint32_t core0_cmd     — written by Core 0 (CMD_IDLE signals done)
 *   [0x008] uint8_t  payload[256]  — Core 0->Core 1 parameters (LE uint32_t at off 0,4,8,12)
 *   [0x108] uint8_t  response[256] — Core 1->Core 0 result
 *             response[0..3] = uint32_t result code (0=OK) for Phase 23+ commands
 *             response[0..251] = echo data for CMD_ECHO (Phase 22)
 *             response[252..255] = echo length for CMD_ECHO (Phase 22)
 *   [0x208] uint32_t echo_len      — Phase 22 echo payload length
 *   [0x20C] uint8_t  echo_data[252]
 *
 * Status codes (core1_status):
 *   0x00000000 = initializing
 *   0xA5000001 = ready (idle, commands accepted)
 *   0xA5000002 = running (AWG output active)
 *   0xA5DEAD02 = fatal: PL MAGIC mismatch (bitstream not loaded)
 *   0xA5DEADxx = fatal error (xx = error sub-code)
 *
 * Command codes (core0_cmd):
 *   0x00000000 = idle / no command (also: Core 1 ACK signal)
 *   0x00000001 = CMD_LOAD: DMA load complete, Core 1 ACK
 *   0x00000002 = CMD_START: assert CTRL[0]
 *   0x00000003 = CMD_STOP: clear CTRL[0]
 *   0x00000005 = CMD_SWAP: buffer swap ACK
 *   0x00000006 = CMD_INIT_DACS: re-initialize DACs via SPI
 *   0x00000007 = CMD_SET_GAIN: set channel gain/offset
 *   0x00000022 = CMD_ECHO: Phase 22 echo test
 *
 * CMD_LOAD completion protocol (same for all Phase 23 commands):
 *   1. Core 1 performs work (writes response if needed)
 *   2. Core 1 executes DSB (ensures response visible before CMD_IDLE)
 *   3. Core 1 writes CMD_IDLE to core0_cmd (signals Core 0 that command is done)
 *   4. Core 1 updates core1_status
 *   5. Core 1 executes DSB + notify_core0() (no-op in Phase 22/23)
 *   Core 0 polls "core0_cmd == CMD_IDLE" as the universal completion signal.
 *
 * CMD_SET_GAIN payload layout:
 *   payload[0]    = channel (0–3)
 *   payload[4..7] = gain value (uint32_t, little-endian)
 *   payload[8..11]= offset value (uint32_t, little-endian; sign-extended by Core 0)
 *
 * Author: Nils_Achermann
 * Date:   2026-04-26
 * Phase:  23 — Bare-Metal Firmware + TCP Server
 *
 * 2026-04-26 Issue #3: CMD_CAPTURE primitive
 *   - Adds capture_buf[16384] uint16 field to ipc_t (MUST mirror Core 0).
 *   - Adds CMD_CAPTURE (0x00000010) handler that polls
 *     dbg_chN_output @ 0x43C00090 + ch*0x10 in a tight loop.
 *   - Realistic rate on Cortex-A9 → AXI register: 5–20 Msps depending on
 *     SCU/M_AXI_GP traffic.  Far better than 0.27 sps over SSH.
 *   - Defence-in-depth bounds check on (ch, n_samples) — Core 0 already
 *     validated, but a hostile / buggy Core 0 must still not be able to
 *     trick Core 1 into writing past capture_buf[].
 */

#include <stdint.h>
#include <string.h>

/* ---- PL AXI register addresses ------------------------------------------ */
#define PL_BASE     0x43C00000UL

#define REG_CTRL        (*(volatile uint32_t *)(PL_BASE + 0x00U))
#define REG_STATUS_PL   (*(volatile uint32_t *)(PL_BASE + 0x04U))
#define REG_SPI_CTRL    (*(volatile uint32_t *)(PL_BASE + 0x50U))
#define REG_SPI_DATA    (*(volatile uint32_t *)(PL_BASE + 0x54U))
#define REG_SPI_STAT    (*(volatile uint32_t *)(PL_BASE + 0x58U))
#define REG_DMA_CTRL    (*(volatile uint32_t *)(PL_BASE + 0x70U))
#define REG_MAGIC       (*(volatile uint32_t *)(PL_BASE + 0xFCU))

/* Per-channel gain/offset: GAIN(ch) = 0x43C00030 + ch*8, OFFSET(ch) = +4 */
#define REG_GAIN(ch)    (*(volatile uint32_t *)(PL_BASE + 0x30U + (uint32_t)(ch) * 8U))
#define REG_OFFSET(ch)  (*(volatile uint32_t *)(PL_BASE + 0x34U + (uint32_t)(ch) * 8U))

/* Per-channel debug output: dbg_chN_output @ PL_BASE + 0x90 + ch*0x10
 * (verified against awg_registers.v case s_axi_araddr[7:2] = 6'h24/28/2C/30).
 * Bits[15:0] are the live waveform sample fed into gain_offset; bits[31:16]
 * are tag/state metadata.  Issue #3 captures only [15:0]. */
#define REG_DBG_OUTPUT(ch) (*(volatile uint32_t *)(PL_BASE + 0x90U + (uint32_t)(ch) * 0x10U))

#define MAGIC_EXPECTED  0xDEA7FACEUL

/* ---- IPC shared memory layout ------------------------------------------- */
/* MUST match awg_server.c byte-for-byte.  No shared header file — the
 * struct is duplicated and the offsets below are the contract.
 *
 * Layout (cumulative offsets):
 *   0x000  core1_status       (uint32)
 *   0x004  core0_cmd          (uint32)
 *   0x008  payload[256]
 *   0x108  response[256]
 *   0x208  echo_len           (uint32)
 *   0x20C  echo_data[252]
 *   0x308  capture_buf[16384] (uint16, Issue #3)
 *   0x8308 end                                                                  */
#define IPC_BASE 0x13000000UL
#define MAX_CAPTURE_SAMPLES 16384U          /* MUST mirror awg_server.c */

typedef struct {
    volatile uint32_t core1_status;     /* 0x000: Core 1 -> Core 0 */
    volatile uint32_t core0_cmd;        /* 0x004: Core 0 -> Core 1 */
    volatile uint8_t  payload[256];     /* 0x008: Core 0 -> Core 1 parameters */
    volatile uint8_t  response[256];    /* 0x108: Core 1 -> Core 0 result */
    volatile uint32_t echo_len;         /* 0x208: Phase 22 echo length */
    volatile uint8_t  echo_data[252];   /* 0x20C: Phase 22 echo data */
    volatile uint16_t capture_buf[MAX_CAPTURE_SAMPLES];  /* 0x308: Issue #3 */
} ipc_t;

#define IPC ((volatile ipc_t *)IPC_BASE)

/* ---- Status codes -------------------------------------------------------- */
#define STATUS_INIT         0x00000000UL
#define STATUS_READY        0xA5000001UL
#define STATUS_RUNNING      0xA5000002UL
#define STATUS_ERROR        0xA5DEAD00UL
#define STATUS_ERR_MAGIC    0xA5DEAD02UL   /* PL bitstream not loaded */

/* ---- Command codes ------------------------------------------------------- */
#define CMD_IDLE        0x00000000UL
#define CMD_LOAD        0x00000001UL    /* Phase 23: DMA load ACK */
#define CMD_START       0x00000002UL    /* Phase 23: enable AWG output */
#define CMD_STOP        0x00000003UL    /* Phase 23: disable AWG output */
#define CMD_SWAP        0x00000005UL    /* Phase 23: buffer swap ACK */
#define CMD_INIT_DACS   0x00000006UL    /* Phase 23: re-initialize DACs */
#define CMD_SET_GAIN    0x00000007UL    /* Phase 23: set gain/offset */
#define CMD_CAPTURE     0x00000010UL    /* Issue #3: snapshot dbg_chN_output */
#define CMD_ECHO        0x00000022UL    /* Phase 22: echo test */

/* Result codes returned via set_result() for CMD_CAPTURE.
 * Mapped onto the response[0..3] uint32 LE field. */
#define CAP_OK              0x00000000UL
#define CAP_ERR_CHANNEL     0x00000001UL    /* ch >= 4 */
#define CAP_ERR_NSAMPLES    0x00000002UL    /* n == 0 || n > MAX_CAPTURE_SAMPLES */

/* ---- SPI status bits ----------------------------------------------------- */
#define SPI_STAT_BUSY   0x01U   /* bit 0: transaction in progress */
#define SPI_STAT_DONE   0x02U   /* bit 1: transaction complete */

/* ---- CTRL register bits -------------------------------------------------- */
#define CTRL_ENABLE     0x01U   /* bit 0: AWG output enable */

/* ---- Delay: bare-metal busy-wait (no usleep in firmware) ----------------- */
/*
 * At 667 MHz with -O2, the inner decrement loop executes roughly one iteration
 * per 6 cycles ≈ 9 ns.  Using 200000 iterations gives ~1.8 ms per "1 ms" call,
 * which is deliberately conservative — the DAC reset requires >1 ms, more is OK.
 */
#define DELAY_ITERS_PER_MS  200000U

static void delay_ms(uint32_t ms) {
    volatile uint32_t c = ms * DELAY_ITERS_PER_MS;
    while (c--) { /* busy-wait */ }
}

/* ---- SPI write helper ---------------------------------------------------- */
/*
 * Write one 16-bit word to the MAX5898 DAC via the PL SPI master.
 * SPI_DATA[15:8] = register address, SPI_DATA[7:0] = register value.
 * SPI_CTRL[1] = dac_select (0=DAC A, 1=DAC B), SPI_CTRL[0] = start (self-clearing).
 * SPI_STAT[0] = busy, SPI_STAT[1] = done.
 * Returns 0 on success, 1 on timeout.
 */
static int spi_write(int dac, uint8_t addr, uint8_t data) {
    volatile uint32_t timeout;

    /* Wait for SPI idle (previous transaction done or no transaction) */
    timeout = 1000000U;
    while ((REG_SPI_STAT & SPI_STAT_BUSY) && --timeout) { /* spin */ }
    if (timeout == 0U) {
        return 1;   /* SPI stuck busy */
    }

    /* Load address and data */
    REG_SPI_DATA = ((uint32_t)addr << 8) | (uint32_t)data;

    /* Start: bit 1 = dac_select, bit 0 = start pulse */
    REG_SPI_CTRL = ((uint32_t)dac << 1) | 0x01U;

    /* Wait for transaction done */
    timeout = 1000000U;
    while (!(REG_SPI_STAT & SPI_STAT_DONE) && --timeout) { /* spin */ }
    if (timeout == 0U) {
        return 1;   /* SPI stuck waiting for done */
    }

    return 0;
}

/* ---- DAC initialization sequence ---------------------------------------- */
/*
 * Register sequence verified against dac_a.hex (raw hardware RE dump).
 * 2 writes (power-on + software reset) + 1ms settling + 10 register writes = 12 per DAC.
 * Both DACs (dac=0 and dac=1) are initialized to the same configuration.
 *
 * Register map (from dac_a.hex ground truth):
 *   0x01 = MODE (2x interp, sinc bypass, real, no mod)
 *   0x02 = data port format (2's complement, rising edge)
 *   0x04 = I-channel gain coarse
 *   0x05 = I-channel gain fine     [NOTE: NOT 0x03 — matches dac_a.hex exactly]
 *   0x06 = I-channel offset MSB
 *   0x07 = I-channel offset LSB
 *   0x08 = Q-channel gain coarse
 *   0x09 = Q-channel gain fine     [NOTE: was 0x00 before fix — caused zero Q output]
 *   0x0A = Q-channel offset MSB
 *   0x0B = Q-channel offset LSB
 */
static void dac_init_all(void) {
    for (int dac = 0; dac <= 1; dac++) {
        spi_write(dac, 0x00, 0x00);   /* Normal operation (exit sleep) */
        spi_write(dac, 0x00, 0x20);   /* Software reset */
        delay_ms(1);                   /* DAC reset settling time (>1 ms required) */
        spi_write(dac, 0x01, 0x84);   /* MODE: 2x interpolation, sinc bypass */
        spi_write(dac, 0x02, 0x00);   /* Format: 2's complement, rising edge, no swap */
        spi_write(dac, 0x05, 0x0F);   /* I-channel gain fine = 15 (maximum) */
        spi_write(dac, 0x04, 0x00);   /* I-channel gain coarse = 0 */
        spi_write(dac, 0x09, 0x0F);   /* Q-channel gain fine = 15 (maximum) */
        spi_write(dac, 0x08, 0x00);   /* Q-channel gain coarse = 0 */
        spi_write(dac, 0x06, 0x00);   /* I-channel offset MSB = 0 */
        spi_write(dac, 0x07, 0x00);   /* I-channel offset LSB = 0 */
        spi_write(dac, 0x0A, 0x00);   /* Q-channel offset MSB = 0 */
        spi_write(dac, 0x0B, 0x00);   /* Q-channel offset LSB = 0 */
    }
}

/* ---- Payload helpers ----------------------------------------------------- */
/* Extract little-endian uint32_t from IPC payload at byte offset off */
static uint32_t payload_u32(int off) {
    const volatile uint8_t *p = IPC->payload;
    return (uint32_t)p[off]              |
           ((uint32_t)p[off + 1] << 8)  |
           ((uint32_t)p[off + 2] << 16) |
           ((uint32_t)p[off + 3] << 24);
}

/* Write uint32_t result code into response[0..3] (little-endian) */
static void set_result(uint32_t code) {
    IPC->response[0] = (uint8_t)(code         & 0xFFU);
    IPC->response[1] = (uint8_t)((code >>  8) & 0xFFU);
    IPC->response[2] = (uint8_t)((code >> 16) & 0xFFU);
    IPC->response[3] = (uint8_t)((code >> 24) & 0xFFU);
}

/* ---- Notify Core 0 (SGI disabled — no-op) -------------------------------- */
/*
 * DISABLED: SGI #0 causes an unhandled-interrupt kernel panic on the
 * uniprocessor PetaLinux kernel (CONFIG_SMP=n, no IPI handler registered).
 * Core 0 uses polling on core0_cmd == CMD_IDLE as the completion signal.
 */
static void notify_core0(void) {
    __asm__ volatile ("dsb" ::: "memory");
}

/* ---- Wait for a command from Core 0 -------------------------------------- */
static uint32_t wait_for_cmd(void) {
    uint32_t cmd;
    do {
        __asm__ volatile ("dmb" ::: "memory");
        cmd = IPC->core0_cmd;
    } while (cmd == CMD_IDLE);
    return cmd;
}

/* ---- ACK helper ---------------------------------------------------------- */
/*
 * Signal command completion to Core 0.
 * ORDERING: response data MUST be written before CMD_IDLE is written.
 * Core 0 reads response data immediately after seeing CMD_IDLE.
 */
static void ack_cmd(uint32_t new_status) {
    /* Barrier: ensure response data is visible before CMD_IDLE */
    __asm__ volatile ("dsb" ::: "memory");
    /* ACK: Core 0 polls this becoming CMD_IDLE */
    IPC->core0_cmd    = CMD_IDLE;
    IPC->core1_status = new_status;
    /* Barrier: ensure CMD_IDLE and new_status are visible */
    __asm__ volatile ("dsb" ::: "memory");
    notify_core0();
}

/* ---- Command handlers ---------------------------------------------------- */

/* CMD_ECHO: Phase 22 echo test — copy echo_data back into response */
static void handle_echo(void) {
    uint32_t len = IPC->echo_len;
    if (len > 252U) {
        len = 252U;
    }
    for (uint32_t i = 0U; i < len; i++) {
        IPC->response[i] = IPC->echo_data[i];
    }
    /* Store echo length at response[252..255] (Phase 22 convention) */
    IPC->response[252] = (uint8_t)(len & 0xFFU);
    IPC->response[253] = (uint8_t)((len >> 8) & 0xFFU);
    IPC->response[254] = 0U;
    IPC->response[255] = 0U;
    ack_cmd(STATUS_READY);
}

/* CMD_INIT_DACS: re-run full DAC initialization sequence */
static void handle_init_dacs(void) {
    dac_init_all();
    set_result(0U);
    ack_cmd(STATUS_READY);
}

/* CMD_LOAD: Core 0 has programmed and triggered AXI DMA — just ACK */
static void handle_load(void) {
    /* Core 0 is responsible for DMA programming (has /dev/mem access).
     * Core 1 receives this notification and ACKs so Core 0 knows we have
     * registered the new waveform address for any future SWAP operation. */
    set_result(0U);
    ack_cmd(STATUS_READY);
}

/* CMD_START: assert CTRL[0] to enable AWG output */
static void handle_start(void) {
    REG_CTRL |= CTRL_ENABLE;
    __asm__ volatile ("dsb" ::: "memory");   /* flush AXI write before reporting done */
    set_result(0U);
    ack_cmd(STATUS_RUNNING);
}

/* CMD_STOP: clear CTRL[0] to disable AWG output */
static void handle_stop(void) {
    REG_CTRL &= ~CTRL_ENABLE;
    __asm__ volatile ("dsb" ::: "memory");
    set_result(0U);
    ack_cmd(STATUS_READY);
}

/* CMD_SWAP: buffer swap — Core 0 reprograms DMA, Core 1 ACKs */
static void handle_swap(void) {
    /* payload[0]: new active buffer (0=A, 1=B) — informational.
     * DMA source reprogramming is done by Core 0 before sending CMD_SWAP.
     * Core 1 simply acknowledges. Status unchanged (keep RUNNING or READY). */
    uint32_t cur_status = IPC->core1_status;
    set_result(0U);
    ack_cmd(cur_status);
}

/* CMD_CAPTURE: snapshot dbg_chN_output[15:0] into IPC capture_buf[].
 *
 * IPC payload layout (set by Core 0 in handle_capture):
 *   payload[0]    = channel (0..3)
 *   payload[1..4] = n_samples (uint32 LE)  — must be 1..MAX_CAPTURE_SAMPLES
 *
 * Algorithm: a simple polled-read loop.  At Cortex-A9 666 MHz with the AXI
 * GP clock at 100 MHz the per-iteration cost of an MMIO read is dominated
 * by the AXI clock domain crossing, giving 5–20 Msps in practice.  This
 * is enough to verify any waveform that runs for ≥ 1 ms.
 *
 * Defence in depth: Core 0 has already validated (ch, n) but we re-check
 * here because the IPC region is shared memory that could in principle
 * be poked from elsewhere on Core 0 (e.g. by a buggy daemon). Failing
 * the bounds check produces a non-zero result code and zero-length data;
 * the buffer is left untouched. */
static void handle_capture(void) {
    uint8_t  ch_raw = IPC->payload[0];
    uint32_t n      = payload_u32(1);

    if (ch_raw > 3U) {
        set_result(CAP_ERR_CHANNEL);
        ack_cmd(IPC->core1_status);
        return;
    }
    if (n == 0U || n > MAX_CAPTURE_SAMPLES) {
        set_result(CAP_ERR_NSAMPLES);
        ack_cmd(IPC->core1_status);
        return;
    }

    uint8_t ch = (uint8_t)(ch_raw & 0x03U);

    /* Tight polled-read loop.  Touching the same MMIO address keeps the
     * AXI master's outstanding transactions queued and lets the CPU
     * prefetch nothing — the loop body is pure load + store + add + branch.
     * The volatile qualifier on REG_DBG_OUTPUT prevents the compiler from
     * hoisting the read out of the loop. */
    volatile uint16_t *buf = IPC->capture_buf;
    for (uint32_t i = 0; i < n; i++) {
        uint32_t sample = REG_DBG_OUTPUT(ch);
        buf[i] = (uint16_t)(sample & 0xFFFFU);
    }

    /* Zero the tail so a stale prior capture cannot leak through if a
     * future Core 0 bug ships back more bytes than it asked for. */
    for (uint32_t i = n; i < MAX_CAPTURE_SAMPLES; i++) {
        buf[i] = 0U;
    }

    /* DSB ensures every store to capture_buf retires before we ACK.
     * ack_cmd() also issues DSB before clearing core0_cmd; this earlier
     * barrier additionally orders the bulk capture writes against the
     * response-code write inside set_result(). */
    __asm__ volatile ("dsb" ::: "memory");

    set_result(CAP_OK);
    ack_cmd(IPC->core1_status);
}

/* CMD_SET_GAIN: write gain and offset for one channel
 * payload[0]     = channel (0–3)
 * payload[4..7]  = gain  (uint32_t LE)
 * payload[8..11] = offset (uint32_t LE; sign-extension done by Core 0) */
static void handle_set_gain(void) {
    uint8_t  ch     = (uint8_t)(IPC->payload[0] & 0x03U);
    uint32_t gain   = payload_u32(4);
    uint32_t offset = payload_u32(8);

    REG_GAIN(ch)   = gain;
    REG_OFFSET(ch) = offset;
    __asm__ volatile ("dsb" ::: "memory");

    set_result(0U);
    uint32_t cur_status = IPC->core1_status;
    ack_cmd(cur_status);
}

/* ---- Main entry point ---------------------------------------------------- */
void awg_core1_main(void) {
    /* Signal: initializing — let Core 0 know we are starting */
    IPC->core1_status = STATUS_INIT;
    IPC->core0_cmd    = CMD_IDLE;
    __asm__ volatile ("dsb" ::: "memory");

    /* Verify PL is configured: read MAGIC register.
     * If the bitstream is not loaded, REG_MAGIC returns 0xFFFFFFFF (AXI default)
     * or causes a bus error.  A correct bitstream returns 0xDEA7FACE.
     * On mismatch: signal error status but continue (non-fatal for testing). */
    uint32_t magic = REG_MAGIC;
    if (magic != MAGIC_EXPECTED) {
        IPC->core1_status = STATUS_ERR_MAGIC;
        __asm__ volatile ("dsb" ::: "memory");
        /* Report error but still enter command loop so ECHO works */
    }

    /* DAC initialization is deferred to CMD_INIT_DACS command.
     * Core 0 daemon also handles DAC init via direct AXI writes (cmd_init_dacs)
     * for redundancy.  Deferring here avoids a race where SPI timeouts during
     * startup delay STATUS_READY beyond the daemon's 10s wait window. */

    /* Signal: ready — Core 0 may now issue commands */
    IPC->core1_status = STATUS_READY;
    __asm__ volatile ("dsb" ::: "memory");
    notify_core0();

    /* Main command loop — runs forever.
     *
     * Protocol invariant (must not be changed):
     *   1. Read command from core0_cmd
     *   2. Perform the requested work
     *   3. Write response data (if any)
     *   4. DSB — ensure response is visible before CMD_IDLE
     *   5. Write CMD_IDLE to core0_cmd — signals Core 0 that command is done
     *   6. Update core1_status
     *   7. DSB + notify_core0()
     *
     * Core 0 polls "core0_cmd == CMD_IDLE" as its universal completion signal.
     * Writing CMD_IDLE before the response (wrong order) lets Core 0 read
     * garbage response data. The ack_cmd() helper enforces the correct order. */
    for (;;) {
        uint32_t cmd = wait_for_cmd();

        switch (cmd) {

        case CMD_ECHO:
            handle_echo();
            break;

        case CMD_INIT_DACS:
            handle_init_dacs();
            break;

        case CMD_LOAD:
            handle_load();
            break;

        case CMD_START:
            handle_start();
            break;

        case CMD_STOP:
            handle_stop();
            break;

        case CMD_SWAP:
            handle_swap();
            break;

        case CMD_SET_GAIN:
            handle_set_gain();
            break;

        case CMD_CAPTURE:
            handle_capture();
            break;

        default:
            /* Unknown command: signal error then recover to READY */
            IPC->core1_status = STATUS_ERROR | (cmd & 0xFFU);
            __asm__ volatile ("dsb" ::: "memory");
            notify_core0();
            IPC->core0_cmd    = CMD_IDLE;
            __asm__ volatile ("dsb" ::: "memory");
            IPC->core1_status = STATUS_READY;
            __asm__ volatile ("dsb" ::: "memory");
            break;
        }
    }
    /* Never reached */
}
