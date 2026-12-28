/*
 * qspi_xip_test.c
 * Cortex-M33 (Arm Corstone SSE-200) test firmware for EF_QSPI_XIP_CTRL_AHBL
 * with SST26VF064B (8 MB, 3.3V) on AMD/Xilinx Kria KV260.
 *
 * Conventions follow your RTC porting firmware:
 *   - ARMv8-M addresses, volatile memory-mapped access macro (IOM32/IOM16/IOM8)
 *   - printf() routed to UART0 (captured by cmsdk_uart_capture in Tcl Console)
 *   - Disable systick_config() in simulation to avoid slowing down xsim!
 *
 * IMPORTANT: Adjust QSPI_XIP_BASE to match the ACTUAL address decoded in
 *            sse200_kv260_top.v (or Code Expansion AHB for real XIP execution):
 *              - Option A (mstexpl, data-only): 0x41000000UL (NS) / 0x51000000UL (S)
 *              - Option C (CODE_EXP, true XIP): 0x00800000UL (NS) / 0x10800000UL (S)
 */

#include <stdint.h>
#include <stdio.h>

/* Set to match your SSE-200 address map */
#ifndef QSPI_XIP_BASE
#define QSPI_XIP_BASE   0x41000000UL
#endif

/* Cache geometry of EF_QSPI_XIP_CTRL_AHBL default instantiation */
#define QSPI_NUM_LINES  16U
#define QSPI_LINE_SIZE  32U
#define QSPI_CACHE_SIZE (QSPI_NUM_LINES * QSPI_LINE_SIZE) /* 0x200 bytes */

/* Volatile I/O macros (ARMv8-M safe) */
#define IOM32(addr)     (*(volatile uint32_t *)(addr))
#define IOM16(addr)     (*(volatile uint16_t *)(addr))
#define IOM8(addr)      (*(volatile uint8_t  *)(addr))

/* Optional Cortex-M33 DWT cycle counter for miss vs hit latency measurement */
#define DEMCR           IOM32(0xE000EDFCUL)
#define DWT_CTRL        IOM32(0xE0001000UL)
#define DWT_CYCCNT      IOM32(0xE0001004UL)
#define DEMCR_TRCENA    (1UL << 24)
#define DWT_CYCCNTENA   (1UL << 0)

/* Adjust to match your SSE-200 BSP/UART driver init if needed */
/* extern void uart_init(void); */
/* #define ENABLE_SYSTICK 0 */   /* Keep 0 for fast RTL simulation */
/* #define TEST_XIP_EXEC  0 */   /* Enable ONLY when mapped in Code region (0x0080_0000) */
/* #define TEST_WRITE_BUSFAULT 0 */ /* Enable only with BusFault handler & ERROR_ON_WRITE=1 */

static int pass_cnt = 0;
static int fail_cnt = 0;

static void check_u32(const char *name, uint32_t actual, uint32_t expected) {
    if (actual == expected) {
        pass_cnt++;
        printf("[PASS] %s: 0x%08lX\n", name, (unsigned long)actual);
    } else {
        fail_cnt++;
        printf("[FAIL] %s: got 0x%08lX exp 0x%08lX\n",
               name, (unsigned long)actual, (unsigned long)expected);
    }
}

static void check_u16(const char *name, uint16_t actual, uint16_t expected) {
    if (actual == expected) {
        pass_cnt++;
        printf("[PASS] %s: 0x%04X\n", name, (unsigned int)actual);
    } else {
        fail_cnt++;
        printf("[FAIL] %s: got 0x%04X exp 0x%04X\n",
               name, (unsigned int)actual, (unsigned int)expected);
    }
}

static void check_u8(const char *name, uint8_t actual, uint8_t expected) {
    if (actual == expected) {
        pass_cnt++;
        printf("[PASS] %s: 0x%02X\n", name, (unsigned int)actual);
    } else {
        fail_cnt++;
        printf("[FAIL] %s: got 0x%02X exp 0x%02X\n",
               name, (unsigned int)actual, (unsigned int)expected);
    }
}

static void dwt_enable(void) {
    DEMCR |= DEMCR_TRCENA;
    DWT_CYCCNT = 0U;
    DWT_CTRL |= DWT_CYCCNTENA;
}

