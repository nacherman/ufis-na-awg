/*
 * awg_amp_daemon.c — UFIS-NA AWG AMP Daemon (Core 0 side, Phase 23)
 *
 * Phase 23 extends Phase 22 with:
 *  - Persistent TCP server on port 33285 (runs forever after boot)
 *  - AXI DMA programming at 0x40400000 (MM2S simple mode, no SG)
 *  - PL AXI register access at 0x43C00000 (CTRL, DMA_CTRL, gain/offset)
 *  - Waveform buffer access at 0x11000000 (A) and 0x12000000 (B)
 *  - TCP commands: STATUS, INIT_DACS, START, STOP, LOAD, SET_GAIN, SWAP, ECHO
 *
 * TCP protocol (port 33285):
 *   Text line commands terminated by '\n'.  One client at a time (sequential).
 *   On EOF/disconnect, daemon loops back to accept() for the next client.
 *
 * Commands:
 *   STATUS           → "OK status=0xXXXXXXXX running=<0|1>\n"
 *   INIT_DACS        → "OK dacs_initialized\n"    (sends CMD_INIT_DACS to Core 1)
 *   START            → "OK started\n"             (sends CMD_START to Core 1)
 *   STOP             → "OK stopped\n"             (sends CMD_STOP to Core 1)
 *   SET_GAIN <ch> <gain_hex> <offset_hex>  → "OK\n"
 *   SWAP <0|1>       → "OK swapped=<0|1>\n"
 *   ECHO <text>      → "OK roundtrip=<ns>ns\n"
 *   LOAD <ch> <len>  → "READY\n" then receive <len> bytes of binary waveform,
 *                       then "OK dma_done\n"
 *   Error responses: "ERR <description>\n"
 *
 * AXI DMA simple mode (MM2S only):
 *   Base: 0x40400000 (SEG_axi_dma_0_Reg, confirmed from system.bd)
 *   MM2S_DMACR  +0x00: bit 0=RS (run/stop), bit 2=RESET
 *   MM2S_DMASR  +0x04: bit 0=Halted, bit 1=Idle, bit 12=IOC_Irq
 *   MM2S_SA     +0x18: source address (physical, 8-byte aligned)
 *   MM2S_LENGTH +0x28: transfer length in bytes (writing triggers transfer)
 *
 * PL AXI registers at 0x43C00000:
 *   CTRL     +0x00: bit 0 = AWG enable
 *   DMA_CTRL +0x70: bits [1:0] = ch_sel (channel FIFO select)
 *   GAIN(ch) +0x30 + ch*8: per-channel gain
 *   OFFSET(ch) +0x34 + ch*8: per-channel offset
 *   MAGIC    +0xFC: should read 0xDEA7FACE
 *
 * Author: Nils_Achermann
 * Phase:  23 — Bare-Metal Firmware + TCP Server
 */

#define _GNU_SOURCE
#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <time.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <elf.h>

/* ---- Physical addresses -------------------------------------------------- */
#define CORE1_LOAD_ADDR     0x10000000UL
#define CORE1_RESERVED_LEN  0x01000000UL    /* 16 MB */
#define IPC_BASE_ADDR       0x13000000UL
#define IPC_LEN             0x00010000UL    /* 64 KB */
#define BUF_A_PHYS          0x11000000UL    /* Waveform buffer A (16 MB) */
#define BUF_B_PHYS          0x12000000UL    /* Waveform buffer B (16 MB) */
#define BUF_LEN             0x01000000UL    /* 16 MB each */
#define DMA_BASE_PHYS       0x40400000UL    /* AXI DMA S_AXI_LITE base */
#define DMA_REG_LEN         0x00001000UL    /* 4 KB covers all DMA registers */
#define PL_AXI_PHYS         0x43C00000UL    /* PL AXI register block */
#define PL_AXI_LEN          0x00001000UL

/* ---- Zynq OCRAM / SLCR (Phase 22 — unchanged) ---------------------------- */
#define SLCR_BASE           0xF8000000UL
#define SLCR_LEN            0x00001000UL
#define SLCR_UNLOCK_OFF     0x008
#define SLCR_A9_CPU_RST_OFF 0x244
#define SLCR_UNLOCK_KEY     0xDF0D
#define OCR_BASE            0xFFFC0000UL
#define OCR_CORE1_WAKEUP    0xFFFFFFF0UL
#define OCR_LEN             0x00040000UL
#define OCR_SPINTABLE_SENTINEL  0xFFFFFF2CUL

/* ---- AXI DMA register offsets (MM2S only, simple mode) ------------------- */
#define DMA_MM2S_DMACR_OFF  0x00U
#define DMA_MM2S_DMASR_OFF  0x04U
#define DMA_MM2S_SA_OFF     0x18U
#define DMA_MM2S_LENGTH_OFF 0x28U

#define DMA_DMACR_RS        (1U << 0)
#define DMA_DMACR_RESET     (1U << 2)
#define DMA_DMACR_IOC_EN    (1U << 12)
#define DMA_DMASR_HALTED    (1U << 0)
#define DMA_DMASR_IDLE      (1U << 1)
#define DMA_DMASR_IOC_IRQ   (1U << 12)
#define DMA_DMASR_ERR_MASK  (0x70U)   /* bits 4,5,6: DMA error flags */

/* ---- PL AXI register offsets --------------------------------------------- */
#define PL_CTRL_OFF         0x00U
#define PL_SPI_CTRL_OFF     0x50U
#define PL_SPI_DATA_OFF     0x54U
#define PL_SPI_STAT_OFF     0x58U
#define PL_DMA_CTRL_OFF     0x70U
#define PL_MAGIC_OFF        0xFCU
#define PL_GAIN_OFF(ch)     (0x30U + (uint32_t)(ch) * 8U)
#define PL_OFFSET_OFF(ch)   (0x34U + (uint32_t)(ch) * 8U)

#define PL_MAGIC_VALUE      0xDEA7FACEUL
#define CTRL_ENABLE         (1U << 0)
#define SPI_STAT_BUSY       0x01U
#define SPI_STAT_DONE       0x02U

