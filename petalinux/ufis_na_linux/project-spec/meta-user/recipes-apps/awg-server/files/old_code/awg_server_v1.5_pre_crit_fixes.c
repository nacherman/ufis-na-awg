/*============================================================================
 * Project:  UFIS_NA AWG System
 * File:     awg_server.c
 * Author:   Nils_Achermann
 * Date:     2026-04-18
 * Version:  1.5  (2026-04-20: warning-level fixes from code review: WARN-2
 *                  remove dead (void)s cast in no-LZ4 branch; WARN-3
 *                  pl_spi_write returns int + timeout error reporting + DAC
 *                  init early-exit on SPI failure; WARN-4 handle_delta_update
 *                  extends buf_a/b_size on new-region write; WARN-5
 *                  handle_preload uses read loop for partial reads; WARN-8
 *                  fix misleading MAX_WAVEFORM_BYTES comment; WARN-9 remove
 *                  spurious \\n in wait_core1_ready error log; WARN-10
 *                  payload buffer shrink after small commands in handle_client.
 *                  v1.4: security/bug fixes from code review: CRIT-1..CRIT-6.
 *                  v1.3: SD card bitstream auto-load, --fpga-bin CLI arg.
 *                  v1.2: Task #10 + NLM review.)
 *
 * Description:
 *   TCP waveform server for the UFIS-NA AWG system.
 *   Runs on Linux Core 0, communicates with bare-metal Core 1 via shared-memory
 *   IPC, and exposes a binary TCP protocol on port 33285.
 *
 *   Phase 24 additions over Phase 23 (awg_amp_daemon.c):
 *     - Binary TCP framing: [cmd:8][flags:8][length:16 LE][payload:variable]
 *     - Full double-buffer management (Buffer A at 0x11000000, B at 0x12000000)
 *     - UPLOAD (0x10): write waveform to inactive DDR buffer + DMA + CMD_LOAD
 *     - UPLOAD_LZ4 (0x04): LZ4 decompress then UPLOAD (Enhancement I)
 *     - START (0x20) / STOP (0x21): enable / disable AWG output via PL CTRL
 *     - DELTA_UPDATE (0x30): patch single segment in inactive DDR buffer
 *     - SET_TRIGGER (0x40): write trigger config to PL AXI registers
 *     - SET_GAIN (0x50): write per-channel gain/offset via PL + CMD_SET_GAIN
 *     - SWAP (0x60): atomic double-buffer swap (reprogram DMA + CMD_SWAP)
 *     - GET_STATUS (0x70): return 32-byte STATUS struct
 *     - PRELOAD (0x80): load waveform from SD card to DDR slot
 *     - PLAY_SLOT (0x81): tell Core 1 to DMA from a pre-loaded DDR slot
 *     - DELETE_SLOT (0x83): free a DDR slot entry
 *
 *   Binary protocol (port 33285):
 *     All messages:  [cmd:1][flags:1][length:2 LE][payload:length]
 *     Responses:
 *       STATUS (0xF0): flags=0, length=0x20, payload = status_resp_t (32 bytes)
 *       ERROR  (0xFF): flags=0, length=4+strlen(msg), payload = [code:4 LE][msg string]
 *
 *   Memory layout (must match awg_core1.c and device-tree reserved-memory):
 *     0x10000000: Core 1 firmware code (16 MB)
 *     0x11000000: Waveform buffer A (16 MB)
 *     0x12000000: Waveform buffer B (16 MB)
 *     0x13000000: IPC shared area (64 KB)
 *     0x14000000: SD-card preload slots (16 MB per slot, up to 8 slots)
 *
 * Author: Nils_Achermann
 *============================================================================*/

#define _GNU_SOURCE
#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <signal.h>
#include <time.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <elf.h>

#ifdef HAVE_LZ4
#include <lz4frame.h>
#endif

/* =========================================================================
 * Structured logging (systemd-journal compatible via <N> level prefixes)
 *
 *   <2> CRIT, <3> ERR, <4> WARN, <6> INFO, <7> DEBUG  (RFC 5424 subset)
 *   Debug output gated on UFIS_DEBUG=1 to keep journal quiet in production.
 *   All logs go to stdout (journald captures); ERR/CRIT also go to stderr
 *   for interactive use outside systemd.
 * ========================================================================= */

#define LOG_LVL_CRIT  2
#define LOG_LVL_ERR   3
#define LOG_LVL_WARN  4
#define LOG_LVL_INFO  6
#define LOG_LVL_DEBUG 7

static int g_log_debug = 0;     /* set from UFIS_DEBUG env at startup */
static volatile sig_atomic_t g_stop = 0;

static void log_msg(int level, const char *fmt, ...)
    __attribute__((format(printf, 2, 3)));

static void log_msg(int level, const char *fmt, ...) {
    if (level == LOG_LVL_DEBUG && !g_log_debug) {
        return;
    }
    /* Route EVERY line through stdout: journald serialises per-pipe, so
     * mixing stderr+stdout inverts the visible ordering (W2 in NLM review).
     * The <N> prefix is already how journald picks priority. */
    fprintf(stdout, "<%d>[awg-server] ", level);
    va_list ap;
    va_start(ap, fmt);
    vfprintf(stdout, fmt, ap);
    va_end(ap);
    fputc('\n', stdout);
    fflush(stdout);
}

#define log_crit(...)  log_msg(LOG_LVL_CRIT,  __VA_ARGS__)
#define log_err(...)   log_msg(LOG_LVL_ERR,   __VA_ARGS__)
#define log_warn(...)  log_msg(LOG_LVL_WARN,  __VA_ARGS__)
#define log_info(...)  log_msg(LOG_LVL_INFO,  __VA_ARGS__)
#define log_debug(...) log_msg(LOG_LVL_DEBUG, __VA_ARGS__)

static void on_signal(int signum) {
    (void)signum;
    g_stop = 1;
}

/* ---- Physical addresses -------------------------------------------------- */
#define CORE1_LOAD_ADDR     0x10000000UL
#define CORE1_RESERVED_LEN  0x01000000UL    /* 16 MB */
#define BUF_A_PHYS          0x11000000UL    /* Waveform buffer A */
#define BUF_B_PHYS          0x12000000UL    /* Waveform buffer B */
#define BUF_LEN             0x01000000UL    /* 16 MB per buffer */
#define IPC_BASE_ADDR       0x13000000UL
#define IPC_LEN             0x00010000UL    /* 64 KB */
#define SLOT_BASE_PHYS      0x14000000UL    /* SD-card preload slot base */
#define SLOT_SIZE           0x01000000UL    /* 16 MB per slot */
#define SLOT_COUNT          8               /* Maximum 8 preload slots */
#define DMA_BASE_PHYS       0x40400000UL    /* AXI DMA S_AXI_LITE base */
#define DMA_REG_LEN         0x00001000UL
#define PL_AXI_PHYS         0x43C00000UL    /* PL custom AXI register block */
#define PL_AXI_LEN          0x00001000UL
#define SLCR_BASE           0xF8000000UL
#define SLCR_LEN            0x00001000UL
#define OCR_BASE            0xFFFC0000UL
#define OCR_CORE1_WAKEUP    0xFFFFFFF0UL
#define OCR_LEN             0x00040000UL

/* SD card bitstream paths.
 * BOOT-mmcblk0p1 is the persistent FAT partition; /lib/firmware/ is tmpfs.
 * UFIS-NA requires its own bitstream — the one in BOOT.BIN may be stale. */
#define BITSTREAM_SD_PATH   "/run/media/BOOT-mmcblk0p1/ufis_na_awg.bin"
#define BITSTREAM_LIB_PATH  "/lib/firmware/ufis_na_awg.bin"

/* ---- AXI DMA register offsets (MM2S simple mode) ------------------------ */
#define DMA_MM2S_DMACR_OFF  0x00U
#define DMA_MM2S_DMASR_OFF  0x04U
#define DMA_MM2S_SA_OFF     0x18U
#define DMA_MM2S_LENGTH_OFF 0x28U
#define DMA_DMACR_RS        (1U << 0)
#define DMA_DMACR_RESET     (1U << 2)
#define DMA_DMACR_IOC_EN    (1U << 12)
#define DMA_DMASR_IOC_IRQ   (1U << 12)
#define DMA_DMASR_ERR_MASK  (0x70U)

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