int main(void) {
    uint32_t t0, t1, cyc_cold, cyc_hit, cyc_evict;
    uint32_t v;

    /* uart_init(); */
    /* Do NOT call systick_config() in RTL simulation */

    printf("=== EF_QSPI_XIP_CTRL_AHBL Cortex-M33 Test ===\n");
    printf("QSPI_XIP_BASE = 0x%08lX (8 MB window)\n", (unsigned long)QSPI_XIP_BASE);

    dwt_enable();

    /* 1. Cold miss (triggers FLASH_RESET ~40 us + first 0xEB line fill) */
    t0 = DWT_CYCCNT;
    v = IOM32(QSPI_XIP_BASE + 0x000000UL);
    t1 = DWT_CYCCNT;
    cyc_cold = t1 - t0;
    check_u32("cold_miss_0x00", v, 0x03020100UL);
    printf("[INFO] Cold miss + reset cycles = %lu\n", (unsigned long)cyc_cold);

    /* 2. Cache hit (same 32-byte line) */
    t0 = DWT_CYCCNT;
    v = IOM32(QSPI_XIP_BASE + 0x000004UL);
    t1 = DWT_CYCCNT;
    cyc_hit = t1 - t0;
    check_u32("cache_hit_0x04", v, 0x07060504UL);
    printf("[INFO] Cache hit cycles = %lu\n", (unsigned long)cyc_hit);
    if (cyc_hit < cyc_cold) {
        pass_cnt++;
        printf("[PASS] hit_faster_than_cold_miss\n");
    } else {
        fail_cnt++;
        printf("[FAIL] hit_latency (%lu) >= cold_miss (%lu)\n",
               (unsigned long)cyc_hit, (unsigned long)cyc_cold);
    }

    /* Check remaining words in init.hex line 0 & line 1 */
    check_u32("word_0x08", IOM32(QSPI_XIP_BASE + 0x000008UL), 0x0B0A0908UL);
    check_u32("word_0x0C", IOM32(QSPI_XIP_BASE + 0x00000CUL), 0x0F0E0D0CUL);
    check_u32("word_0x20", IOM32(QSPI_XIP_BASE + 0x000020UL), 0x23222120UL);
    check_u32("word_0x24", IOM32(QSPI_XIP_BASE + 0x000024UL), 0x27262524UL);

    /* 3. Tag mismatch / eviction test (+0x200 = NUM_LINES * LINE_SIZE) */
    t0 = DWT_CYCCNT;
    v = IOM32(QSPI_XIP_BASE + QSPI_CACHE_SIZE);
    t1 = DWT_CYCCNT;
    cyc_evict = t1 - t0;
    check_u32("evict_0x200", v, 0x44556677UL);
    printf("[INFO] Eviction miss cycles = %lu\n", (unsigned long)cyc_evict);

    /* Re-read 0x000000 -> evicted, should refill and return original word */
    check_u32("refill_0x00", IOM32(QSPI_XIP_BASE + 0x000000UL), 0x03020100UL);

    /* 4. 8 MB SST26VF064B boundary check (no 1 MB wrap-around) */
    check_u32("above_1MB_0x100000", IOM32(QSPI_XIP_BASE + 0x100000UL), 0xDEADBEEFUL);
    check_u32("near_8MB_0x7FFFF0",  IOM32(QSPI_XIP_BASE + 0x7FFFF0UL), 0xCAFEBABEUL);
    check_u32("recheck_0x00",       IOM32(QSPI_XIP_BASE + 0x000000UL), 0x03020100UL);

    /* 5. Byte and halfword reads (lane extraction via Cortex-M33 bus interface) */
    check_u8 ("byte_0x00",     IOM8 (QSPI_XIP_BASE + 0x000000UL), 0x00U);
    check_u8 ("byte_0x01",     IOM8 (QSPI_XIP_BASE + 0x000001UL), 0x01U);
    check_u8 ("byte_0x02",     IOM8 (QSPI_XIP_BASE + 0x000002UL), 0x02U);
    check_u8 ("byte_0x03",     IOM8 (QSPI_XIP_BASE + 0x000003UL), 0x03U);
    check_u16("half_0x00",     IOM16(QSPI_XIP_BASE + 0x000000UL), 0x0100U);
    check_u16("half_0x02",     IOM16(QSPI_XIP_BASE + 0x000002UL), 0x0302U);

    /* 6. Unaligned 32-bit read (valid on Cortex-M33 only when SCB->CCR.UNALIGN_TRP == 0) */
    {
        volatile uint8_t *p = (volatile uint8_t *)(QSPI_XIP_BASE + 0x000001UL);
        uint32_t unaligned_val = *(volatile uint32_t *)p;
        check_u32("unaligned_u32_0x01", unaligned_val, 0x04030201UL);
    }

    /* 7. Read-only write safety test (with ERROR_ON_WRITE=0, must not hang or corrupt) */
    IOM32(QSPI_XIP_BASE + 0x000000UL) = 0x11223344UL;
    check_u32("ro_write_ignored_0x00", IOM32(QSPI_XIP_BASE + 0x000000UL), 0x03020100UL);

#if defined(TEST_XIP_EXEC) && (TEST_XIP_EXEC == 1)
    /*
     * Optional true XIP execution test (ONLY when QSPI is mapped in Code region
     * e.g. 0x0080_0000, NOT Peripheral XN region 0x4100_0000!).
     * Place Thumb-2 machine code at offset 0x000300 in Flash image:
     *   0x202A = movs r0, #42
     *   0x4770 = bx   lr
     * (Little-endian bytes at 0x000300: 2a 20 70 47)
     * Note: bit[0] = 1 for Thumb state!
     */
    {
        typedef uint32_t (*xip_fn_t)(void);
        xip_fn_t dummy_fn = (xip_fn_t)(QSPI_XIP_BASE + 0x000300UL + 1UL);
        uint32_t ret = dummy_fn();
        check_u32("xip_exec_dummy_fn", ret, 42UL);
    }
#endif

    printf("=== RESULT: PASS=%d FAIL=%d ===\n", pass_cnt, fail_cnt);
    if (fail_cnt == 0) {
        printf("QSPI_XIP_TEST: ALL PASSED\n");
    } else {
        printf("QSPI_XIP_TEST: FAILED\n");
    }

    while (1) {
        /* End of test */
    }
    return 0;
}