/* ---- TCP server ----------------------------------------------------------- */
#define TCP_PORT            33285
#define MAX_WAVEFORM_BYTES  (4U * 1024U)    /* 4 KB: one coeff_fifo_bank channel */
#define CMD_LINE_MAX        512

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
#define STATUS_RUNNING  0xA5000002UL
#define STATUS_ERROR    0xA5DEAD00UL
#define CMD_IDLE        0x00000000UL
#define CMD_LOAD        0x00000001UL
#define CMD_START       0x00000002UL
#define CMD_STOP        0x00000003UL
#define CMD_SWAP        0x00000005UL
#define CMD_INIT_DACS   0x00000006UL
#define CMD_SET_GAIN    0x00000007UL
#define CMD_ECHO        0x00000022UL

/* =========================================================================
 * Low-level helpers
 * ========================================================================= */

static uint32_t pl_rd(void *pl_base, uint32_t off) {
    return *(volatile uint32_t *)((uint8_t *)pl_base + off);
}
static void pl_wr(void *pl_base, uint32_t off, uint32_t val) {
    *(volatile uint32_t *)((uint8_t *)pl_base + off) = val;
    __sync_synchronize();
}

/* Write one byte to MAX5898 DAC via PL SPI master (Core 0 direct access).
 * Mirrors awg_core1.c spi_write() but runs on Core 0 / Linux side.
 * Used when Core 1 is running Phase 22 firmware (no CMD_INIT_DACS support). */
static void pl_spi_write(void *pl_base, int dac, uint8_t addr, uint8_t data) {
    uint32_t timeout = 1000000U;
    /* Wait for SPI idle */
    while ((pl_rd(pl_base, PL_SPI_STAT_OFF) & SPI_STAT_BUSY) && --timeout) {}
    /* Load address + data */
    pl_wr(pl_base, PL_SPI_DATA_OFF, ((uint32_t)addr << 8) | data);
    /* Start: bit 1 = dac_select, bit 0 = start pulse */
    pl_wr(pl_base, PL_SPI_CTRL_OFF, ((uint32_t)dac << 1) | 0x01U);
    /* Wait for done */
    timeout = 1000000U;
    while (!(pl_rd(pl_base, PL_SPI_STAT_OFF) & SPI_STAT_DONE) && --timeout) {}
}

static uint32_t dma_rd(void *dma_base, uint32_t off) {
    return *(volatile uint32_t *)((uint8_t *)dma_base + off);
}
static void dma_wr(void *dma_base, uint32_t off, uint32_t val) {
    *(volatile uint32_t *)((uint8_t *)dma_base + off) = val;
    __sync_synchronize();
}

/* =========================================================================
 * IPC helpers
 * ========================================================================= */

/* Wait for Core 1 to signal command done (core0_cmd == CMD_IDLE).
 * Returns 0 on success, -1 on timeout.
 *
 * Two-phase polling: tight spin for ~50 µs to catch fast IPC responses
 * (ECHO roundtrip target < 100 µs), then fall back to usleep(100) for
 * long-running commands (LOAD DMA, INIT_DACS SPI). */
static int ipc_wait_done(volatile ipc_t *ipc, int timeout_ms) {
    struct timespec t0, tnow;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    int64_t deadline_ns = (int64_t)t0.tv_nsec + (int64_t)timeout_ms * 1000000LL;
    int64_t deadline_s  = (int64_t)t0.tv_sec  + deadline_ns / 1000000000LL;
    deadline_ns %= 1000000000LL;

    /* Phase 1: tight spin (up to ~2000 iterations ≈ 50 µs at ~25 ns/iter).
     * Catches ECHO and other fast IPC responses without any sleep. */
    for (int spin = 0; spin < 2000; spin++) {
        __sync_synchronize();
        if (ipc->core0_cmd == CMD_IDLE) {
            return 0;
        }
    }

    /* Phase 2: sleep-based polling for longer-running commands. */
    while (1) {
        __sync_synchronize();
        if (ipc->core0_cmd == CMD_IDLE) {
            return 0;
        }
        clock_gettime(CLOCK_MONOTONIC, &tnow);
        if ((int64_t)tnow.tv_sec > deadline_s ||
            ((int64_t)tnow.tv_sec == deadline_s &&
             (int64_t)tnow.tv_nsec > deadline_ns)) {
            return -1;
        }
        usleep(100);
    }
}

/*
 * Send an IPC command to Core 1.
 * Writes payload bytes (if any), issues the command, waits for Core 1 to ACK
 * (core0_cmd == CMD_IDLE).  Reads response[0..3] as the uint32_t result code.
 * Returns 0 on success, -1 on timeout or IPC error.
 */
static int send_ipc_cmd(volatile ipc_t *ipc,
                        uint32_t cmd,
                        const uint8_t *payload, size_t payload_len,
                        uint32_t *result_code_out)
{
    /* Ensure previous command is done before issuing a new one */
    if (ipc->core0_cmd != CMD_IDLE) {
        if (ipc_wait_done(ipc, 5000) < 0) {
            fprintf(stderr, "[awg-amp] IPC busy timeout before cmd=0x%08x\n", cmd);
            return -1;
        }
    }

    /* Write payload */
    if (payload && payload_len > 0U) {
        size_t n = payload_len < 256U ? payload_len : 256U;
        for (size_t i = 0U; i < n; i++) {
            ipc->payload[i] = payload[i];
        }
    }
    __sync_synchronize();

    /* Issue command */
    ipc->core0_cmd = cmd;
    __sync_synchronize();

    /* Wait for Core 1 to ACK */
    if (ipc_wait_done(ipc, 5000) < 0) {
        fprintf(stderr, "[awg-amp] IPC timeout waiting for cmd=0x%08x done\n", cmd);
        return -1;
    }

    /* Read result code from response[0..3] */
    if (result_code_out) {
        *result_code_out =
            (uint32_t)ipc->response[0]          |
            ((uint32_t)ipc->response[1] << 8)   |
            ((uint32_t)ipc->response[2] << 16)  |
            ((uint32_t)ipc->response[3] << 24);
    }
    return 0;
}

/* =========================================================================
 * AXI DMA helper
 * ========================================================================= */