/* ---- TCP protocol -------------------------------------------------------- */
#define TCP_PORT            33285
#define CMD_HDR_LEN         4               /* cmd(1) + flags(1) + length(2) */
#define CMD_UPLOAD          0x10U
#define CMD_START           0x20U
#define CMD_STOP            0x21U
#define CMD_DELTA_UPDATE    0x30U
#define CMD_SET_TRIGGER     0x40U
#define CMD_SET_GAIN        0x50U
#define CMD_SWAP            0x60U
#define CMD_GET_STATUS      0x70U
#define CMD_STATUS          0xF0U
#define CMD_ERROR           0xFFU
#define CMD_UPLOAD_LZ4      0x04U           /* Enhancement I: LZ4 compression */
#define CMD_PRELOAD         0x80U           /* SD card preload to DDR slot */
#define CMD_PLAY_SLOT       0x81U           /* Play from preloaded DDR slot */
#define CMD_DELETE_SLOT     0x83U           /* Free DDR slot */
#define FLAG_RESPONSE_REQ   0x01U
#define MAX_PAYLOAD_LEN     65535U
#define MAX_WAVEFORM_BYTES  BUF_LEN         /* Max buf size; single TCP upload <=65534B due to 16-bit length field */
#define MAX_FILENAME_LEN    255U

/* ---- Error codes --------------------------------------------------------- */
#define ERR_INVALID_CMD     0x0001U
#define ERR_INVALID_PARAM   0x0002U
#define ERR_DMA_FAILED      0x0003U
#define ERR_IPC_TIMEOUT     0x0004U
#define ERR_LZ4_UNAVAIL     0x0005U
#define ERR_LZ4_DECOMP      0x0006U
#define ERR_FILE_OPEN       0x0007U
#define ERR_FILE_READ       0x0008U
#define ERR_SLOT_INVALID    0x0009U
#define ERR_OUT_OF_MEMORY   0x000AU

/* ---- IPC layout (must match awg_core1.c) --------------------------------- */
typedef struct {
    volatile uint32_t core1_status;
    volatile uint32_t core0_cmd;
    volatile uint8_t  payload[256];
    volatile uint8_t  response[256];
    volatile uint32_t echo_len;
    volatile uint8_t  echo_data[252];
} ipc_t;

#define STATUS_READY        0xA5000001UL
#define STATUS_RUNNING      0xA5000002UL
#define STATUS_ERROR        0xA5DEAD00UL
#define IPC_CMD_IDLE        0x00000000UL
#define IPC_CMD_LOAD        0x00000001UL
#define IPC_CMD_START       0x00000002UL
#define IPC_CMD_STOP        0x00000003UL
#define IPC_CMD_SWAP        0x00000005UL
#define IPC_CMD_INIT_DACS   0x00000006UL
#define IPC_CMD_SET_GAIN    0x00000007UL

/* ---- STATUS response struct (32 bytes) ----------------------------------- */
typedef struct {
    uint32_t core1_status;  /* IPC core1_status value */
    uint32_t pl_ctrl;       /* PL CTRL register */
    uint32_t pl_magic;      /* PL MAGIC register */
    uint8_t  active_buf;    /* 0 = Buffer A active, 1 = Buffer B active */
    uint8_t  running;       /* 1 = AWG output enabled (CTRL[0] = 1) */
    uint8_t  core1_ready;   /* 1 = Core 1 is STATUS_READY or STATUS_RUNNING */
    uint8_t  reserved;
    uint32_t buf_a_size;    /* Last upload size to Buffer A (bytes) */
    uint32_t buf_b_size;    /* Last upload size to Buffer B (bytes) */
    uint32_t upload_count;  /* Total successful uploads since startup */
    uint32_t error_count;   /* Total errors since startup */
} __attribute__((packed)) status_resp_t;  /* 4+4+4+1+1+1+1+4+4+4+4 = 32 bytes */

/* ---- Server state -------------------------------------------------------- */
typedef struct {
    volatile ipc_t  *ipc;
    void            *dma_base;
    void            *pl_base;
    void            *buf_a;         /* mmap'd Buffer A (0x11000000) */
    void            *buf_b;         /* mmap'd Buffer B (0x12000000) */
    void            *slot_mem;      /* mmap'd slot region (0x14000000) */
    int              active_buf;    /* 0 = A playing, 1 = B playing */
    uint32_t         buf_a_size;    /* bytes loaded into Buffer A */
    uint32_t         buf_b_size;    /* bytes loaded into Buffer B */
    uint32_t         upload_count;
    uint32_t         error_count;
    int              slot_valid[SLOT_COUNT];
    uint32_t         slot_size[SLOT_COUNT];
} server_t;

/* =========================================================================
 * Low-level PL/DMA register helpers
 * ========================================================================= */

static uint32_t pl_rd(void *pl_base, uint32_t off) {
    return *(volatile uint32_t *)((uint8_t *)pl_base + off);
}

static void pl_wr(void *pl_base, uint32_t off, uint32_t val) {
    *(volatile uint32_t *)((uint8_t *)pl_base + off) = val;
    __sync_synchronize();
}

static uint32_t dma_rd(void *dma_base, uint32_t off) {
    return *(volatile uint32_t *)((uint8_t *)dma_base + off);
}

static void dma_wr(void *dma_base, uint32_t off, uint32_t val) {
    *(volatile uint32_t *)((uint8_t *)dma_base + off) = val;
    __sync_synchronize();
}

/* Write one word to MAX5898 DAC via PL SPI master.
 * Returns 0 on success, -1 if the BUSY timeout fires (fatal: cannot issue write).
 * The DONE bit is advisory only — on this hardware the SPI_STAT_DONE flag may
 * not assert reliably after a write completes (PL SPI master quirk observed in
 * v1.5 testing).  A DONE timeout is logged as a warning but treated as success
 * so that DAC initialisation can proceed; the BUSY precondition already ensures
 * the previous transfer finished before we issue the next one. */
static int pl_spi_write(void *pl_base, int dac, uint8_t addr, uint8_t data) {
    uint32_t timeout = 1000000U;
    while ((pl_rd(pl_base, PL_SPI_STAT_OFF) & SPI_STAT_BUSY) && --timeout) {}
    if (timeout == 0U) {
        log_err("pl_spi_write: SPI busy timeout (dac=%d addr=0x%02x)", dac, addr);
        return -1;
    }
    pl_wr(pl_base, PL_SPI_DATA_OFF, ((uint32_t)addr << 8) | data);
    pl_wr(pl_base, PL_SPI_CTRL_OFF, ((uint32_t)dac << 1) | 0x01U);
    timeout = 1000000U;
    while (!(pl_rd(pl_base, PL_SPI_STAT_OFF) & SPI_STAT_DONE) && --timeout) {}
    if (timeout == 0U) {
        /* Advisory: DONE bit unreliable on this PL SPI master; transfer
         * most likely completed — proceed but log for observability. */
        log_warn("pl_spi_write: SPI done flag timeout (dac=%d addr=0x%02x) — proceeding",
                 dac, addr);
    }
    return 0;
}

/* =========================================================================
 * IPC helpers
 * ========================================================================= */

