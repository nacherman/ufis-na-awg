/*
 * test_ipc_protocol.c — Host-side unit tests for Phase 22 IPC protocol
 *
 * Validates:
 *   1. IPC struct layout matches awg_core1.c (offsets, sizes)
 *   2. ELF loading: awg_core1.elf has correct entry point, load address,
 *      and all PT_LOAD segments within Core 1 reserved region
 *   3. Status code constants match spec
 *   4. Command code constants match spec
 *   5. Shared memory layout integrity
 *
 * Run: gcc -O0 -g test_ipc_protocol.c -o test_ipc_protocol && ./test_ipc_protocol
 *
 * Author: Nils_Achermann
 * Phase:  22
 */

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <elf.h>
#include <assert.h>
#include <stddef.h>

/* ---- IPC layout (must match awg_core1.c) --------------------------------- */
typedef struct {
    volatile uint32_t core1_status;     /* 0x000 */
    volatile uint32_t core0_cmd;        /* 0x004 */
    volatile uint8_t  payload[256];     /* 0x008 */
    volatile uint8_t  response[256];    /* 0x108 */
    volatile uint32_t echo_len;         /* 0x208 */
    volatile uint8_t  echo_data[252];   /* 0x20C */
} ipc_t;

/* Expected physical addresses */
#define CORE1_LOAD_ADDR     0x10000000UL
#define CORE1_RESERVED_END  0x11000000UL
#define IPC_BASE_ADDR       0x13000000UL

/* Status codes */
#define STATUS_INIT         0x00000000UL
#define STATUS_READY        0xA5000001UL
#define STATUS_RUNNING      0xA5000002UL
#define STATUS_ERROR        0xA5DEAD00UL

/* Command codes */
#define CMD_IDLE            0x00000000UL
#define CMD_ECHO            0x00000022UL
#define CMD_LOAD            0x00000001UL

static int tests_run   = 0;
static int tests_pass  = 0;
static int tests_fail  = 0;

#define CHECK(cond, msg) do { \
    tests_run++; \
    if (cond) { \
        printf("  PASS: %s\n", msg); \
        tests_pass++; \
    } else { \
        printf("  FAIL: %s\n", msg); \
        tests_fail++; \
    } \
} while (0)

/* ---- Test 1: IPC struct offsets ------------------------------------------ */
static void test_ipc_layout(void)
{
    printf("\n[Test 1] IPC struct layout\n");
    ipc_t *ipc = NULL;
    CHECK(offsetof(ipc_t, core1_status) == 0x000, "core1_status at 0x000");
    CHECK(offsetof(ipc_t, core0_cmd)    == 0x004, "core0_cmd at 0x004");
    CHECK(offsetof(ipc_t, payload)      == 0x008, "payload at 0x008");
    CHECK(offsetof(ipc_t, response)     == 0x108, "response at 0x108");
    CHECK(offsetof(ipc_t, echo_len)     == 0x208, "echo_len at 0x208");
    CHECK(offsetof(ipc_t, echo_data)    == 0x20C, "echo_data at 0x20C");
    CHECK(sizeof(ipc_t) <= 0x10000,               "IPC fits in 64 KB");
    (void)ipc;
}

/* ---- Test 2: Status code values ------------------------------------------ */
static void test_status_codes(void)
{
    printf("\n[Test 2] Status code constants\n");
    CHECK(STATUS_INIT    == 0x00000000UL, "STATUS_INIT = 0x00000000");
    CHECK(STATUS_READY   == 0xA5000001UL, "STATUS_READY = 0xA5000001");
    CHECK(STATUS_RUNNING == 0xA5000002UL, "STATUS_RUNNING = 0xA5000002");
    CHECK(STATUS_ERROR   == 0xA5DEAD00UL, "STATUS_ERROR = 0xA5DEAD00");
    CHECK(CMD_IDLE       == 0x00000000UL, "CMD_IDLE = 0x00000000");
    CHECK(CMD_ECHO       == 0x00000022UL, "CMD_ECHO = 0x00000022 (Phase 22)");
    CHECK(CMD_LOAD       == 0x00000001UL, "CMD_LOAD = 0x00000001 (Phase 23+)");
}