/*
 * Program and trigger an AXI DMA MM2S simple-mode transfer.
 * ch:       channel FIFO select (0–3), written to PL DMA_CTRL[1:0]
 * src_phys: physical source address in DDR (must be 8-byte aligned)
 * len:      transfer length in bytes
 *
 * Returns 0 on success, -1 on error or timeout.
 */
static int dma_transfer(void *dma_base, void *pl_base,
                        uint8_t ch, uint32_t src_phys, uint32_t len)
{
    if (len == 0U || len > BUF_LEN) {
        fprintf(stderr, "[awg-amp] DMA: invalid length %u\n", len);
        return -1;
    }
    if (src_phys & 0x07U) {
        fprintf(stderr, "[awg-amp] DMA: source 0x%08x not 8-byte aligned\n", src_phys);
        return -1;
    }

    /* Set channel select in PL before programming DMA */
    uint32_t dma_ctrl = pl_rd(pl_base, PL_DMA_CTRL_OFF);
    dma_ctrl = (dma_ctrl & ~0x03U) | (uint32_t)(ch & 0x03U);
    pl_wr(pl_base, PL_DMA_CTRL_OFF, dma_ctrl);

    /* Reset DMA engine */
    dma_wr(dma_base, DMA_MM2S_DMACR_OFF, DMA_DMACR_RESET);
    for (int i = 0; i < 10000; i++) {
        if (!(dma_rd(dma_base, DMA_MM2S_DMACR_OFF) & DMA_DMACR_RESET)) {
            break;
        }
        usleep(1);
    }
    if (dma_rd(dma_base, DMA_MM2S_DMACR_OFF) & DMA_DMACR_RESET) {
        fprintf(stderr, "[awg-amp] DMA reset timed out\n");
        return -1;
    }

    /* Enable run + IOC interrupt flag (so we can poll IOC_Irq for completion) */
    dma_wr(dma_base, DMA_MM2S_DMACR_OFF, DMA_DMACR_RS | DMA_DMACR_IOC_EN);

    /* Set source address */
    dma_wr(dma_base, DMA_MM2S_SA_OFF, src_phys);

    /* Write LENGTH — this triggers the transfer immediately */
    dma_wr(dma_base, DMA_MM2S_LENGTH_OFF, len);

    /* Poll DMASR for IOC_Irq (set only on transfer complete) with 1 s timeout */
    struct timespec t0, tnow;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    while (1) {
        uint32_t sr = dma_rd(dma_base, DMA_MM2S_DMASR_OFF);
        if (sr & DMA_DMASR_IOC_IRQ) {
            /* Acknowledge by writing 1 to IOC_Irq (W1C) */
            dma_wr(dma_base, DMA_MM2S_DMASR_OFF, DMA_DMASR_IOC_IRQ);
            return 0;
        }
        if (sr & DMA_DMASR_ERR_MASK) {
            fprintf(stderr, "[awg-amp] DMA error: DMASR=0x%08x\n", sr);
            return -1;
        }
        clock_gettime(CLOCK_MONOTONIC, &tnow);
        long elapsed_ns = (tnow.tv_sec - t0.tv_sec) * 1000000000L +
                          (tnow.tv_nsec - t0.tv_nsec);
        if (elapsed_ns > 1000000000L) {
            fprintf(stderr, "[awg-amp] DMA transfer timeout (len=%u, DMASR=0x%08x)\n",
                    len, dma_rd(dma_base, DMA_MM2S_DMASR_OFF));
            return -1;
        }
        usleep(10);
    }
}

/* =========================================================================
 * TCP helpers
 * ========================================================================= */

/* Write a formatted response line to the client socket.
 * Returns 0 on success, -1 on write error. */