/* Two-phase wait: tight spin (~50 µs) then usleep fallback */
static int ipc_wait_done(volatile ipc_t *ipc, int timeout_ms) {
    struct timespec t0, tnow;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    int64_t deadline_ns = (int64_t)t0.tv_nsec + (int64_t)timeout_ms * 1000000LL;
    int64_t deadline_s  = (int64_t)t0.tv_sec  + deadline_ns / 1000000000LL;
    deadline_ns %= 1000000000LL;

    for (int spin = 0; spin < 2000; spin++) {
        __sync_synchronize();
        if (ipc->core0_cmd == IPC_CMD_IDLE) {
            return 0;
        }
    }
    while (1) {
        __sync_synchronize();
        if (ipc->core0_cmd == IPC_CMD_IDLE) {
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

/* Send IPC command and wait for ACK.  Returns 0 on success, -1 on timeout. */
static int send_ipc_cmd(volatile ipc_t *ipc,
                        uint32_t cmd,
                        const uint8_t *payload, size_t payload_len,
                        uint32_t *result_out)
{
    if (ipc->core0_cmd != IPC_CMD_IDLE) {
        if (ipc_wait_done(ipc, 5000) < 0) {
            log_err("IPC busy timeout before cmd=0x%08x", cmd);
            return -1;
        }
    }
    if (payload && payload_len > 0U) {
        size_t n = payload_len < 256U ? payload_len : 256U;
        for (size_t i = 0U; i < n; i++) {
            ipc->payload[i] = payload[i];
        }
    }
    __sync_synchronize();
    ipc->core0_cmd = cmd;
    __sync_synchronize();
    if (ipc_wait_done(ipc, 5000) < 0) {
        log_err("IPC timeout for cmd=0x%08x", cmd);
        return -1;
    }
    if (result_out) {
        *result_out = (uint32_t)ipc->response[0]          |
                      ((uint32_t)ipc->response[1] << 8)   |
                      ((uint32_t)ipc->response[2] << 16)  |
                      ((uint32_t)ipc->response[3] << 24);
    }
    return 0;
}

/* =========================================================================
 * AXI DMA helper
 * ========================================================================= */

/* Program MM2S simple-mode transfer.  ch = PL channel FIFO select (0–3). */
static int dma_transfer(void *dma_base, void *pl_base,
                        uint8_t ch, uint32_t src_phys, uint32_t len)
{
    if (len == 0U || len > (uint32_t)BUF_LEN) {
        log_err("DMA invalid length %u", len);
        return -1;
    }
    if (src_phys & 0x07U) {
        log_err("DMA src 0x%08x not 8-byte aligned", src_phys);
        return -1;
    }

    uint32_t dma_ctrl = pl_rd(pl_base, PL_DMA_CTRL_OFF);
    dma_ctrl = (dma_ctrl & ~0x03U) | (uint32_t)(ch & 0x03U);
    pl_wr(pl_base, PL_DMA_CTRL_OFF, dma_ctrl);

    dma_wr(dma_base, DMA_MM2S_DMACR_OFF, DMA_DMACR_RESET);
    for (int i = 0; i < 10000; i++) {
        if (!(dma_rd(dma_base, DMA_MM2S_DMACR_OFF) & DMA_DMACR_RESET)) {
            break;
        }
        usleep(1);
    }
    if (dma_rd(dma_base, DMA_MM2S_DMACR_OFF) & DMA_DMACR_RESET) {
        log_err("DMA reset timeout");
        return -1;
    }

    dma_wr(dma_base, DMA_MM2S_DMACR_OFF, DMA_DMACR_RS | DMA_DMACR_IOC_EN);
    dma_wr(dma_base, DMA_MM2S_SA_OFF, src_phys);
    dma_wr(dma_base, DMA_MM2S_LENGTH_OFF, len);  /* triggers transfer */

    struct timespec t0, tnow;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    while (1) {
        uint32_t sr = dma_rd(dma_base, DMA_MM2S_DMASR_OFF);
        if (sr & DMA_DMASR_IOC_IRQ) {
            dma_wr(dma_base, DMA_MM2S_DMASR_OFF, DMA_DMASR_IOC_IRQ);
            return 0;
        }
        if (sr & DMA_DMASR_ERR_MASK) {
            log_err("DMA error DMASR=0x%08x", sr);
            return -1;
        }
        clock_gettime(CLOCK_MONOTONIC, &tnow);
        long elapsed = (tnow.tv_sec - t0.tv_sec) * 1000000000L +
                       (tnow.tv_nsec - t0.tv_nsec);
        if (elapsed > 1000000000L) {
            log_err("DMA timeout len=%u", len);
            return -1;
        }
        usleep(10);
    }
}

/* =========================================================================
 * Binary protocol helpers
 * ========================================================================= */

/* Read exactly n bytes from socket. Returns 0 on success, -1 on error/EOF.
 * Retries on EINTR so a benign signal (SIGCHLD, a timer tick, etc.) does
 * not drop a live command mid-transfer.  Exits early if g_stop fires so
 * SIGTERM shutdown is responsive. */
static int tcp_readn(int fd, uint8_t *buf, size_t n) {
    size_t done = 0U;
    while (done < n) {
        ssize_t r = read(fd, buf + done, n - done);
        if (r > 0) {
            done += (size_t)r;
            continue;
        }
        if (r < 0 && errno == EINTR) {
            if (g_stop) return -1;
            continue;
        }
        return -1;
    }
    return 0;
}

/* Write exactly n bytes to socket. Returns 0 on success, -1 on error. */
static int tcp_writen(int fd, const uint8_t *buf, size_t n) {
    size_t done = 0U;
    while (done < n) {
        ssize_t r = write(fd, buf + done, n - done);
        if (r > 0) {
            done += (size_t)r;
            continue;
        }
        if (r < 0 && errno == EINTR) {
            if (g_stop) return -1;
            continue;
        }
        return -1;
    }
    return 0;
}

/* Send a STATUS (0xF0) response with the 32-byte status struct. */
static int send_status(int fd, server_t *s) {
    status_resp_t st;
    __sync_synchronize();
    st.core1_status = s->ipc->core1_status;
    st.pl_ctrl      = pl_rd(s->pl_base, PL_CTRL_OFF);
    st.pl_magic     = pl_rd(s->pl_base, PL_MAGIC_OFF);
    st.active_buf   = (uint8_t)(s->active_buf & 0x01);
    st.running      = (st.pl_ctrl & CTRL_ENABLE) ? 1U : 0U;
    st.core1_ready  = (st.core1_status == STATUS_READY ||
                       st.core1_status == STATUS_RUNNING) ? 1U : 0U;
    st.reserved     = 0U;
    st.buf_a_size   = s->buf_a_size;
    st.buf_b_size   = s->buf_b_size;
    st.upload_count = s->upload_count;
    st.error_count  = s->error_count;

    uint8_t hdr[CMD_HDR_LEN];
    hdr[0] = CMD_STATUS;
    hdr[1] = 0x00U;
    hdr[2] = (uint8_t)(sizeof(st) & 0xFFU);
    hdr[3] = (uint8_t)((sizeof(st) >> 8) & 0xFFU);
    if (tcp_writen(fd, hdr, CMD_HDR_LEN) < 0) {
        return -1;
    }
    return tcp_writen(fd, (const uint8_t *)&st, sizeof(st));
}

/* Send an ERROR (0xFF) response with a 4-byte code and ASCII message. */
static int send_error(int fd, uint32_t code, const char *msg) {
    size_t mlen = msg ? strlen(msg) : 0U;
    size_t plen = 4U + mlen;
    if (plen > 65535U) {
        plen = 65535U;
        mlen = plen - 4U;
    }

    uint8_t hdr[CMD_HDR_LEN];
    hdr[0] = CMD_ERROR;
    hdr[1] = 0x00U;
    hdr[2] = (uint8_t)(plen & 0xFFU);
    hdr[3] = (uint8_t)((plen >> 8) & 0xFFU);

    uint8_t code_bytes[4];
    code_bytes[0] = (uint8_t)(code & 0xFFU);
    code_bytes[1] = (uint8_t)((code >> 8)  & 0xFFU);
    code_bytes[2] = (uint8_t)((code >> 16) & 0xFFU);
    code_bytes[3] = (uint8_t)((code >> 24) & 0xFFU);

    if (tcp_writen(fd, hdr, CMD_HDR_LEN) < 0) {
        return -1;
    }
    if (tcp_writen(fd, code_bytes, 4U) < 0) {
        return -1;
    }
    if (mlen > 0U) {
        return tcp_writen(fd, (const uint8_t *)msg, mlen);
    }
    return 0;
}

/* =========================================================================
 * Command handlers
 * ========================================================================= */

/* Internal: write waveform data to an inactive DDR buffer and DMA it.
 * buf_phys: physical base address of the target buffer (A or B)
 * ch:       PL channel FIFO select (0–3)
 * data:     pointer to raw waveform bytes
 * len:      number of bytes
 * Returns 0 on success, -1 on failure.
 */
static int do_upload(server_t *s, uint32_t buf_phys, void *buf_virt,
                     uint8_t ch, const uint8_t *data, uint32_t len)
{
    uint32_t dma_len = (len + 7U) & ~7U;   /* align to 8-byte DMA width */

    memcpy(buf_virt, data, len);
    if (dma_len > len) {
        memset((uint8_t *)buf_virt + len, 0, dma_len - len);
    }
    __sync_synchronize();   /* ensure writes visible to DMA before trigger */

    if (dma_transfer(s->dma_base, s->pl_base, ch, buf_phys, dma_len) < 0) {
        return -1;
    }

    /* Notify Core 1 (best-effort — DMA is already complete) */
    uint8_t ipc_payload[5] = {
        (uint8_t)(ch & 0x03U),
        (uint8_t)(buf_phys & 0xFFU),
        (uint8_t)((buf_phys >> 8)  & 0xFFU),
        (uint8_t)((buf_phys >> 16) & 0xFFU),
        (uint8_t)((buf_phys >> 24) & 0xFFU)
    };
    uint32_t result = 0xFFFFFFFFU;
    if (send_ipc_cmd(s->ipc, IPC_CMD_LOAD, ipc_payload, sizeof(ipc_payload), &result) < 0) {
        log_err("CMD_LOAD IPC timeout (non-fatal, DMA done)");
    }
    return 0;
}

/* UPLOAD (0x10): payload = ch_mask[1] + seg_data[length-1]
 * ch_mask: bits [3:0] select which of the 4 channels receive the waveform.
 * Data is written to the inactive DDR buffer and DMA'd to PL FIFOs.
 * Immediately updates the inactive buffer entry; buffer swap is explicit (SWAP). */
static void handle_upload(int fd, server_t *s,
                          const uint8_t *payload, uint32_t plen)
{
    if (plen < 2U) {
        s->error_count++;
        send_error(fd, ERR_INVALID_PARAM, "UPLOAD payload too short (need ch_mask + data)");
        return;
    }
    uint8_t  ch_mask = payload[0];
    uint32_t len     = plen - 1U;

    if (ch_mask == 0U) ch_mask = 0x01U;  /* default to channel 0 if none set */

    if (len > (uint32_t)BUF_LEN) {
        s->error_count++;
        send_error(fd, ERR_INVALID_PARAM, "UPLOAD data exceeds 16 MB buffer limit");
        return;
    }

    /* Write to the inactive buffer */
    int      tgt_idx  = s->active_buf ^ 1;
    uint32_t tgt_phys = (tgt_idx == 0) ? (uint32_t)BUF_A_PHYS : (uint32_t)BUF_B_PHYS;
    void    *tgt_virt = (tgt_idx == 0) ? s->buf_a : s->buf_b;

    log_info("UPLOAD ch_mask=0x%02x len=%u to %s buffer",
           ch_mask, len, tgt_idx == 0 ? "A" : "B");

    /* DMA the waveform to each requested channel (ch_mask may select 1–4). */
    for (int b = 0; b < 4; b++) {
        if (!(ch_mask & (1U << b))) continue;
        if (do_upload(s, tgt_phys, tgt_virt, (uint8_t)b, payload + 1U, len) < 0) {
            s->error_count++;
            send_error(fd, ERR_DMA_FAILED, "DMA transfer failed");
            return;
        }
    }

    if (tgt_idx == 0) {
        s->buf_a_size = len;
    } else {
        s->buf_b_size = len;
    }
    s->upload_count++;

    send_status(fd, s);
}

/* UPLOAD_LZ4 (0x04): Enhancement I — LZ4-compressed upload.
 * Payload: ch_mask[1] + orig_len[4 LE] + lz4_data[length-5]
 * Server decompresses then processes as regular UPLOAD. */
static void handle_upload_lz4(int fd, server_t *s,
                               const uint8_t *payload, uint32_t plen)
{
#ifndef HAVE_LZ4
    (void)payload; (void)plen;
    s->error_count++;
    send_error(fd, ERR_LZ4_UNAVAIL,
               "LZ4 not compiled in. Build with -DHAVE_LZ4 -llz4");
#else
    if (plen < 6U) {
        s->error_count++;
        send_error(fd, ERR_INVALID_PARAM,
                   "UPLOAD_LZ4 payload too short (need ch_mask + orig_len + lz4_data)");
        return;
    }

    uint8_t  ch_mask  = payload[0];
    uint32_t orig_len = (uint32_t)payload[1]          |
                        ((uint32_t)payload[2] << 8)   |
                        ((uint32_t)payload[3] << 16)  |
                        ((uint32_t)payload[4] << 24);

    if (orig_len == 0U || orig_len > (uint32_t)BUF_LEN) {
        s->error_count++;
        send_error(fd, ERR_INVALID_PARAM,
                   "UPLOAD_LZ4 orig_len out of range (1 byte to 16 MB)");
        return;
    }

    uint8_t *decompressed = malloc(orig_len);
    if (!decompressed) {
        s->error_count++;
        send_error(fd, ERR_OUT_OF_MEMORY, "malloc failed for LZ4 decompression buffer");
        return;
    }

    LZ4F_dctx *dctx = NULL;
    LZ4F_errorCode_t lz4_err = LZ4F_createDecompressionContext(&dctx, LZ4F_VERSION);
    if (LZ4F_isError(lz4_err)) {
        free(decompressed);
        s->error_count++;
        send_error(fd, ERR_LZ4_DECOMP, "LZ4 decompression context creation failed");
        return;
    }

    size_t dst_size = orig_len;
    size_t src_size = plen - 5U;
    size_t result   = LZ4F_decompress(dctx, decompressed, &dst_size,
                                       payload + 5U, &src_size, NULL);
    LZ4F_freeDecompressionContext(dctx);

    if (LZ4F_isError(result) || dst_size != orig_len) {
        free(decompressed);
        s->error_count++;
        send_error(fd, ERR_LZ4_DECOMP, "LZ4 decompression failed or size mismatch");
        return;
    }

    /* Synthesize a plain UPLOAD payload: [ch_mask][decompressed_data] */
    uint8_t *combined = malloc(1U + orig_len);
    if (!combined) {
        free(decompressed);
        s->error_count++;
        send_error(fd, ERR_OUT_OF_MEMORY, "malloc failed for combined upload buffer");
        return;
    }
    combined[0] = ch_mask;
    memcpy(combined + 1U, decompressed, orig_len);
    free(decompressed);

    handle_upload(fd, s, combined, 1U + orig_len);
    free(combined);
#endif  /* HAVE_LZ4 */
}

/* START (0x20): assert CTRL[0] to enable AWG output */
static void handle_start(int fd, server_t *s,
                         const uint8_t *payload, uint32_t plen)
{
    (void)payload; (void)plen;
    uint32_t ctrl = pl_rd(s->pl_base, PL_CTRL_OFF);
    pl_wr(s->pl_base, PL_CTRL_OFF, ctrl | CTRL_ENABLE);
    log_info("START: AWG output enabled");
    send_status(fd, s);
}

/* STOP (0x21): clear CTRL[0] to disable AWG output */
static void handle_stop(int fd, server_t *s,
                        const uint8_t *payload, uint32_t plen)
{
    (void)payload; (void)plen;
    uint32_t ctrl = pl_rd(s->pl_base, PL_CTRL_OFF);
    pl_wr(s->pl_base, PL_CTRL_OFF, ctrl & ~CTRL_ENABLE);
    log_info("STOP: AWG output disabled");
    send_status(fd, s);
}

/* DELTA_UPDATE (0x30): modify a single segment in the inactive DDR buffer.
 * Payload: ch[1] + idx[2 LE] + data[length-3]
 * Writes data to inactive buffer at byte offset idx*sizeof_segment.
 * Does NOT trigger DMA — caller should follow with UPLOAD or SWAP. */
static void handle_delta_update(int fd, server_t *s,
                                const uint8_t *payload, uint32_t plen)
{
    if (plen < 4U) {
        s->error_count++;
        send_error(fd, ERR_INVALID_PARAM,
                   "DELTA_UPDATE payload too short (need ch + idx + data)");
        return;
    }
    uint8_t  ch      = payload[0] & 0x03U;
    uint16_t idx     = (uint16_t)payload[1] | ((uint16_t)payload[2] << 8);
    uint32_t data_len = plen - 3U;

    int   tgt_idx  = s->active_buf ^ 1;
    void *tgt_virt = (tgt_idx == 0) ? s->buf_a : s->buf_b;
    uint32_t tgt_size = (tgt_idx == 0) ? s->buf_a_size : s->buf_b_size;

    /* Segment size: 8 bytes (two 32-bit words per coefficient set) */
    uint32_t seg_sz  = 8U;
    uint32_t byte_off = (uint32_t)idx * seg_sz;

    if (byte_off + data_len > tgt_size && byte_off + data_len > 0U) {
        /* Allow writes up to the end of the buffer even if size not yet set */
        uint32_t buf_cap = (uint32_t)BUF_LEN;
        if (byte_off + data_len > buf_cap) {
            s->error_count++;
            send_error(fd, ERR_INVALID_PARAM,
                       "DELTA_UPDATE byte offset + length exceeds buffer capacity");
            return;
        }
    }

    memcpy((uint8_t *)tgt_virt + byte_off, payload + 3U, data_len);
    __sync_synchronize();

    /* Extend tracked size if write goes past current end */
    uint32_t new_end = byte_off + data_len;
    uint32_t *tgt_size_ptr = (tgt_idx == 0) ? &s->buf_a_size : &s->buf_b_size;
    if (new_end > *tgt_size_ptr)
        *tgt_size_ptr = new_end;

    log_info("DELTA_UPDATE ch=%u idx=%u len=%u", ch, idx, data_len);
    (void)ch;
    send_status(fd, s);
}

/* SET_TRIGGER (0x40): configure trigger.
 * Payload: config[4 LE] + delays[16] (4 × uint32_t channel delays)
 * Writes to PL AXI trigger registers at 0x43C00010..0x43C0003F (Phase 10 layout). */
static void handle_set_trigger(int fd, server_t *s,
                                const uint8_t *payload, uint32_t plen)
{
    if (plen < 4U) {
        s->error_count++;
        send_error(fd, ERR_INVALID_PARAM,
                   "SET_TRIGGER payload too short (need config[4])");
        return;
    }

    uint32_t config = (uint32_t)payload[0]          |
                      ((uint32_t)payload[1] << 8)   |
                      ((uint32_t)payload[2] << 16)  |
                      ((uint32_t)payload[3] << 24);

    /* Write trigger config to PL CTRL register bits [7:4] (trigger mode) */
    uint32_t ctrl = pl_rd(s->pl_base, PL_CTRL_OFF);
    ctrl = (ctrl & 0x0FU) | ((config & 0x0FU) << 4);
    pl_wr(s->pl_base, PL_CTRL_OFF, ctrl);

    /* Write per-channel delays if supplied (4 × uint32_t = 16 bytes) */
    if (plen >= 20U) {
        for (int ch = 0; ch < 4; ch++) {
            uint32_t delay =
                (uint32_t)payload[4U + (uint32_t)ch * 4U]          |
                ((uint32_t)payload[5U + (uint32_t)ch * 4U] << 8)   |
                ((uint32_t)payload[6U + (uint32_t)ch * 4U] << 16)  |
                ((uint32_t)payload[7U + (uint32_t)ch * 4U] << 24);
            /* Trigger delay registers at PL_BASE + 0x10 + ch*4 */
            pl_wr(s->pl_base, 0x10U + (uint32_t)ch * 4U, delay);
        }
    }

    log_info("SET_TRIGGER config=0x%08x", config);
    send_status(fd, s);
}

/* SET_GAIN (0x50): set per-channel gain and offset.
 * Payload: ch[1] + gain[4 LE] + offset[4 LE] — total 9 bytes.
 * Writes to PL AXI GAIN/OFFSET registers and sends CMD_SET_GAIN to Core 1. */
static void handle_set_gain(int fd, server_t *s,
                             const uint8_t *payload, uint32_t plen)
{
    if (plen < 9U) {
        s->error_count++;
        send_error(fd, ERR_INVALID_PARAM,
                   "SET_GAIN payload too short (need ch[1]+gain[4]+offset[4])");
        return;
    }
    uint8_t  ch     = payload[0] & 0x03U;
    uint32_t gain   = (uint32_t)payload[1]          |
                      ((uint32_t)payload[2] << 8)   |
                      ((uint32_t)payload[3] << 16)  |
                      ((uint32_t)payload[4] << 24);
    uint32_t offset = (uint32_t)payload[5]          |
                      ((uint32_t)payload[6] << 8)   |
                      ((uint32_t)payload[7] << 16)  |
                      ((uint32_t)payload[8] << 24);

    if (payload[0] > 3U) {
        s->error_count++;
        send_error(fd, ERR_INVALID_PARAM, "SET_GAIN channel must be 0–3");
        return;
    }

    /* Write directly to PL gain/offset AXI registers */
    pl_wr(s->pl_base, PL_GAIN_OFF(ch),   gain);
    pl_wr(s->pl_base, PL_OFFSET_OFF(ch), offset);

    /* Also send IPC_CMD_SET_GAIN to Core 1 for symmetric tracking (best-effort) */
    uint8_t ipc_payload[12];
    ipc_payload[0]  = ch;
    ipc_payload[1]  = ipc_payload[2] = ipc_payload[3] = 0U;
    ipc_payload[4]  = (uint8_t)(gain & 0xFFU);
    ipc_payload[5]  = (uint8_t)((gain >> 8)  & 0xFFU);
    ipc_payload[6]  = (uint8_t)((gain >> 16) & 0xFFU);
    ipc_payload[7]  = (uint8_t)((gain >> 24) & 0xFFU);
    ipc_payload[8]  = (uint8_t)(offset & 0xFFU);
    ipc_payload[9]  = (uint8_t)((offset >> 8)  & 0xFFU);
    ipc_payload[10] = (uint8_t)((offset >> 16) & 0xFFU);
    ipc_payload[11] = (uint8_t)((offset >> 24) & 0xFFU);
    uint32_t result = 0xFFFFFFFFU;
    send_ipc_cmd(s->ipc, IPC_CMD_SET_GAIN, ipc_payload, sizeof(ipc_payload), &result);

    log_info("SET_GAIN ch=%u gain=0x%08x offset=0x%08x", ch, gain, offset);
    send_status(fd, s);
}

/* SWAP (0x60): atomic double-buffer swap.
 * Flips active/inactive buffer, reprograms DMA source address, sends CMD_SWAP to Core 1.
 * No payload required. */
static void handle_swap(int fd, server_t *s,
                        const uint8_t *payload, uint32_t plen)
{
    (void)payload; (void)plen;

    /* Flip active buffer */
    s->active_buf ^= 1;

    /* New active buffer's physical address */
    uint32_t new_active_phys = (s->active_buf == 0) ?
                                (uint32_t)BUF_A_PHYS : (uint32_t)BUF_B_PHYS;
    uint32_t new_active_size = (s->active_buf == 0) ?
                                s->buf_a_size : s->buf_b_size;

    /* Reprogram DMA source to the newly active buffer (channel 0 by default) */
    if (new_active_size > 0U) {
        if (dma_transfer(s->dma_base, s->pl_base, 0U,
                         new_active_phys,
                         (new_active_size + 7U) & ~7U) < 0) {
            s->active_buf ^= 1;  /* revert flip — DMA failed, keep old buffer active */
            s->error_count++;
            send_error(fd, ERR_DMA_FAILED, "SWAP DMA failed — buffer swap reverted");
            return;
        }
    }

    /* Notify Core 1 */
    uint8_t ipc_payload[1] = { (uint8_t)(s->active_buf & 0x01U) };
    uint32_t result = 0xFFFFFFFFU;
    if (send_ipc_cmd(s->ipc, IPC_CMD_SWAP,
                     ipc_payload, sizeof(ipc_payload), &result) < 0) {
        log_err("SWAP IPC timeout (non-fatal)");
    }

    log_info("SWAP: active buffer is now %s",
           s->active_buf == 0 ? "A" : "B");
    send_status(fd, s);
}

/* GET_STATUS (0x70): return 32-byte STATUS struct immediately */
static void handle_get_status(int fd, server_t *s,
                               const uint8_t *payload, uint32_t plen)
{
    (void)payload; (void)plen;
    send_status(fd, s);
}

/* PRELOAD (0x80): load waveform binary from SD card into a DDR slot.
 * Payload: len[2 LE] + filename[len-1] + slot_id[1]
 * Loads /mnt/sdcard/<filename> into DDR at SLOT_BASE + slot_id * SLOT_SIZE. */
static void handle_preload(int fd, server_t *s,
                           const uint8_t *payload, uint32_t plen)
{
    if (plen < 3U) {
        s->error_count++;
        send_error(fd, ERR_INVALID_PARAM,
                   "PRELOAD payload too short (need len[2]+filename+slot_id)");
        return;
    }

    uint16_t name_len = (uint16_t)payload[0] | ((uint16_t)payload[1] << 8);

    if ((uint32_t)name_len + 3U > plen || name_len == 0U ||
        name_len > MAX_FILENAME_LEN) {
        s->error_count++;
        send_error(fd, ERR_INVALID_PARAM,
                   "PRELOAD invalid filename length");
        return;
    }

    uint8_t slot_id = payload[2U + name_len];
    if (slot_id >= SLOT_COUNT) {
        s->error_count++;
        send_error(fd, ERR_SLOT_INVALID, "PRELOAD slot_id out of range (0–7)");
        return;
    }

    /* Reject path traversal: filename must be a flat name with no '/' */
    const char *raw_name = (const char *)(payload + 2U);
    for (uint16_t i = 0; i < name_len; i++) {
        if (raw_name[i] == '/') {
            s->error_count++;
            send_error(fd, ERR_INVALID_PARAM,
                       "PRELOAD filename must not contain '/' (no path traversal)");
            return;
        }
    }

    char filename[MAX_FILENAME_LEN + 64];
    snprintf(filename, sizeof(filename), "/run/media/BOOT-mmcblk0p1/%.*s",
             (int)name_len, raw_name);

    log_info("PRELOAD slot=%u from %s", slot_id, filename);

    int file_fd = open(filename, O_RDONLY);
    if (file_fd < 0) {
        s->error_count++;
        char errmsg[512];
        snprintf(errmsg, sizeof(errmsg), "PRELOAD cannot open %s: %s",
                 filename, strerror(errno));
        send_error(fd, ERR_FILE_OPEN, errmsg);
        return;
    }

    struct stat st;
    if (fstat(file_fd, &st) < 0) {
        close(file_fd);
        s->error_count++;
        char errmsg[128];
        snprintf(errmsg, sizeof(errmsg), "PRELOAD fstat failed: %s", strerror(errno));
        send_error(fd, ERR_FILE_READ, errmsg);
        return;
    }
    uint32_t file_size = (uint32_t)st.st_size;

    if (file_size == 0U || file_size > SLOT_SIZE) {
        close(file_fd);
        s->error_count++;
        send_error(fd, ERR_INVALID_PARAM,
                   "PRELOAD file size out of range (1 byte to 16 MB)");
        return;
    }

    /* Calculate DDR destination: slot_mem is mmap'd at SLOT_BASE_PHYS */
    uint8_t *dst = (uint8_t *)s->slot_mem + (uint32_t)slot_id * SLOT_SIZE;
    uint32_t dst_phys = (uint32_t)SLOT_BASE_PHYS + (uint32_t)slot_id * SLOT_SIZE;

    ssize_t nr_total = 0;
    while ((uint32_t)nr_total < file_size) {
        ssize_t nr = read(file_fd, dst + nr_total, file_size - (uint32_t)nr_total);
        if (nr <= 0) break;
        nr_total += nr;
    }
    close(file_fd);

    if (nr_total != (ssize_t)file_size) {
        s->error_count++;
        send_error(fd, ERR_FILE_READ, "PRELOAD read failed — partial or error");
        return;
    }
    __sync_synchronize();

    s->slot_valid[slot_id] = 1;
    s->slot_size[slot_id]  = file_size;

    log_info("PRELOAD slot=%u phys=0x%08x size=%u bytes",
           slot_id, dst_phys, file_size);
    send_status(fd, s);
}

/* PLAY_SLOT (0x81): trigger DMA from a pre-loaded DDR slot to PL FIFOs.
 * Payload: slot_id[1] */
static void handle_play_slot(int fd, server_t *s,
                              const uint8_t *payload, uint32_t plen)
{
    if (plen < 1U) {
        s->error_count++;
        send_error(fd, ERR_INVALID_PARAM, "PLAY_SLOT payload too short (need slot_id)");
        return;
    }

    uint8_t slot_id = payload[0];
    if (slot_id >= SLOT_COUNT) {
        s->error_count++;
        send_error(fd, ERR_SLOT_INVALID, "PLAY_SLOT slot_id out of range (0–7)");
        return;
    }
    if (!s->slot_valid[slot_id]) {
        s->error_count++;
        send_error(fd, ERR_SLOT_INVALID, "PLAY_SLOT slot not loaded (use PRELOAD first)");
        return;
    }

    uint32_t slot_phys = (uint32_t)SLOT_BASE_PHYS + (uint32_t)slot_id * SLOT_SIZE;
    uint32_t dma_len   = (s->slot_size[slot_id] + 7U) & ~7U;

    if (dma_transfer(s->dma_base, s->pl_base, 0U, slot_phys, dma_len) < 0) {
        s->error_count++;
        send_error(fd, ERR_DMA_FAILED, "PLAY_SLOT DMA transfer failed");
        return;
    }

    log_info("PLAY_SLOT slot=%u phys=0x%08x len=%u",
           slot_id, slot_phys, dma_len);
    send_status(fd, s);
}

/* DELETE_SLOT (0x83): free a DDR slot entry.
 * Payload: slot_id[1] — marks slot as invalid (does not zero DDR). */
static void handle_delete_slot(int fd, server_t *s,
                                const uint8_t *payload, uint32_t plen)
{
    if (plen < 1U) {
        s->error_count++;
        send_error(fd, ERR_INVALID_PARAM, "DELETE_SLOT payload too short (need slot_id)");
        return;
    }
    uint8_t slot_id = payload[0];
    if (slot_id >= SLOT_COUNT) {
        s->error_count++;
        send_error(fd, ERR_SLOT_INVALID, "DELETE_SLOT slot_id out of range (0–7)");
        return;
    }
    s->slot_valid[slot_id] = 0;
    s->slot_size[slot_id]  = 0U;
    log_info("DELETE_SLOT slot=%u freed", slot_id);
    send_status(fd, s);
}

/* =========================================================================
 * Client connection handler
 * ========================================================================= */

static void handle_client(int cli_fd, server_t *s) {
    log_info("Client connected");
    uint8_t  hdr[CMD_HDR_LEN];
    uint8_t *payload = NULL;
    uint32_t payload_cap = 0U;

    while (1) {
        /* Cooperative shutdown — without this, a persistent command flood
         * keeps the per-client loop alive through SIGTERM (C5 in NLM review). */
        if (g_stop) {
            log_info("Client loop exiting on shutdown signal");
            break;
        }

        /* Read 4-byte command header */
        if (tcp_readn(cli_fd, hdr, CMD_HDR_LEN) < 0) {
            log_info("Client disconnected (header read)");
            break;
        }

        uint8_t  cmd    = hdr[0];
        /* uint8_t  flags  = hdr[1]; */
        uint32_t plen   = (uint32_t)hdr[2] | ((uint32_t)hdr[3] << 8);

        /* Read payload if present */
        if (plen > 0U) {
            if (plen > payload_cap) {
                free(payload);
                payload = malloc(plen);
                if (!payload) {
                    log_err("OOM for %u-byte payload", plen);
                    break;
                }
                payload_cap = plen;
            }
            if (tcp_readn(cli_fd, payload, plen) < 0) {
                log_info("Client disconnected (payload read)");
                break;
            }
        }

        log_info("CMD=0x%02x len=%u", cmd, plen);

        switch (cmd) {
        case CMD_UPLOAD:
            handle_upload(cli_fd, s, payload, plen);
            break;
        case CMD_UPLOAD_LZ4:
            handle_upload_lz4(cli_fd, s, payload, plen);
            break;
        case CMD_START:
            handle_start(cli_fd, s, payload, plen);
            break;
        case CMD_STOP:
            handle_stop(cli_fd, s, payload, plen);
            break;
        case CMD_DELTA_UPDATE:
            handle_delta_update(cli_fd, s, payload, plen);
            break;
        case CMD_SET_TRIGGER:
            handle_set_trigger(cli_fd, s, payload, plen);
            break;
        case CMD_SET_GAIN:
            handle_set_gain(cli_fd, s, payload, plen);
            break;
        case CMD_SWAP:
            handle_swap(cli_fd, s, payload, plen);
            break;
        case CMD_GET_STATUS:
            handle_get_status(cli_fd, s, payload, plen);
            break;
        case CMD_PRELOAD:
            handle_preload(cli_fd, s, payload, plen);
            break;
        case CMD_PLAY_SLOT:
            handle_play_slot(cli_fd, s, payload, plen);
            break;
        case CMD_DELETE_SLOT:
            handle_delete_slot(cli_fd, s, payload, plen);
            break;
        default:
            s->error_count++;
            send_error(cli_fd, ERR_INVALID_CMD, "Unknown command code");
            break;
        }

        /* Shrink payload buffer if current message is much smaller than allocated */
        if (payload_cap > 4096U && plen < payload_cap / 4U) {
            uint32_t new_cap = plen * 2U < 4096U ? 4096U : plen * 2U;
            uint8_t *shrunk = realloc(payload, new_cap);
            if (shrunk) {
                payload = shrunk;
                payload_cap = new_cap;
            }
        }
    }

    free(payload);
    log_info("Client session ended");
}

/* =========================================================================
 * TCP server accept loop
 * ========================================================================= */

static void run_server(server_t *s) {
    int srv_fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (srv_fd < 0) {
        log_err("socket() failed: %s", strerror(errno));
        return;
    }

    int one = 1;
    setsockopt(srv_fd, SOL_SOCKET,  SO_REUSEADDR, &one, sizeof(one));
    setsockopt(srv_fd, IPPROTO_TCP, TCP_NODELAY,  &one, sizeof(one));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family      = AF_INET;
    addr.sin_addr.s_addr = INADDR_ANY;
    addr.sin_port        = htons(TCP_PORT);

    if (bind(srv_fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        log_err("bind() port %d: %s", TCP_PORT, strerror(errno));
        close(srv_fd);
        return;
    }
    if (listen(srv_fd, 1) < 0) {
        log_err("listen(): %s", strerror(errno));
        close(srv_fd);
        return;
    }
    log_info("Listening on TCP port %d (debug=%d)", TCP_PORT, g_log_debug);

    while (!g_stop) {
        struct sockaddr_in cli_addr;
        socklen_t cli_len = sizeof(cli_addr);
        int cli_fd = accept(srv_fd, (struct sockaddr *)&cli_addr, &cli_len);
        if (cli_fd < 0) {
            if (errno == EINTR) {
                continue;
            }
            log_err("accept(): %s", strerror(errno));
            continue;
        }

        /* Per-client socket options: 30 s recv timeout + TCP keepalive.
         * Keepalive protects against dead-peer hangs during long uploads.
         */
        struct timeval rcv_to = { .tv_sec = 30, .tv_usec = 0 };
        setsockopt(cli_fd, SOL_SOCKET, SO_RCVTIMEO, &rcv_to, sizeof(rcv_to));
        int ka = 1;
        setsockopt(cli_fd, SOL_SOCKET, SO_KEEPALIVE, &ka, sizeof(ka));
        int one_client = 1;
        setsockopt(cli_fd, IPPROTO_TCP, TCP_NODELAY, &one_client, sizeof(one_client));

        char ip[INET_ADDRSTRLEN];
        inet_ntop(AF_INET, &cli_addr.sin_addr, ip, sizeof(ip));
        log_info("Connection from %s:%d", ip, ntohs(cli_addr.sin_port));
        handle_client(cli_fd, s);
        close(cli_fd);
    }
    log_info("server loop exiting (g_stop=1)");
    close(srv_fd);
}

/* =========================================================================
 * Core 1 boot helpers (unchanged from Phase 23 awg_amp_daemon.c)
 * ========================================================================= */

static int load_elf(const char *path, void *core1_mem, uint32_t *entry_out) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        log_err("Cannot open firmware %s: %s",
                path, strerror(errno));
        return -1;
    }
    Elf32_Ehdr ehdr;
    if (read(fd, &ehdr, sizeof(ehdr)) != sizeof(ehdr) ||
        memcmp(ehdr.e_ident, ELFMAG, SELFMAG) != 0 ||
        ehdr.e_type != ET_EXEC || ehdr.e_machine != EM_ARM) {
        log_err("Invalid ARM ELF: %s", path);
        close(fd);
        return -1;
    }
    log_info("ELF: entry=0x%08x, %u segments",
           ehdr.e_entry, ehdr.e_phnum);
    for (int i = 0; i < ehdr.e_phnum; i++) {
        Elf32_Phdr phdr;
        off_t phoff = (off_t)ehdr.e_phoff + (off_t)i * sizeof(Elf32_Phdr);
        if (lseek(fd, phoff, SEEK_SET) < 0 ||
            read(fd, &phdr, sizeof(phdr)) != sizeof(phdr)) {
            log_err("Cannot read pheader %d", i);
            close(fd);
            return -1;
        }
        if (phdr.p_type != PT_LOAD || phdr.p_filesz == 0) {
            continue;
        }
        if (phdr.p_paddr < CORE1_LOAD_ADDR ||
            phdr.p_paddr + phdr.p_filesz > CORE1_LOAD_ADDR + CORE1_RESERVED_LEN) {
            log_err("Segment 0x%08x outside Core 1 region",
                    phdr.p_paddr);
            close(fd);
            return -1;
        }
        uint8_t *dest = (uint8_t *)core1_mem + (phdr.p_paddr - CORE1_LOAD_ADDR);
        if (lseek(fd, phdr.p_offset, SEEK_SET) < 0 ||
            (ssize_t)phdr.p_filesz != read(fd, dest, phdr.p_filesz)) {
            log_err("Failed to load segment %d", i);
            close(fd);
            return -1;
        }
        if (phdr.p_memsz > phdr.p_filesz) {
            memset(dest + phdr.p_filesz, 0, phdr.p_memsz - phdr.p_filesz);
        }
        log_info("  Segment: paddr=0x%08x size=0x%x",
               phdr.p_paddr, phdr.p_filesz);
    }
    *entry_out = ehdr.e_entry;
    close(fd);
    __sync_synchronize();
    return 0;
}

static int release_core1(uint32_t entry_addr) {
    int devmem = open("/dev/mem", O_RDWR | O_SYNC);
    if (devmem < 0) {
        log_err("/dev/mem: %s", strerror(errno));
        return -1;
    }
    void *ocram = mmap(NULL, OCR_LEN, PROT_READ | PROT_WRITE,
                       MAP_SHARED, devmem, OCR_BASE);
    if (ocram == MAP_FAILED) {
        close(devmem);
        return -1;
    }
    uint32_t off = (uint32_t)(OCR_CORE1_WAKEUP - OCR_BASE);
    *((volatile uint32_t *)((uint8_t *)ocram + off)) = entry_addr;
    __sync_synchronize();
#ifdef __arm__
    __asm__ volatile ("sev" ::: "memory");
#endif
    __sync_synchronize();
    log_info("Spin-table[0x%08lx] = 0x%08x → SEV",
           (unsigned long)OCR_CORE1_WAKEUP, entry_addr);
    munmap(ocram, OCR_LEN);
    close(devmem);
    return 0;
}

static int wait_core1_ready(volatile ipc_t *ipc, int timeout_ms) {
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

static int check_fpga_operating(void) {
    FILE *f = fopen("/sys/class/fpga_manager/fpga0/state", "r");
    if (!f) {
        log_err("FPGA manager not found: %s", strerror(errno));
        return 0;
    }
    char state[64];
    memset(state, 0, sizeof(state));
    if (!fgets(state, sizeof(state), f)) {
        fclose(f);
        log_err("Cannot read FPGA state");
        return 0;
    }
    fclose(f);
    state[strcspn(state, "\n\r")] = '\0';
    if (strcmp(state, "operating") != 0) {
        log_err("FPGA not operating (state='%s')", state);
        return 0;
    }
    log_info("FPGA state: operating");
    return 1;
}

static int wait_fpga_operating_poll(int timeout_s)
{
    for (int i = 0; i < timeout_s; i++) {
        sleep(1);
        FILE *f = fopen("/sys/class/fpga_manager/fpga0/state", "r");
        if (!f) continue;
        char state[64] = {0};
        fgets(state, sizeof(state), f);
        fclose(f);
        state[strcspn(state, "\n\r")] = '\0';
        if (strcmp(state, "operating") == 0)
            return 1;
    }
    return 0;
}

/* Load the UFIS-NA bitstream from the given .bin file.
 *
 * Root cause of cold-reboot AXI hang: BOOT.BIN may carry an old bitstream.
 * fpga_manager reports "operating" for ANY loaded bitstream — not specifically
 * the UFIS-NA one.  If the wrong bitstream is running it may accept the AXI
 * address phase (ARREADY asserted combinatorially) but never drive RVALID,
 * stalling the Zynq PS indefinitely with no signal delivered.
 *
 * Fix: always reload from the SD card FAT partition before any PL register
 * access.  Loading is idempotent (~3 s) and guarantees the correct bitstream.
 *
 * Primary method: fpgautil (PetaLinux userspace tool).
 * Fallback: write directly through fpga_manager sysfs.
 */
static int try_load_bitstream_from_sd(const char *bin_path)
{
    if (access(bin_path, R_OK) != 0) {
        log_warn("Bitstream not found at %s: %s", bin_path, strerror(errno));
        return 0;
    }

    /* Validate path: reject characters that would break shell quoting */
    for (const char *p = bin_path; *p; p++) {
        char c = *p;
        if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
              (c >= '0' && c <= '9') || c == '/' || c == '-' ||
              c == '_' || c == '.' || c == '@')) {
            log_err("Bitstream path contains invalid character '%c' — refusing", c);
            return 0;
        }
    }

    log_info("Loading UFIS-NA bitstream from: %s", bin_path);

    char cmd[512];
    snprintf(cmd, sizeof(cmd), "fpgautil -b '%s' -f Full 2>&1", bin_path);
    int rc = system(cmd);
    if (rc == 0) {
        if (wait_fpga_operating_poll(20)) {
            log_info("Bitstream loaded via fpgautil — FPGA operating");
            return 1;
        }
        log_err("fpgautil exited 0 but FPGA did not reach operating state");
        return 0;
    }
    log_warn("fpgautil failed (rc=%d) — falling back to sysfs method", rc);

    /* Sysfs fallback: bitstream must reside in /lib/firmware/ */
    snprintf(cmd, sizeof(cmd), "cp '%s' '%s'", bin_path, BITSTREAM_LIB_PATH);
    if (system(cmd) != 0) {
        log_err("Cannot copy bitstream to %s", BITSTREAM_LIB_PATH);
        return 0;
    }
    FILE *f = fopen("/sys/class/fpga_manager/fpga0/flags", "w");
    if (f) { fputs("0\n", f); fclose(f); }
    f = fopen("/sys/class/fpga_manager/fpga0/firmware", "w");
    if (!f) {
        log_err("Cannot write fpga_manager firmware sysfs: %s", strerror(errno));
        return 0;
    }
    fputs("ufis_na_awg.bin\n", f);
    fclose(f);
    if (wait_fpga_operating_poll(20)) {
        log_info("Bitstream loaded via sysfs — FPGA operating");
        return 1;
    }
    log_err("Sysfs bitstream load failed — FPGA did not reach operating state");
    return 0;
}

/* =========================================================================
 * Main
 * ========================================================================= */

int main(int argc, char *argv[]) {
    /* Line-buffer stdout: when systemd redirects us to journald it becomes a
     * pipe and therefore fully buffered by default — log lines would be lost
     * on an unclean crash even with our fflush() in log_msg() (W3 in NLM). */
    setlinebuf(stdout);

    const char *firmware = "/lib/firmware/awg_core1.elf";
    const char *fpga_bin = BITSTREAM_SD_PATH;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--firmware") == 0 && i + 1 < argc) {
            firmware = argv[++i];
        } else if (strcmp(argv[i], "--fpga-bin") == 0 && i + 1 < argc) {
            fpga_bin = argv[++i];
        } else if (strcmp(argv[i], "--debug") == 0) {
            g_log_debug = 1;
        }
    }

    /* Debug from environment too (systemd-friendly). */
    const char *dbg = getenv("UFIS_DEBUG");
    if (dbg && (dbg[0] == '1' || dbg[0] == 'y' || dbg[0] == 'Y')) {
        g_log_debug = 1;
    }

    /* Clean-shutdown handlers — SIGPIPE ignored so closed clients don't kill us. */
    struct sigaction sa_stop = { .sa_handler = on_signal };
    sigemptyset(&sa_stop.sa_mask);
    sa_stop.sa_flags = 0;             /* interrupt syscalls so accept() returns */
    sigaction(SIGINT,  &sa_stop, NULL);
    sigaction(SIGTERM, &sa_stop, NULL);
    struct sigaction sa_ign = { .sa_handler = SIG_IGN };
    sigemptyset(&sa_ign.sa_mask);
    sigaction(SIGPIPE, &sa_ign, NULL);

    log_info("UFIS-NA AWG Server v1.5 — Phase 24 (pid=%d, debug=%d)",
             getpid(), g_log_debug);