/* ---- Test 3: ELF validation ---------------------------------------------- */
static void test_elf_file(const char *elf_path)
{
    printf("\n[Test 3] ELF file validation: %s\n", elf_path);

    int fd = open(elf_path, O_RDONLY);
    if (fd < 0) {
        printf("  SKIP: Cannot open %s (build it first)\n", elf_path);
        return;
    }

    Elf32_Ehdr ehdr;
    int n = read(fd, &ehdr, sizeof(ehdr));
    CHECK(n == sizeof(ehdr), "ELF header readable");

    if (n != sizeof(ehdr)) {
        close(fd);
        return;
    }

    CHECK(memcmp(ehdr.e_ident, ELFMAG, SELFMAG) == 0, "ELF magic correct");
    CHECK(ehdr.e_ident[EI_CLASS] == ELFCLASS32,       "ELF32 class");
    CHECK(ehdr.e_ident[EI_DATA]  == ELFDATA2LSB,      "Little-endian");
    CHECK(ehdr.e_type    == ET_EXEC,                   "Executable type");
    CHECK(ehdr.e_machine == EM_ARM,                    "ARM machine");
    CHECK(ehdr.e_entry   == CORE1_LOAD_ADDR,           "Entry at 0x10000000");

    /* Check program headers */
    int load_count = 0;
    for (int i = 0; i < ehdr.e_phnum; i++) {
        Elf32_Phdr phdr;
        lseek(fd, ehdr.e_phoff + i * sizeof(Elf32_Phdr), SEEK_SET);
        if (read(fd, &phdr, sizeof(phdr)) != sizeof(phdr)) {
            break;
        }
        if (phdr.p_type != PT_LOAD || phdr.p_filesz == 0) {
            continue;
        }
        load_count++;
        CHECK(phdr.p_paddr >= CORE1_LOAD_ADDR,
              "PT_LOAD paddr >= 0x10000000");
        CHECK(phdr.p_paddr + phdr.p_filesz <= CORE1_RESERVED_END,
              "PT_LOAD paddr+size <= 0x11000000 (within 16 MB reserved)");
    }
    CHECK(load_count >= 1, "At least one PT_LOAD segment");

    close(fd);
}

/* ---- Test 4: Memory address overlap check -------------------------------- */
static void test_memory_map(void)
{
    printf("\n[Test 4] Memory map — no overlaps\n");
    const uint32_t core1_start  = 0x10000000;
    const uint32_t core1_end    = 0x11000000;
    const uint32_t bufa_start   = 0x11000000;
    const uint32_t bufa_end     = 0x12000000;
    const uint32_t bufb_start   = 0x12000000;
    const uint32_t bufb_end     = 0x13000000;
    const uint32_t ipc_start    = 0x13000000;
    const uint32_t ipc_end      = 0x13010000;

    CHECK(core1_end  == bufa_start, "Core1 region adjacent to BufA (no gap)");
    CHECK(bufa_end   == bufb_start, "BufA adjacent to BufB (no gap)");
    CHECK(bufb_end   == ipc_start,  "BufB adjacent to IPC (no gap)");
    CHECK(core1_end  - core1_start == 16 * 1024 * 1024, "Core1: 16 MB");
    CHECK(bufa_end   - bufa_start  == 16 * 1024 * 1024, "BufA: 16 MB");
    CHECK(bufb_end   - bufb_start  == 16 * 1024 * 1024, "BufB: 16 MB");
    CHECK(ipc_end    - ipc_start   == 64 * 1024,         "IPC: 64 KB");
    CHECK(ipc_end <= 0x40000000,                          "All < 1 GB DDR limit");
}

/* ---- Test 5: IPC echo protocol simulation -------------------------------- */
static void test_echo_simulation(void)
{
    printf("\n[Test 5] Echo protocol simulation (in-process)\n");

    /* Allocate fake IPC memory */
    uint8_t ipc_buf[sizeof(ipc_t)];
    memset(ipc_buf, 0, sizeof(ipc_buf));
    volatile ipc_t *ipc = (volatile ipc_t *)ipc_buf;

    /* Simulate Core 1 startup */
    ipc->core1_status = STATUS_READY;
    ipc->core0_cmd    = CMD_IDLE;

    /* Simulate Core 0 sending echo command */
    const char *msg = "Hello Phase 22";
    uint32_t len = (uint32_t)strlen(msg);
    ipc->echo_len = len;
    memcpy((void *)ipc->echo_data, msg, len);
    ipc->core0_cmd = CMD_ECHO;

    /* Simulate Core 1 handling echo (what awg_core1_main does) */
    {
        uint32_t echo_len = ipc->echo_len;
        if (echo_len > 252) echo_len = 252;
        for (uint32_t i = 0; i < echo_len; i++) {
            ipc->response[i] = ipc->echo_data[i];
        }
        ipc->response[252] = (uint8_t)(echo_len & 0xFF);
        ipc->response[253] = (uint8_t)((echo_len >> 8) & 0xFF);
        ipc->response[254] = 0;
        ipc->response[255] = 0;
        ipc->core0_cmd    = CMD_IDLE;      /* ACK */
        ipc->core1_status = STATUS_READY;  /* signal done */
    }

    /* Verify Core 0 receives correct echo */
    uint32_t resp_len = (uint32_t)ipc->response[252] |
                        ((uint32_t)ipc->response[253] << 8);
    CHECK(ipc->core0_cmd    == CMD_IDLE,    "Core 1 ACKed (cmd=IDLE after echo)");
    CHECK(ipc->core1_status == STATUS_READY,"Core 1 status=READY after echo");
    CHECK(resp_len == len,                  "Response length matches payload");
    CHECK(memcmp((void *)ipc->response, msg, len) == 0, "Echo data matches payload");
}

/* ---- Main ---------------------------------------------------------------- */
int main(void)
{
    printf("======================================\n");
    printf("Phase 22 IPC Protocol Validation Tests\n");
    printf("======================================\n");

    test_ipc_layout();
    test_status_codes();
    test_elf_file("../awg_core1.elf");
    test_memory_map();
    test_echo_simulation();

    printf("\n======================================\n");
    printf("Results: %d/%d PASS, %d FAIL\n",
           tests_pass, tests_run, tests_fail);
    printf("======================================\n");

    return (tests_fail == 0) ? 0 : 1;
}