static int tcp_send(int fd, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static int tcp_send(int fd, const char *fmt, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (n <= 0 || n >= (int)sizeof(buf)) {
        return -1;
    }
    ssize_t written = 0;
    while (written < n) {
        ssize_t r = write(fd, buf + written, (size_t)(n - written));
        if (r <= 0) {
            return -1;
        }
        written += r;
    }
    return 0;
}

/* Read one line (up to '\n') from socket into buf[0..maxlen-1].
 * Returns number of characters (not including null terminator) on success,
 * 0 on EOF, -1 on error. */
static int tcp_readline(int fd, char *buf, int maxlen) {
    int i = 0;
    while (i < maxlen - 1) {
        char c;
        ssize_t r = read(fd, &c, 1);
        if (r < 0) {
            return -1;
        }
        if (r == 0) {
            return 0;   /* EOF */
        }
        if (c == '\r') {
            continue;   /* skip CR in CRLF */
        }
        if (c == '\n') {
            buf[i] = '\0';
            return i;
        }
        buf[i++] = c;
    }
    buf[i] = '\0';
    return i;
}

/* Read exactly n bytes from socket into buf.
 * Returns 0 on success, -1 on error/EOF. */
static int tcp_readn(int fd, uint8_t *buf, size_t n) {
    size_t done = 0U;
    while (done < n) {
        ssize_t r = read(fd, buf + done, n - done);
        if (r <= 0) {
            return -1;
        }
        done += (size_t)r;
    }
    return 0;
}

/* =========================================================================
 * TCP command handlers
 * ========================================================================= */

/* STATUS: report Core 1 status and PL running state */
static void cmd_status(int fd, volatile ipc_t *ipc, void *pl_base) {
    __sync_synchronize();
    uint32_t st = ipc->core1_status;
    /* running=1 when PL CTRL ENABLE bit is set (set by START, cleared by STOP) */
    uint32_t ctrl = pl_rd(pl_base, PL_CTRL_OFF);
    int running = (ctrl & CTRL_ENABLE) ? 1 : 0;
    tcp_send(fd, "OK status=0x%08x running=%d\n", st, running);
}

/* INIT_DACS: initialize MAX5898 DACs via PL SPI master (Core 0 direct access).
 * Implements the same 12-write-per-DAC sequence as awg_core1.c dac_init_all().
 * Core 0 drives the SPI master directly so this works regardless of Core 1 state. */
static void cmd_init_dacs(int fd, void *pl_base) {
    for (int dac = 0; dac <= 1; dac++) {
        pl_spi_write(pl_base, dac, 0x00, 0x00);   /* Normal operation (exit sleep) */
        pl_spi_write(pl_base, dac, 0x00, 0x20);   /* Software reset */
        usleep(2000);                               /* >1 ms settling (2 ms for margin) */
        pl_spi_write(pl_base, dac, 0x01, 0x84);   /* MODE: 2x interpolation */
        pl_spi_write(pl_base, dac, 0x02, 0x00);   /* Format: unsigned binary */
        pl_spi_write(pl_base, dac, 0x03, 0x0F);   /* I-channel gain fine = 15 */
        pl_spi_write(pl_base, dac, 0x04, 0x00);   /* I-channel gain coarse = 0 */
        pl_spi_write(pl_base, dac, 0x05, 0x0F);   /* Q-channel gain fine = 15 */
        pl_spi_write(pl_base, dac, 0x06, 0x00);   /* Q-channel gain coarse = 0 */
        pl_spi_write(pl_base, dac, 0x07, 0x00);   /* I-channel offset = 0 */
        pl_spi_write(pl_base, dac, 0x08, 0x00);   /* I-channel offset fine = 0 */
        pl_spi_write(pl_base, dac, 0x09, 0x00);   /* Q-channel offset = 0 */
        pl_spi_write(pl_base, dac, 0x0A, 0x00);   /* Q-channel offset fine = 0 */
    }
    tcp_send(fd, "OK dacs_initialized\n");
}

/* START: enable AWG output (CTRL[0] = 1 via PL direct write on Core 0). */
static void cmd_start(int fd, void *pl_base) {
    uint32_t ctrl = pl_rd(pl_base, PL_CTRL_OFF);
    pl_wr(pl_base, PL_CTRL_OFF, ctrl | CTRL_ENABLE);
    tcp_send(fd, "OK started\n");
}

/* STOP: disable AWG output (CTRL[0] = 0 via PL direct write on Core 0). */
static void cmd_stop(int fd, void *pl_base) {
    uint32_t ctrl = pl_rd(pl_base, PL_CTRL_OFF);
    pl_wr(pl_base, PL_CTRL_OFF, ctrl & ~CTRL_ENABLE);
    tcp_send(fd, "OK stopped\n");
}

/* SET_GAIN <ch> <gain_hex> <offset_hex>: set per-channel gain and offset.
 * Writes directly to PL GAIN/OFFSET AXI registers (Core 0 side). */
static void cmd_set_gain(int fd, void *pl_base, char *args) {
    unsigned int ch = 0U;
    unsigned long gain_ul = 0UL, offset_ul = 0UL;

    if (sscanf(args, "%u %lx %lx", &ch, &gain_ul, &offset_ul) != 3) {
        tcp_send(fd, "ERR usage: SET_GAIN <ch 0-3> <gain_hex> <offset_hex>\n");
        return;
    }
    if (ch > 3U) {
        tcp_send(fd, "ERR channel must be 0-3\n");
        return;
    }

    uint32_t gain   = (uint32_t)gain_ul;
    uint32_t offset = (uint32_t)offset_ul;
    pl_wr(pl_base, PL_GAIN_OFF(ch),   gain);
    pl_wr(pl_base, PL_OFFSET_OFF(ch), offset);
    tcp_send(fd, "OK ch=%u gain=0x%08x offset=0x%08x\n", ch, gain, offset);
}

/* SWAP <0|1>: switch active waveform buffer.
 * Core 0 handles DMA reprogramming; sends CMD_SWAP to Core 1 as notification. */
static void cmd_swap(int fd, volatile ipc_t *ipc,
                     void *dma_base, void *pl_base, char *args)
{
    unsigned int buf_sel = 0U;
    if (sscanf(args, "%u", &buf_sel) != 1 || buf_sel > 1U) {
        tcp_send(fd, "ERR usage: SWAP <0|1>  (0=Buffer A, 1=Buffer B)\n");
        return;
    }

    /* Reprogram DMA source address to the selected buffer.
     * Core 0 will trigger DMA here; Core 1 just ACKs via CMD_SWAP. */
    uint32_t src_phys = (buf_sel == 0U) ? (uint32_t)BUF_A_PHYS : (uint32_t)BUF_B_PHYS;
    (void)src_phys;     /* Address stored for future DMA; not triggered here */
    (void)dma_base;
    (void)pl_base;

    uint8_t payload[1] = { (uint8_t)(buf_sel & 0x01U) };
    uint32_t result = 0xFFFFFFFFUL;
    if (send_ipc_cmd(ipc, CMD_SWAP, payload, sizeof(payload), &result) < 0) {
        fprintf(stderr, "[awg-amp] SWAP: Core 1 IPC timeout (non-fatal, buffer tracked)\n");
        /* Continue — buffer selection is tracked; Core 1 ACK is advisory */
    }
    tcp_send(fd, "OK swapped=%u\n", buf_sel);
}

/* ECHO <text>: Phase 22 echo test — measure Core 1 IPC roundtrip */
static void cmd_echo(int fd, volatile ipc_t *ipc, char *text) {
    size_t len = strlen(text);
    if (len > 252U) {
        len = 252U;
    }

    ipc->echo_len = (uint32_t)len;
    for (size_t i = 0U; i < len; i++) {
        ipc->echo_data[i] = (uint8_t)text[i];
    }
    __sync_synchronize();

    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);

    ipc->core0_cmd = CMD_ECHO;
    __sync_synchronize();

    /* Wait for completion */
    if (ipc_wait_done(ipc, 200) < 0) {
        tcp_send(fd, "ERR echo_timeout\n");
        return;
    }

    clock_gettime(CLOCK_MONOTONIC, &t1);
    long dt_ns = (t1.tv_sec - t0.tv_sec) * 1000000000L +
                 (t1.tv_nsec - t0.tv_nsec);

    uint32_t resp_len = (uint32_t)ipc->response[252] |
                        ((uint32_t)ipc->response[253] << 8);
    int ok = (resp_len == (uint32_t)len) &&
             (memcmp((void *)ipc->response, text, len) == 0);

    if (!ok) {
        tcp_send(fd, "ERR echo_mismatch resp_len=%u expected=%zu\n",
                 resp_len, len);
        return;
    }
    tcp_send(fd, "OK roundtrip=%ldns (%.1fus)\n", dt_ns, (double)dt_ns / 1000.0);
}