#ifdef HAVE_LZ4
    log_info("LZ4 compression: ENABLED");
#else
    log_info("LZ4 compression: DISABLED (build with -DHAVE_LZ4 -llz4)");
#endif

    int devmem = open("/dev/mem", O_RDWR | O_SYNC);
    if (devmem < 0) {
        log_err("Cannot open /dev/mem: %s", strerror(errno));
        return 1;
    }

    /* Map Core 1 DDR (firmware load) */
    void *core1_mem = mmap(NULL, CORE1_RESERVED_LEN,
                           PROT_READ | PROT_WRITE, MAP_SHARED,
                           devmem, CORE1_LOAD_ADDR);
    if (core1_mem == MAP_FAILED) {
        log_err("Core 1 mmap: %s", strerror(errno));
        close(devmem);
        return 1;
    }

    /* Map IPC */
    volatile ipc_t *ipc = mmap(NULL, IPC_LEN,
                                PROT_READ | PROT_WRITE, MAP_SHARED,
                                devmem, IPC_BASE_ADDR);
    if (ipc == MAP_FAILED) {
        log_err("IPC mmap: %s", strerror(errno));
        munmap(core1_mem, CORE1_RESERVED_LEN);
        close(devmem);
        return 1;
    }

    /* Map waveform buffers A and B (safe before FPGA check — DDR only) */
    void *buf_a = mmap(NULL, BUF_LEN, PROT_READ | PROT_WRITE, MAP_SHARED,
                       devmem, BUF_A_PHYS);
    void *buf_b = mmap(NULL, BUF_LEN, PROT_READ | PROT_WRITE, MAP_SHARED,
                       devmem, BUF_B_PHYS);
    if (buf_a == MAP_FAILED || buf_b == MAP_FAILED) {
        log_err("Buffer mmap: %s", strerror(errno));
        munmap(core1_mem, CORE1_RESERVED_LEN);
        munmap((void *)ipc, IPC_LEN);
        close(devmem);
        return 1;
    }

    /* Map SD card preload slot region (DDR — safe before FPGA check) */
    void *slot_mem = mmap(NULL, (size_t)SLOT_COUNT * SLOT_SIZE,
                          PROT_READ | PROT_WRITE, MAP_SHARED,
                          devmem, SLOT_BASE_PHYS);
    if (slot_mem == MAP_FAILED) {
        log_err("Slot mmap: %s", strerror(errno));
        munmap(core1_mem, CORE1_RESERVED_LEN);
        munmap((void *)ipc, IPC_LEN);
        munmap(buf_a, BUF_LEN);
        munmap(buf_b, BUF_LEN);
        close(devmem);
        return 1;
    }

    /* Always reload the UFIS-NA bitstream from SD card before mapping PL
     * registers.  fpga_manager reports "operating" for any loaded bitstream —
     * not specifically the UFIS-NA one.  After cold reboot, BOOT.BIN may carry
     * a stale bitstream that accepts AXI address-phase but never drives RVALID,
     * hanging the PS bus with no SIGBUS delivered.  Reloading from SD card is
     * idempotent (~3 s) and eliminates the ambiguity.
     * Override path with --fpga-bin <file> if SD card is not mounted. */
    if (!try_load_bitstream_from_sd(fpga_bin)) {
        log_warn("Auto-load failed — checking existing FPGA state");
        if (!check_fpga_operating()) {
            log_err("FPGA not operating. Copy ufis_na_awg.bin to SD card (%s).",
                    BITSTREAM_SD_PATH);
            return 1;
        }
        log_warn("Proceeding with existing bitstream; MAGIC check follows");
    }

    /* Map AXI DMA and PL registers (only after FPGA is operating) */
    void *dma_base = mmap(NULL, DMA_REG_LEN, PROT_READ | PROT_WRITE, MAP_SHARED,
                          devmem, DMA_BASE_PHYS);
    void *pl_base  = mmap(NULL, PL_AXI_LEN,  PROT_READ | PROT_WRITE, MAP_SHARED,
                          devmem, PL_AXI_PHYS);
    if (dma_base == MAP_FAILED || pl_base == MAP_FAILED) {
        log_err("PL/DMA mmap: %s", strerror(errno));
        return 1;
    }

    close(devmem);  /* mappings remain valid after fd close */

    /* Verify correct UFIS-NA bitstream */
    uint32_t magic = pl_rd(pl_base, PL_MAGIC_OFF);
    if (magic != PL_MAGIC_VALUE) {
        log_err("PL MAGIC 0x%08x ≠ 0x%08x — wrong bitstream",
                magic, (uint32_t)PL_MAGIC_VALUE);
        return 1;
    }
    log_info("PL MAGIC OK (0x%08x)", magic);

    /* ---- Boot Core 1 ---- */
    __sync_synchronize();
    int core1_already_up = (ipc->core1_status == STATUS_READY ||
                             ipc->core1_status == STATUS_RUNNING);

    if (core1_already_up) {
        log_info("Core 1 already running (status=0x%08x)",
               ipc->core1_status);
    } else {
        log_info("Loading Core 1 firmware: %s", firmware);
        uint32_t elf_entry = CORE1_LOAD_ADDR;
        if (load_elf(firmware, core1_mem, &elf_entry) < 0) {
            return 1;
        }
        if (release_core1(elf_entry) < 0) {
            return 1;
        }
        log_info("Waiting for Core 1 READY (up to 10 s)...");
        if (wait_core1_ready(ipc, 10000) < 0) {
            log_err("WARNING: Core 1 not ready "
                    "(status=0x%08x) — continuing", ipc->core1_status);
        } else {
            log_info("Core 1 READY");
        }
    }

    /* Initialize DACs via PL SPI master */
    log_info("Initializing DACs...");
    for (int dac = 0; dac <= 1; dac++) {
        if (pl_spi_write(pl_base, dac, 0x00, 0x00) < 0 ||
            pl_spi_write(pl_base, dac, 0x00, 0x20) < 0) {
            log_err("DAC %d reset sequence failed — SPI timeout", dac);
            return 1;
        }
        usleep(2000);
        if (pl_spi_write(pl_base, dac, 0x01, 0x84) < 0 ||
            pl_spi_write(pl_base, dac, 0x02, 0x00) < 0 ||
            pl_spi_write(pl_base, dac, 0x03, 0x0F) < 0 ||
            pl_spi_write(pl_base, dac, 0x04, 0x00) < 0 ||
            pl_spi_write(pl_base, dac, 0x05, 0x0F) < 0 ||
            pl_spi_write(pl_base, dac, 0x06, 0x00) < 0 ||
            pl_spi_write(pl_base, dac, 0x07, 0x00) < 0 ||
            pl_spi_write(pl_base, dac, 0x08, 0x00) < 0 ||
            pl_spi_write(pl_base, dac, 0x09, 0x00) < 0 ||
            pl_spi_write(pl_base, dac, 0x0A, 0x00) < 0) {
            log_err("DAC %d init sequence failed — SPI timeout", dac);
            return 1;
        }
    }
    log_info("DACs initialized");

    /* Build server state */
    server_t s;
    memset(&s, 0, sizeof(s));
    s.ipc       = ipc;
    s.dma_base  = dma_base;
    s.pl_base   = pl_base;
    s.buf_a     = buf_a;
    s.buf_b     = buf_b;
    s.slot_mem  = slot_mem;
    s.active_buf = 0;  /* Buffer A active at startup */

    /* Enter TCP server loop — returns on SIGINT/SIGTERM (g_stop). */
    run_server(&s);

    /* Orderly shutdown — reachable on SIGINT/SIGTERM. */
    log_info("shutting down cleanly (uploads=%u, errors=%u)",
             s.upload_count, s.error_count);
    munmap(core1_mem, CORE1_RESERVED_LEN);
    munmap((void *)ipc, IPC_LEN);
    munmap(buf_a, BUF_LEN);
    munmap(buf_b, BUF_LEN);
    munmap(slot_mem, (size_t)SLOT_COUNT * SLOT_SIZE);
    munmap(dma_base, DMA_REG_LEN);
    munmap(pl_base, PL_AXI_LEN);
    return 0;
}