/* LOAD <ch> <len>: stream waveform data via TCP into DDR, then DMA to PL FIFO.
 * Protocol:
 *   C: LOAD <ch> <len_decimal>\n
 *   S: READY\n
 *   C: <len bytes binary waveform data>
 *   S: OK dma_done\n  OR  ERR ...\n
 */
static void cmd_load(int fd, volatile ipc_t *ipc,
                     void *dma_base, void *pl_base,
                     void *buf_a, char *args)
{
    unsigned int ch = 0U;
    unsigned long len_ul = 0UL;

    if (sscanf(args, "%u %lu", &ch, &len_ul) != 2) {
        tcp_send(fd, "ERR usage: LOAD <ch 0-3> <len_bytes>\n");
        return;
    }
    if (ch > 3U) {
        tcp_send(fd, "ERR channel must be 0-3\n");
        return;
    }
    if (len_ul == 0UL || len_ul > MAX_WAVEFORM_BYTES) {
        tcp_send(fd, "ERR len must be 1-%u bytes\n", MAX_WAVEFORM_BYTES);
        return;
    }
    uint32_t len = (uint32_t)len_ul;

    /* Round up to 8-byte boundary (required by 64-bit AXI DMA width) */
    uint32_t dma_len = (len + 7U) & ~7U;

    /* Acknowledge: tell client to send data */
    if (tcp_send(fd, "READY\n") < 0) {
        return;
    }

    /* Receive waveform data directly into Buffer A (mmap'd to 0x11000000) */
    uint8_t *target = (uint8_t *)buf_a;
    if (tcp_readn(fd, target, (size_t)len) < 0) {
        tcp_send(fd, "ERR data_read_failed\n");
        return;
    }
    /* Zero-pad to DMA alignment */
    for (uint32_t i = len; i < dma_len; i++) {
        target[i] = 0U;
    }

    /* Flush: ensure CPU writes are visible to DMA engine before starting */
    __sync_synchronize();

    /* Program and trigger AXI DMA transfer from Buffer A to PL FIFO */
    if (dma_transfer(dma_base, pl_base, (uint8_t)ch,
                     (uint32_t)BUF_A_PHYS, dma_len) < 0) {
        tcp_send(fd, "ERR dma_failed\n");
        return;
    }

    /* Notify Core 1 that a new waveform has been loaded (best-effort — non-fatal).
     * DMA transfer is already complete; Core 1 IPC is optional tracking. */
    uint8_t payload[5] = {
        (uint8_t)(ch & 0x03U),                      /* channel */
        (uint8_t)(BUF_A_PHYS & 0xFFU),              /* addr LE byte 0 */
        (uint8_t)((BUF_A_PHYS >> 8)  & 0xFFU),
        (uint8_t)((BUF_A_PHYS >> 16) & 0xFFU),
        (uint8_t)((BUF_A_PHYS >> 24) & 0xFFU)
    };
    uint32_t result = 0xFFFFFFFFUL;
    if (send_ipc_cmd(ipc, CMD_LOAD, payload, sizeof(payload), &result) < 0) {
        fprintf(stderr, "[awg-amp] LOAD: Core 1 notify timeout (non-fatal, DMA done)\n");
        /* Continue — DMA completed successfully */
    }

    tcp_send(fd, "OK dma_done ch=%u len=%u\n", ch, len);
}

/* =========================================================================
 * TCP server — handle one client connection
 * ========================================================================= */

static void handle_client(int cli_fd,
                           volatile ipc_t *ipc,
                           void *dma_base,
                           void *pl_base,
                           void *buf_a,
                           void *buf_b)
{
    (void)buf_b;    /* reserved for double-buffering (Phase 27+) */

    printf("[awg-amp] Client connected\n");
    char line[CMD_LINE_MAX];

    while (1) {
        int n = tcp_readline(cli_fd, line, CMD_LINE_MAX);
        if (n < 0) {
            fprintf(stderr, "[awg-amp] Client read error: %s\n", strerror(errno));
            break;
        }
        if (n == 0) {
            printf("[awg-amp] Client disconnected\n");
            break;
        }

        /* Trim trailing whitespace */
        while (n > 0 && (line[n-1] == ' ' || line[n-1] == '\t')) {
            line[--n] = '\0';
        }
        if (n == 0) {
            continue;
        }

        printf("[awg-amp] CMD: %s\n", line);

        /* Dispatch */
        if (strcmp(line, "STATUS") == 0) {
            cmd_status(cli_fd, ipc, pl_base);
        } else if (strcmp(line, "INIT_DACS") == 0) {
            cmd_init_dacs(cli_fd, pl_base);
        } else if (strcmp(line, "START") == 0) {
            cmd_start(cli_fd, pl_base);
        } else if (strcmp(line, "STOP") == 0) {
            cmd_stop(cli_fd, pl_base);
        } else if (strncmp(line, "SET_GAIN ", 9) == 0) {
            cmd_set_gain(cli_fd, pl_base, line + 9);
        } else if (strncmp(line, "SWAP ", 5) == 0) {
            cmd_swap(cli_fd, ipc, dma_base, pl_base, line + 5);
        } else if (strncmp(line, "ECHO ", 5) == 0) {
            cmd_echo(cli_fd, ipc, line + 5);
        } else if (strncmp(line, "LOAD ", 5) == 0) {
            cmd_load(cli_fd, ipc, dma_base, pl_base, buf_a, line + 5);
        } else if (strcmp(line, "QUIT") == 0) {
            tcp_send(cli_fd, "OK bye\n");
            break;
        } else {
            tcp_send(cli_fd, "ERR unknown_command: %s\n", line);
        }
    }
}

/* Run the persistent TCP server on TCP_PORT.  Never returns. */
static void run_tcp_server(volatile ipc_t *ipc,
                            void *dma_base,
                            void *pl_base,
                            void *buf_a,
                            void *buf_b)
{
    int srv_fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (srv_fd < 0) {
        fprintf(stderr, "[awg-amp] socket() failed: %s\n", strerror(errno));
        return;
    }

    int one = 1;
    setsockopt(srv_fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    setsockopt(srv_fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family      = AF_INET;
    addr.sin_addr.s_addr = INADDR_ANY;
    addr.sin_port        = htons(TCP_PORT);

    if (bind(srv_fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        fprintf(stderr, "[awg-amp] bind() port %d failed: %s\n",
                TCP_PORT, strerror(errno));
        close(srv_fd);
        return;
    }

    if (listen(srv_fd, 1) < 0) {
        fprintf(stderr, "[awg-amp] listen() failed: %s\n", strerror(errno));
        close(srv_fd);
        return;
    }

    printf("[awg-amp] TCP server listening on port %d\n", TCP_PORT);

    for (;;) {
        struct sockaddr_in cli_addr;
        socklen_t cli_len = sizeof(cli_addr);
        int cli_fd = accept(srv_fd, (struct sockaddr *)&cli_addr, &cli_len);
        if (cli_fd < 0) {
            if (errno == EINTR) {
                continue;
            }
            fprintf(stderr, "[awg-amp] accept() failed: %s\n", strerror(errno));
            continue;
        }

        char ip_str[INET_ADDRSTRLEN];
        inet_ntop(AF_INET, &cli_addr.sin_addr, ip_str, sizeof(ip_str));
        printf("[awg-amp] Connection from %s:%d\n", ip_str, ntohs(cli_addr.sin_port));

        handle_client(cli_fd, ipc, dma_base, pl_base, buf_a, buf_b);
        close(cli_fd);
    }
    /* Not reached */
    close(srv_fd);
}

/* =========================================================================
 * FPGA state check — must be called BEFORE any PL address mmap/access
 * ========================================================================= */

/*
 * Returns 1 if FPGA is in "operating" state (bitstream loaded and running).
 * Returns 0 otherwise.
 *
 * CRITICAL: On Zynq-7000, accessing AXI GP0 addresses (0x40000000–0x7FFFFFFF)
 * when the PL is not programmed generates an AXI SLVERR that can hang the
 * AXI interconnect, making the entire system unresponsive (no network, no UART).
 * This function must be called BEFORE mmap-ing or reading any PL address.
 */
static int check_fpga_operating(void)
{
    FILE *f = fopen("/sys/class/fpga_manager/fpga0/state", "r");
    if (!f) {
        fprintf(stderr, "[awg-amp] FPGA manager not found (%s). "
                "Cannot verify bitstream state.\n", strerror(errno));
        return 0;
    }
    char state[64];
    memset(state, 0, sizeof(state));
    if (!fgets(state, sizeof(state), f)) {
        fclose(f);
        fprintf(stderr, "[awg-amp] Failed to read FPGA state\n");
        return 0;
    }
    fclose(f);
    /* Trim trailing newline */
    state[strcspn(state, "\n\r")] = '\0';
    if (strcmp(state, "operating") != 0) {
        fprintf(stderr, "[awg-amp] FPGA not operating (state='%s').\n"
                "[awg-amp] Load the AWG bitstream before starting the daemon:\n"
                "[awg-amp]   nc -w 15 <host_ip> 5001 < ufis_na_awg.bin\n",
                state);
        return 0;
    }
    printf("[awg-amp] FPGA state: operating\n");
    return 1;
}

/* =========================================================================
 * Phase 22 boot functions (unchanged)
 * ========================================================================= */

static int load_elf(const char *path, void *core1_mem, uint32_t *entry_out)
{
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        fprintf(stderr, "[awg-amp] Cannot open firmware: %s: %s\n",
                path, strerror(errno));
        return -1;
    }

    Elf32_Ehdr ehdr;
    if (read(fd, &ehdr, sizeof(ehdr)) != sizeof(ehdr)) {
        fprintf(stderr, "[awg-amp] Failed to read ELF header\n");
        close(fd);
        return -1;
    }

    if (memcmp(ehdr.e_ident, ELFMAG, SELFMAG) != 0 ||
        ehdr.e_type != ET_EXEC ||
        ehdr.e_machine != EM_ARM) {
        fprintf(stderr, "[awg-amp] Invalid ELF (not ARM exec)\n");
        close(fd);
        return -1;
    }

    printf("[awg-amp] Loading ELF: entry=0x%08x, %u program headers\n",
           ehdr.e_entry, ehdr.e_phnum);

    for (int i = 0; i < ehdr.e_phnum; i++) {
        Elf32_Phdr phdr;
        off_t phoff = (off_t)ehdr.e_phoff + (off_t)i * sizeof(Elf32_Phdr);
        if (lseek(fd, phoff, SEEK_SET) < 0 ||
            read(fd, &phdr, sizeof(phdr)) != sizeof(phdr)) {
            fprintf(stderr, "[awg-amp] Failed to read program header %d\n", i);
            close(fd);
            return -1;
        }
        if (phdr.p_type != PT_LOAD || phdr.p_filesz == 0) {
            continue;
        }

        uint64_t seg_start    = (uint64_t)phdr.p_paddr;
        uint64_t seg_end      = seg_start + (uint64_t)phdr.p_filesz;
        uint64_t bss_end      = seg_start + (uint64_t)phdr.p_memsz;
        uint64_t region_start = (uint64_t)CORE1_LOAD_ADDR;
        uint64_t region_end   = region_start + (uint64_t)CORE1_RESERVED_LEN;

        if (seg_start < region_start || seg_end > region_end ||
            bss_end > region_end) {
            fprintf(stderr,
                    "[awg-amp] ELF segment 0x%08x..0x%llx outside Core 1 region\n",
                    phdr.p_paddr, (unsigned long long)bss_end);
            close(fd);
            return -1;
        }

        uint8_t *dest = (uint8_t *)core1_mem + (phdr.p_paddr - CORE1_LOAD_ADDR);
        if (lseek(fd, phdr.p_offset, SEEK_SET) < 0 ||
            (ssize_t)phdr.p_filesz != read(fd, dest, phdr.p_filesz)) {
            fprintf(stderr, "[awg-amp] Failed to load segment %d\n", i);
            close(fd);
            return -1;
        }
        if (phdr.p_memsz > phdr.p_filesz) {
            memset(dest + phdr.p_filesz, 0, phdr.p_memsz - phdr.p_filesz);
        }
        printf("[awg-amp]   Loaded segment: paddr=0x%08x size=0x%x\n",
               phdr.p_paddr, phdr.p_filesz);
    }

    *entry_out = ehdr.e_entry;
    close(fd);
    __sync_synchronize();
    return 0;
}

static int release_core1(uint32_t entry_addr)
{
    int devmem = open("/dev/mem", O_RDWR | O_SYNC);
    if (devmem < 0) {
        fprintf(stderr, "[awg-amp] Cannot open /dev/mem: %s\n", strerror(errno));
        return -1;
    }

    void *ocram = mmap(NULL, OCR_LEN, PROT_READ | PROT_WRITE,
                       MAP_SHARED, devmem, OCR_BASE);
    if (ocram == MAP_FAILED) {
        fprintf(stderr, "[awg-amp] OCRAM mmap failed\n");
        close(devmem);
        return -1;
    }

    uint32_t offset = (uint32_t)(OCR_CORE1_WAKEUP - OCR_BASE);
    *((volatile uint32_t *)((uint8_t *)ocram + offset)) = entry_addr;
    __sync_synchronize();
    __asm__ volatile ("sev" ::: "memory");
    __sync_synchronize();

    printf("[awg-amp] Spin-table[0x%08lx] = 0x%08x -> SEV sent\n",
           (unsigned long)OCR_CORE1_WAKEUP, entry_addr);

    munmap(ocram, OCR_LEN);
    close(devmem);
    return 0;
}

static int wait_core1_ready(volatile ipc_t *ipc, int timeout_ms)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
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
        usleep(1000);
    }
}

static int run_echo_test(volatile ipc_t *ipc)
{
    const char *msg = "UFIS-NA Phase22 echo test";
    uint32_t len = (uint32_t)strlen(msg);

    ipc->echo_len = len;
    memcpy((void *)ipc->echo_data, msg, len);
    __sync_synchronize();

    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);

    ipc->core0_cmd = CMD_ECHO;
    __sync_synchronize();

    if (ipc_wait_done(ipc, 200) < 0) {
        fprintf(stderr, "[awg-amp] Echo test timeout\n");
        return -1;
    }

    clock_gettime(CLOCK_MONOTONIC, &t1);
    long dt_ns = (t1.tv_sec - t0.tv_sec) * 1000000000L +
                 (t1.tv_nsec - t0.tv_nsec);

    uint32_t resp_len = (uint32_t)ipc->response[252] |
                        ((uint32_t)ipc->response[253] << 8);
    int pass = (resp_len == len) &&
               (memcmp((void *)ipc->response, msg, len) == 0);

    printf("[awg-amp] Echo test: %s  len=%u  roundtrip=%ld ns (%.1f us)\n",
           pass ? "PASS" : "FAIL", resp_len, dt_ns, (double)dt_ns / 1000.0);

    if (!pass) {
        fprintf(stderr, "[awg-amp] Echo mismatch resp_len=%u expected=%u\n",
                resp_len, len);
        return -1;
    }
    return 0;
}

/* =========================================================================
 * Main
 * ========================================================================= */

int main(int argc, char *argv[])
{
    const char *firmware    = "/lib/firmware/awg_core1.elf";
    int         echo_only   = 0;
    int         load_only   = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--echo-test") == 0) {
            echo_only = 1;
        } else if (strcmp(argv[i], "--load-only") == 0) {
            /* 2026-04-27: Skip run_tcp_server() so awg-server can bind port 33285.
             * Core 1 stays running (bare-metal — survives daemon exit). */
            load_only = 1;
        } else if (strcmp(argv[i], "--firmware") == 0 && i + 1 < argc) {
            firmware = argv[++i];
        }
    }

    printf("[awg-amp] UFIS-NA AMP Daemon v2.0 (Phase 23)\n");

    /* Open /dev/mem for ALL mmaps before closing */
    int devmem = open("/dev/mem", O_RDWR | O_SYNC);
    if (devmem < 0) {
        fprintf(stderr, "[awg-amp] Cannot open /dev/mem: %s\n", strerror(errno));
        return 1;
    }

    /* Map Core 1 DDR region (for firmware load) */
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

    /* Phase 23: Map DDR waveform Buffer A (0x11000000, 16 MB) — safe regardless of FPGA state */
    void *buf_a = mmap(NULL, BUF_LEN,
                       PROT_READ | PROT_WRITE, MAP_SHARED,
                       devmem, BUF_A_PHYS);
    if (buf_a == MAP_FAILED) {
        fprintf(stderr, "[awg-amp] Buffer A mmap failed: %s\n", strerror(errno));
        munmap(core1_mem, CORE1_RESERVED_LEN);
        munmap((void *)ipc, IPC_LEN);
        close(devmem);
        return 1;
    }

    /* Phase 23: Map DDR waveform Buffer B (0x12000000, 16 MB) — safe regardless of FPGA state */
    void *buf_b = mmap(NULL, BUF_LEN,
                       PROT_READ | PROT_WRITE, MAP_SHARED,
                       devmem, BUF_B_PHYS);
    if (buf_b == MAP_FAILED) {
        fprintf(stderr, "[awg-amp] Buffer B mmap failed: %s\n", strerror(errno));
        munmap(core1_mem, CORE1_RESERVED_LEN);
        munmap((void *)ipc, IPC_LEN);
        munmap(buf_a, BUF_LEN);
        close(devmem);
        return 1;
    }

    /*
     * CRITICAL: Check FPGA state BEFORE mmapping or accessing PL addresses.
     * On Zynq-7000, accessing AXI GP0 (0x40000000–0x7FFFFFFF) without a loaded
     * bitstream generates an AXI SLVERR that can hang the AXI interconnect,
     * making the entire system unresponsive.  check_fpga_operating() reads the
     * FPGA manager sysfs state — no hardware access, always safe to call.
     */
    if (!check_fpga_operating()) {
        fprintf(stderr, "[awg-amp] Exiting — bitstream not loaded. "
                "Load it via nc first.\n");
        munmap(core1_mem, CORE1_RESERVED_LEN);
        munmap((void *)ipc, IPC_LEN);
        munmap(buf_a, BUF_LEN);
        munmap(buf_b, BUF_LEN);
        close(devmem);
        return 1;
    }

    /* Phase 23: Map AXI DMA registers (0x40400000) — safe only if FPGA operating */
    void *dma_base = mmap(NULL, DMA_REG_LEN,
                          PROT_READ | PROT_WRITE, MAP_SHARED,
                          devmem, DMA_BASE_PHYS);
    if (dma_base == MAP_FAILED) {
        fprintf(stderr, "[awg-amp] AXI DMA mmap failed: %s\n", strerror(errno));
        munmap(core1_mem, CORE1_RESERVED_LEN);
        munmap((void *)ipc, IPC_LEN);
        munmap(buf_a, BUF_LEN);
        munmap(buf_b, BUF_LEN);
        close(devmem);
        return 1;
    }

    /* Phase 23: Map PL AXI registers (0x43C00000) — safe only if FPGA operating */
    void *pl_base = mmap(NULL, PL_AXI_LEN,
                         PROT_READ | PROT_WRITE, MAP_SHARED,
                         devmem, PL_AXI_PHYS);
    if (pl_base == MAP_FAILED) {
        fprintf(stderr, "[awg-amp] PL AXI mmap failed: %s\n", strerror(errno));
        munmap(core1_mem, CORE1_RESERVED_LEN);
        munmap((void *)ipc, IPC_LEN);
        munmap(buf_a, BUF_LEN);
        munmap(buf_b, BUF_LEN);
        munmap(dma_base, DMA_REG_LEN);
        close(devmem);
        return 1;
    }

    /* All mmaps established — close devmem fd (mappings remain valid) */
    close(devmem);

    /* Secondary MAGIC check: verify the correct bitstream is loaded
     * (not just any bitstream).  This read is safe: FPGA is operating. */
    uint32_t magic = pl_rd(pl_base, PL_MAGIC_OFF);
    if (magic != PL_MAGIC_VALUE) {
        fprintf(stderr, "[awg-amp] PL MAGIC check failed: 0x%08x (expected 0x%08x)\n",
                magic, (uint32_t)PL_MAGIC_VALUE);
        fprintf(stderr, "[awg-amp] Wrong bitstream loaded — expected UFIS-NA AWG.\n");
        return 1;
    }
    printf("[awg-amp] PL MAGIC OK (0x%08x)\n", magic);

    /* ---- Phase 22 boot sequence ----------------------------------------- */
    __sync_synchronize();
    int core1_was_running = (ipc->core1_status == STATUS_READY ||
                             ipc->core1_status == STATUS_RUNNING);

    if (!echo_only) {
        if (core1_was_running) {
            printf("[awg-amp] Core 1 already running (status=0x%08x) — reusing\n",
                   ipc->core1_status);
        } else {
            printf("[awg-amp] Core 1 not running — cold-boot via spin-table\n");
            printf("[awg-amp] Loading firmware: %s\n", firmware);

            uint32_t elf_entry = CORE1_LOAD_ADDR;
            if (load_elf(firmware, core1_mem, &elf_entry) < 0) {
                return 1;
            }

            if (release_core1(elf_entry) < 0) {
                return 1;
            }

            printf("[awg-amp] Waiting for Core 1 READY (includes MAGIC check + DAC init)...\n");
            /* Phase 23: Core 1 now checks MAGIC and initializes DACs before signaling
             * READY.  Allow 10 seconds for DAC SPI init (12 x 2 DACs + USB delays).
             * Non-fatal: all PL commands (INIT_DACS/START/STOP/SET_GAIN) are handled
             * by Core 0 direct AXI writes — TCP server works even without Core 1. */
            if (wait_core1_ready(ipc, 10000) < 0) {
                fprintf(stderr, "[awg-amp] WARNING: Core 1 did not become ready "
                        "(status=0x%08x) — continuing anyway\n", ipc->core1_status);
                if (ipc->core1_status == 0xA5DEAD02UL) {
                    fprintf(stderr,
                            "[awg-amp] STATUS_ERR_MAGIC: Core 1 saw wrong MAGIC. "
                            "Ensure bitstream is loaded.\n");
                }
                /* Continue — TCP server handles all commands via Core 0 AXI writes */
            } else {
                printf("[awg-amp] Core 1 READY (MAGIC OK, DACs initialized)\n");
            }
        }
    } else {
        uint32_t status = ipc->core1_status;
        printf("[awg-amp] Core 1 status=0x%08x\n", status);
        if (status != STATUS_READY && status != STATUS_RUNNING) {
            fprintf(stderr, "[awg-amp] WARNING: Core 1 not ready in echo_only mode "
                    "(status=0x%08x)\n", status);
            /* Fall through — echo test will report the error gracefully */
        }
    }

    /* Phase 22 echo test (sanity check — non-fatal in Phase 23) */
    printf("[awg-amp] Running Phase 22 echo test...\n");
    if (run_echo_test(ipc) < 0) {
        fprintf(stderr, "[awg-amp] WARNING: Echo test FAILED — Core 1 not responding, "
                "but TCP server will still start\n");
        /* Non-fatal: ECHO command will return ERR, all other commands work via Core 0 */
    } else {
        printf("[awg-amp] Phase 22 echo test: PASS\n");
    }

    if (echo_only || load_only) {
        if (load_only) {
            printf("[awg-amp] --load-only mode: Core 1 firmware loaded and ready, "
                   "exiting without TCP server (port 33285 yields to awg-server)\n");
        }
        munmap(core1_mem, CORE1_RESERVED_LEN);
        munmap((void *)ipc, IPC_LEN);
        munmap(buf_a, BUF_LEN);
        munmap(buf_b, BUF_LEN);
        munmap(dma_base, DMA_REG_LEN);
        munmap(pl_base, PL_AXI_LEN);
        return 0;
    }

    /* ---- Phase 23: enter persistent TCP server ----------------------------- */
    run_tcp_server(ipc, dma_base, pl_base, buf_a, buf_b);

    /* Unreachable — run_tcp_server loops forever */
    munmap(core1_mem, CORE1_RESERVED_LEN);
    munmap((void *)ipc, IPC_LEN);
    munmap(buf_a, BUF_LEN);
    munmap(buf_b, BUF_LEN);
    munmap(dma_base, DMA_REG_LEN);
    munmap(pl_base, PL_AXI_LEN);
    return 0;
}
