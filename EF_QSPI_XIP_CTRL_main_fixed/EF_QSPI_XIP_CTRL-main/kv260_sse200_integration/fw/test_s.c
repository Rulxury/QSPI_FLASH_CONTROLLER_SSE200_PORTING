/*
 * ============================================================================
 * File        : test_s.c
 * Target      : Arm Corstone SSE-200 (Cortex-M33 Secure World) on Kria KV260
 * Peripheral  : EF_QSPI_XIP_CTRL_AHBL + Winbond W25Q64JV (8 MB, 3.3V)
 * Environment : SSE200_sim / SSE200_FPGA (bare-metal, no malloc, no float)
 *
 * Referensi yang dibandingkan & dipakai:
 *   [Ref 1] test_s.c PWM (SSE-200 / Cortex-M33 Secure) -> STANDAR UTAMA:
 *           test_common.h, ARMv8MBL.h, secure_printf (CMSE NSC stub),
 *           CommonInit(), printf("\r\n"), cast (unsigned long), CPU_FREQ_MHZ.
 *   [Ref 2] test_s.c RTC (Ardunesia / Cortex-M3) -> TIDAK disalin mentah:
 *           CMSDK_CM3.h, uart_stdout.h, rtcandgpioinit(), UartStdOutInit(),
 *           CLKCTRL->CLKCON, CMSDK_CACHE->SR/CCR, NVIC/RTC IRQ, SysTick IRQ.
 *   [Ref 3] test_s.c SPI (Ardunesia / Cortex-M3) -> Pola yang disaring:
 *           DIAMBIL : loop uji terbatas utk sim, log Begin/Done, cetak nilai
 *                     read vs expected saat mismatch, hindari delay besar di sim.
 *           DIBUANG : pin_list.h/spi.h, enum PCD_Register (MFRC522), FLASHCTRL,
 *                     OUTENABLESET/CLR pada CMSDK_GPIO0 (bentrok D11/B11/C11
 *                     PWM di KV260!), delay loop non-volatile `i=i+1`, dan
 *                     `char read1..read4 = 0` (risiko uninitialized & signed).
 *
 * Verified RTL baseline (EF_QSPI_XIP_CTRL_AHBL.v, EF_QSPI_XIP_CTRL.v, DMC.v):
 *   - Cache geometry  : NUM_LINES=16, LINE_SIZE=32 B (total 512 B = 0x200)
 *   - Address split   : A[1:0] ignored, A[4:2] word, A[8:5] index, A[23:9] tag
 *   - Registers/CSRs  : NONE (pure read-only XIP memory-mapped slave)
 *   - Sub-word (HSIZE): No HSIZE port; returns full aligned 32-bit word
 *   - HWRITE / HRESP  : Wrapper masks HSEL & ~HWRITE; ERROR_ON_WRITE=0 -> OKAY
 *   - Startup         : FLASH_RESET (66h/99h) + 0xEB (mode 0xA5) auto-runs on
 *                       1st cache miss (~2173 HCLK cyc cold, ~157 warm, 1 hit)
 *   - W25Q64JV array  : 8 MB (0x000000..0x7FFFFF, ADDR_MSB=22), default 0xFF
 * ============================================================================
 */

#include "test_common.h"
#include "ARMv8MBL.h"
#include <stdio.h>
#include <stdint.h>
#include <inttypes.h>

/* ----------------------------------------------------------------------------
 * Mandatory CMSE Non-Secure Callable stub (matches SSE-200 PWM test_s.c)
 * ---------------------------------------------------------------------------- */
int __attribute__((cmse_nonsecure_entry)) secure_printf(const char *str) {
    return printf(str);
}

/* ============================================================================
 * Single-Source-of-Truth Configuration (override via ARMv8MBL.h or -D flags)
 * ============================================================================ */

/* TODO: sesuaikan dengan address decode AHB Slave pada SSE-200 (bukan final!)
 *   - mstexpl PORT3 (data-only, XN):
 *       0x51000000UL (Secure) / 0x41000000UL (Non-Secure)  [jika 0x41xx/0x51xx dirutekan]
 *       0x50800000UL (Secure) / 0x40800000UL (Non-Secure)  [jika mstexpl hanya 16 MB]
 *   - AHB5 CODE_EXP (true XIP instruction fetch):
 *       0x10800000UL (Secure) / 0x00800000UL (Non-Secure)
 */
#ifndef QSPI_XIP_BASE_ADDR
#define QSPI_XIP_BASE_ADDR          (0x51000000UL)
#endif

/* Winbond W25Q64JV: 64 Mbit = 8 MB (0x000000..0x7FFFFF, ADDR_MSB = 22) */
#ifndef QSPI_FLASH_SIZE_BYTES
#define QSPI_FLASH_SIZE_BYTES       (0x00800000UL)
#endif

/* Actual parameters from EF_QSPI_XIP_CTRL_AHBL.v */
#ifndef QSPI_DMC_NUM_LINES
#define QSPI_DMC_NUM_LINES          (16U)
#endif

#ifndef QSPI_DMC_LINE_SIZE_BYTES
#define QSPI_DMC_LINE_SIZE_BYTES    (32U)
#endif

#ifndef QSPI_DMC_SIZE_BYTES
#define QSPI_DMC_SIZE_BYTES         (QSPI_DMC_NUM_LINES * QSPI_DMC_LINE_SIZE_BYTES) /* 512 B = 0x200 */
#endif

#define QSPI_WORDS_PER_LINE         (QSPI_DMC_LINE_SIZE_BYTES / 4U)

/* Clock reference (matches PWM test_s.c; adjust if sys_hclk != 50 MHz) */
#ifndef CPU_FREQ_MHZ
#define CPU_FREQ_MHZ                (50U)
#endif

/* Compile-time parameter sanity checks */
#if (QSPI_DMC_LINE_SIZE_BYTES < 16U) || ((QSPI_DMC_LINE_SIZE_BYTES % 4U) != 0U)
#error "QSPI_DMC_LINE_SIZE_BYTES must be a multiple of 4 and >= 16"
#endif

#if (QSPI_DMC_NUM_LINES < 2U) || ((QSPI_DMC_NUM_LINES & (QSPI_DMC_NUM_LINES - 1U)) != 0U)
#error "QSPI_DMC_NUM_LINES must be a power of 2 >= 2"
#endif

/* ----------------------------------------------------------------------------
 * Compile-time Feature & Safety Switches
 * ---------------------------------------------------------------------------- */
/* 0 = Simulation mode (finite run, print ** TEST PASSED/FAILED **, UartEndSimulation)
 * 1 = KV260 hardware demo mode (periodic loop with safe delay) */
#ifndef QSPI_HW_DEMO
#define QSPI_HW_DEMO                (0)
#endif

/* 1 = Measure cycles with standard Armv8-M SysTick in polling mode (TICKINT=0).
 *     Does NOT enable SysTick IRQ and does NOT touch DWT registers. */
#ifndef QSPI_ENABLE_TIMING_CHECK
#define QSPI_ENABLE_TIMING_CHECK    (1)
#endif

/* 0 = Default safe: EF_QSPI_XIP_CTRL_AHBL has no HSIZE port and DMC ignores A[1:0].
 *     Enable (1) ONLY after confirming byte/halfword lane steering on SSE-200. */
#ifndef QSPI_TEST_SUBWORD
#define QSPI_TEST_SUBWORD           (0)
#endif

/* 0 = Default safe: Enable (1) ONLY if qspi_xip_kv260_wrapper ERROR_ON_WRITE == 1'b0
 *     (HRESP=OKAY). If ERROR_ON_WRITE == 1'b1, writes trigger BusFault/HardFault! */
#ifndef QSPI_TEST_WRITE_IGNORE
#define QSPI_TEST_WRITE_IGNORE      (0)
#endif

/* 0 = Default safe: Enable (1) ONLY when QSPI is mapped to executable Code region
 *     (CODE_EXP 0x10800000 / 0x00800000), SAU/IDAU/MPU allows Secure execution,
 *     and Flash offset QSPI_XIP_EXEC_OFFSET holds valid Thumb-2 code. */
#ifndef QSPI_TEST_XIP_EXEC
#define QSPI_TEST_XIP_EXEC          (0)
#endif

/* 1 = Compare reads against verify/vip/init.hex (0x00..0xFF) + unprogrammed 0xFF.
 * 0 = Read-only consistency mode for physical W25Q64JV with custom/unknown image. */
#ifndef QSPI_USE_INIT_HEX_EXPECT
#define QSPI_USE_INIT_HEX_EXPECT    (1)
#endif

/* 1 = Expect extra seeded words used by tb_qspi_xip_ahbl_bfm.v / tb_sse200_qspi_snippet.v
 *     (0x000200=0x44556677, 0x100000=0xDEADBEEF, 0x7FFFF0=0xCAFEBABE).
 * 0 = Expect erased W25Q64JV default (0xFFFFFFFF) at offsets >= 0x100. */
#ifndef QSPI_EXPECT_SEEDED_PATTERNS
#define QSPI_EXPECT_SEEDED_PATTERNS (1)
#endif

/* Optional XIP execution test offset (bytes 2A 20 70 47 -> movs r0, #42; bx lr) */
#ifndef QSPI_XIP_EXEC_OFFSET
#define QSPI_XIP_EXEC_OFFSET        (0x000300UL)
#endif

/* ============================================================================
 * Memory-Mapped XIP Access Macros (strictly volatile const for RO XIP)
 * ============================================================================ */
#define QSPI_XIP_WORD_PTR(offset)   ((volatile const uint32_t *)(QSPI_XIP_BASE_ADDR + (uint32_t)(offset)))
#define QSPI_XIP_HALF_PTR(offset)   ((volatile const uint16_t *)(QSPI_XIP_BASE_ADDR + (uint32_t)(offset)))
#define QSPI_XIP_BYTE_PTR(offset)   ((volatile const uint8_t  *)(QSPI_XIP_BASE_ADDR + (uint32_t)(offset)))
#define QSPI_XIP_RW_WORD_PTR(off)   ((volatile uint32_t *)(QSPI_XIP_BASE_ADDR + (uint32_t)(off)))

/* Seeded patterns matching tb_qspi_xip_ahbl_bfm.v / tb_sse200_qspi_snippet.v */
#if (QSPI_EXPECT_SEEDED_PATTERNS == 1)
#define EXP_EVICT_0x200             (0x44556677UL)
#define EXP_ABOVE_1MB_0x100000      (0xDEADBEEFUL)
#define EXP_NEAR_8MB_0x7FFFF0       (0xCAFEBABEUL)
#else
#define EXP_EVICT_0x200             (0xFFFFFFFFUL)
#define EXP_ABOVE_1MB_0x100000      (0xFFFFFFFFUL)
#define EXP_NEAR_8MB_0x7FFFF0       (0xFFFFFFFFUL)
#endif

/* Compute expected little-endian 32-bit word from verify/vip/init.hex (0x00..0xFF) */
static uint32_t expected_init_hex_word(uint32_t byte_offset) {
    if (byte_offset <= 0xFCU) {
        uint32_t b0 = (byte_offset + 0U) & 0xFFU;
        uint32_t b1 = (byte_offset + 1U) & 0xFFU;
        uint32_t b2 = (byte_offset + 2U) & 0xFFU;
        uint32_t b3 = (byte_offset + 3U) & 0xFFU;
        return (b3 << 24) | (b2 << 16) | (b1 << 8) | b0;
    }
    /* Unprogrammed regions in w25q64jv.v default to erased 0xFF */
    return 0xFFFFFFFFUL;
}

/* ============================================================================
 * Standard Armv8-M SysTick Polling Helper (NO IRQ, NO DWT dependency)
 * ============================================================================ */
#if (QSPI_ENABLE_TIMING_CHECK == 1)
static void systick_poll_init(void) {
    /* 24-bit free-running down-counter on processor clock (TICKINT = 0). */
    SysTick->CTRL = 0U;
    SysTick->LOAD = 0x00FFFFFFU;
    SysTick->VAL  = 0U;
    SysTick->CTRL = SysTick_CTRL_CLKSOURCE_Msk | SysTick_CTRL_ENABLE_Msk;
}

static inline uint32_t systick_now(void) {
    return SysTick->VAL;
}

static inline uint32_t systick_elapsed(uint32_t start_val, uint32_t end_val) {
    return (start_val - end_val) & 0x00FFFFFFU;
}

static uint32_t timed_read_u32(uint32_t offset, uint32_t *out_cycles) {
    uint32_t t0;
    uint32_t t1;
    uint32_t val;

    __DSB();
    __ISB();
    t0  = systick_now();
    val = *QSPI_XIP_WORD_PTR(offset);
    __DSB();
    t1  = systick_now();

    if (out_cycles != NULL) {
        *out_cycles = systick_elapsed(t0, t1);
    }
    return val;
}
#else
static void systick_poll_init(void) { }

static uint32_t timed_read_u32(uint32_t offset, uint32_t *out_cycles) {
    if (out_cycles != NULL) {
        *out_cycles = 0U;
    }
    return *QSPI_XIP_WORD_PTR(offset);
}
#endif

/* Safe delay for KV260 hardware demo mode ONLY (DO NOT use long delay in sim!) */
#if (QSPI_HW_DEMO == 1)
static void demo_delay_ms(uint32_t ms) {
    volatile uint32_t k;
    uint32_t loops = ms * (CPU_FREQ_MHZ * 200U);
    for (k = 0U; k < loops; k++) {
        __NOP();
    }
}
#endif

/* ============================================================================
 * Test Result Bookkeeping & UART Logging Helpers
 * ============================================================================ */
static uint32_t g_pass_cnt = 0U;
static uint32_t g_fail_cnt = 0U;

static void record_check_u32(const char *tc, uint32_t offset,
                             uint32_t actual, uint32_t expected,
                             int check_exact, uint32_t cycles) {
    if (check_exact) {
        if (actual == expected) {
            g_pass_cnt++;
            printf("[%s] addr=0x%08lX read=0x%08lX exp=0x%08lX cyc=%lu -> PASS\r\n",
                   tc,
                   (unsigned long)(QSPI_XIP_BASE_ADDR + offset),
                   (unsigned long)actual,
                   (unsigned long)expected,
                   (unsigned long)cycles);
        } else {
            g_fail_cnt++;
            printf("[%s] addr=0x%08lX read=0x%08lX exp=0x%08lX cyc=%lu -> FAIL\r\n",
                   tc,
                   (unsigned long)(QSPI_XIP_BASE_ADDR + offset),
                   (unsigned long)actual,
                   (unsigned long)expected,
                   (unsigned long)cycles);
        }
    } else {
        /* Fallback mode for unknown physical Flash data (avoid misleading exp!) */
        g_pass_cnt++;
        printf("[%s] addr=0x%08lX read=0x%08lX exp=ANY cyc=%lu -> PASS (read-only)\r\n",
               tc,
               (unsigned long)(QSPI_XIP_BASE_ADDR + offset),
               (unsigned long)actual,
               (unsigned long)cycles);
    }
}

static void record_flag(const char *tc, const char *detail, int cond) {
    if (cond) {
        g_pass_cnt++;
        printf("[%s] %s -> PASS\r\n", tc, detail);
    } else {
        g_fail_cnt++;
        printf("[%s] %s -> FAIL\r\n", tc, detail);
    }
}

/* ============================================================================
 * Main Test Suite
 *   NOTE: Does NOT toggle CMSDK_GPIO0[2:0] (unlike Ardunesia SPI Ref 3) because
 *         on Kria KV260 those pins drive Buzzer (D11), LED (B11), Servo (C11)!
 * ============================================================================ */
static void run_qspi_xip_tests(uint32_t iter) {
    uint32_t i;
    uint32_t val;
    uint32_t exp;
    uint32_t ref_0x00;
    uint32_t cyc_miss = 0U;
    uint32_t cyc_hit  = 0U;
    uint32_t cyc_ev   = 0U;
    uint32_t cyc_tmp  = 0U;
    uint32_t cyc_l0_last = 0U;
    uint32_t cyc_l1_first = 0U;
    uint32_t line0_ok = 1U;
    uint32_t fill_ok  = 1U;
    uint32_t line0_last_off  = QSPI_DMC_LINE_SIZE_BYTES - 4U;
    uint32_t line1_first_off = QSPI_DMC_LINE_SIZE_BYTES;
    const int exact_mode = (QSPI_USE_INIT_HEX_EXPECT == 1);

    g_pass_cnt = 0U;
    g_fail_cnt = 0U;

    printf("\r\n==================================================\r\n");
    printf("SSE-200 KV260 QSPI XIP Test Begin (iter=%lu)\r\n", (unsigned long)iter);
    printf("IP   : EF_QSPI_XIP_CTRL_AHBL | Flash: W25Q64JV 8MB\r\n");
    printf("BASE : 0x%08lX | DMC: %u lines x %u B (%u B)\r\n",
           (unsigned long)QSPI_XIP_BASE_ADDR,
           (unsigned int)QSPI_DMC_NUM_LINES,
           (unsigned int)QSPI_DMC_LINE_SIZE_BYTES,
           (unsigned int)QSPI_DMC_SIZE_BYTES);
    printf("==================================================\r\n");

    /* On HW_DEMO loop iteration > 0, evict index 0 so TC-01 stays a real miss */
    if (iter > 0U) {
        (void)*QSPI_XIP_WORD_PTR(QSPI_DMC_SIZE_BYTES);
    }

    /* ------------------------------------------------------------------------
     * TC-01: Cold Read & Startup Integrity
     *   Iter 0 triggers hardware FLASH_RESET (66h/99h) + first 0xEB line fill.
     *   Controller stalls Cortex-M33 via HREADYOUT=0; no SW delay needed.
     * ------------------------------------------------------------------------ */
    val = timed_read_u32(0x000000UL, &cyc_miss);
    ref_0x00 = val;
    record_check_u32("TC-01", 0x000000UL, val, expected_init_hex_word(0x000000UL),
                     exact_mode, cyc_miss);

    /* ------------------------------------------------------------------------
     * TC-02: Spatial Locality (Sequential Cache Line 0: 0x04..LINE_SIZE-4)
     *   Word 0 was fetched in TC-01 -> words 1..N-1 must be cache HITs.
     * ------------------------------------------------------------------------ */
    for (i = 1U; i < QSPI_WORDS_PER_LINE; i++) {
        uint32_t off = i * 4U;
        val = timed_read_u32(off, &cyc_tmp);
        if (exact_mode) {
            exp = expected_init_hex_word(off);
            if (val != exp) {
                line0_ok = 0U;
                printf("[TC-02] mismatch off=0x%03lX read=0x%08lX exp=0x%08lX\r\n",
                       (unsigned long)off, (unsigned long)val, (unsigned long)exp);
            }
        }
        if (i == (QSPI_WORDS_PER_LINE - 1U)) {
            cyc_l0_last = cyc_tmp;
        }
    }
    record_flag("TC-02", "Sequential cache line 0 read", (line0_ok != 0U));
#if (QSPI_ENABLE_TIMING_CHECK == 1)
    printf("[TC-02] info: line0_last_hit=%lu cyc vs tc01_miss=%lu cyc\r\n",
           (unsigned long)cyc_l0_last, (unsigned long)cyc_miss);
#endif

    /* ------------------------------------------------------------------------
     * TC-03: Temporal Locality (Repeated Read / Cache Hit on 0x000000)
     *   Always checks exact consistency against ref_0x00 (even in fallback mode).
     * ------------------------------------------------------------------------ */
    val = timed_read_u32(0x000000UL, &cyc_hit);
    record_check_u32("TC-03", 0x000000UL, val,
                     exact_mode ? expected_init_hex_word(0x000000UL) : ref_0x00,
                     1, cyc_hit);
#if (QSPI_ENABLE_TIMING_CHECK == 1)
    record_flag("TC-03", "Cache hit faster than miss", (cyc_hit < cyc_miss));
#endif

    /* ------------------------------------------------------------------------
     * TC-04: Line Boundary Crossing & Full DMC Fill (0x000..DMC_SIZE-4)
     *   Verify line 0 (hit) -> line 1 (warm miss) and sweep all 16 lines.
     *   Note: init.hex fills 0x00..0xFF (lines 0..7); lines 8..15 are 0xFFFFFFFF.
     * ------------------------------------------------------------------------ */
    val = timed_read_u32(line0_last_off, &cyc_l0_last);
    record_check_u32("TC-04", line0_last_off, val, expected_init_hex_word(line0_last_off),
                     exact_mode, cyc_l0_last);

    val = timed_read_u32(line1_first_off, &cyc_l1_first);
    record_check_u32("TC-04", line1_first_off, val, expected_init_hex_word(line1_first_off),
                     exact_mode, cyc_l1_first);
#if (QSPI_ENABLE_TIMING_CHECK == 1)
    printf("[TC-04] info: boundary l0_hit=%lu cyc -> l1_warm_miss=%lu cyc\r\n",
           (unsigned long)cyc_l0_last, (unsigned long)cyc_l1_first);
#endif

    for (i = 0U; i < (QSPI_DMC_SIZE_BYTES / 4U); i++) {
        uint32_t off = i * 4U;
        val = *QSPI_XIP_WORD_PTR(off);
        if (exact_mode) {
            exp = expected_init_hex_word(off);
            if (val != exp) {
                fill_ok = 0U;
                printf("[TC-04] fill mismatch off=0x%03lX read=0x%08lX exp=0x%08lX\r\n",
                       (unsigned long)off, (unsigned long)val, (unsigned long)exp);
            }
        }
    }
    record_flag("TC-04", "Full DMC fill sweep (all lines)", (fill_ok != 0U));

    /* ------------------------------------------------------------------------
     * TC-05: Tag Conflict, Eviction & Refill (+QSPI_DMC_SIZE_BYTES = +0x200)
     *   Offset 0x200 shares index 0 with 0x000 but has a different tag.
     * ------------------------------------------------------------------------ */
    val = timed_read_u32(QSPI_DMC_SIZE_BYTES, &cyc_ev);
    record_check_u32("TC-05", QSPI_DMC_SIZE_BYTES, val, EXP_EVICT_0x200,
                     exact_mode, cyc_ev);
#if (QSPI_ENABLE_TIMING_CHECK == 1)
    record_flag("TC-05", "Eviction miss slower than hit", (cyc_ev > cyc_hit));
#endif

    /* Re-read 0x000000: must refill cleanly with original value (no stale tag/data) */
    val = timed_read_u32(0x000000UL, &cyc_tmp);
    record_check_u32("TC-05", 0x000000UL, val,
                     exact_mode ? expected_init_hex_word(0x000000UL) : ref_0x00,
                     1, cyc_tmp);

    /* ------------------------------------------------------------------------
     * TC-06: Higher-Offset 24-bit Addressing Check (8 MB W25Q64JV, no 1 MB wrap)
     *   0x100000 also aliases index 0, so re-reading 0x000000 verifies no wrap.
     *   TODO: Adjust EXP_* if physical W25Q64JV stores a custom firmware image.
     * ------------------------------------------------------------------------ */
    val = timed_read_u32(0x00100000UL, &cyc_tmp);
    record_check_u32("TC-06", 0x00100000UL, val, EXP_ABOVE_1MB_0x100000,
                     exact_mode, cyc_tmp);

    val = timed_read_u32(0x007FFFF0UL, &cyc_tmp);
    record_check_u32("TC-06", 0x007FFFF0UL, val, EXP_NEAR_8MB_0x7FFFF0,
                     exact_mode, cyc_tmp);

    val = timed_read_u32(0x000000UL, &cyc_tmp);
    record_check_u32("TC-06", 0x000000UL, val,
                     exact_mode ? expected_init_hex_word(0x000000UL) : ref_0x00,
                     1, cyc_tmp);

    /* ------------------------------------------------------------------------
     * TC-07 (Optional): Sub-word Reads (uint16_t & uint8_t)
     *   Safe even when QSPI_USE_INIT_HEX_EXPECT == 0 (compares against ref_0x00).
     * ------------------------------------------------------------------------ */
#if (QSPI_TEST_SUBWORD == 1)
    {
        uint32_t wref = exact_mode ? expected_init_hex_word(0x000000UL) : ref_0x00;
        uint16_t h0   = *QSPI_XIP_HALF_PTR(0x000000UL);
        uint16_t h1   = *QSPI_XIP_HALF_PTR(0x000002UL);
        uint8_t  b0   = *QSPI_XIP_BYTE_PTR(0x000000UL);
        uint8_t  b1   = *QSPI_XIP_BYTE_PTR(0x000001UL);
        uint8_t  b2   = *QSPI_XIP_BYTE_PTR(0x000002UL);
        uint8_t  b3   = *QSPI_XIP_BYTE_PTR(0x000003UL);
        int ok = (h0 == (uint16_t)(wref & 0xFFFFU)) &&
                 (h1 == (uint16_t)((wref >> 16) & 0xFFFFU)) &&
                 (b0 == (uint8_t)(wref & 0xFFU)) &&
                 (b1 == (uint8_t)((wref >> 8) & 0xFFU)) &&
                 (b2 == (uint8_t)((wref >> 16) & 0xFFU)) &&
                 (b3 == (uint8_t)((wref >> 24) & 0xFFU));
        printf("[TC-07] ref=0x%08lX h0=0x%04X h1=0x%04X b=[%02X %02X %02X %02X]\r\n",
               (unsigned long)wref,
               (unsigned int)h0, (unsigned int)h1,
               (unsigned int)b0, (unsigned int)b1, (unsigned int)b2, (unsigned int)b3);
        record_flag("TC-07", "Sub-word half/byte reads (0x00..0x03)", ok);
    }
#endif

    /* ------------------------------------------------------------------------
     * TC-08 (Optional): Read-Only Write Safety (ERROR_ON_WRITE == 1'b0 ONLY!)
     *   1) Write to cached 0x000000 -> verify data unchanged.
     *   2) Write to uncached alias 0x000200 -> verify 0x000000 was NOT evicted
     *      (proves wrapper masked HWRITE and did not trigger spurious Flash read).
     * ------------------------------------------------------------------------ */
#if (QSPI_TEST_WRITE_IGNORE == 1)
    {
        uint32_t before = *QSPI_XIP_WORD_PTR(0x000000UL);
        uint32_t after;
        uint32_t cyc_post_wr = 0U;

        *QSPI_XIP_RW_WORD_PTR(0x000000UL) = 0x11223344UL;
        __DSB();
        after = *QSPI_XIP_WORD_PTR(0x000000UL);
        record_check_u32("TC-08", 0x000000UL, after, before, 1, 0U);

        /* Write to uncached index-0 alias; must NOT evict cached 0x000000 */
        *QSPI_XIP_RW_WORD_PTR(QSPI_DMC_SIZE_BYTES) = 0x55667788UL;
        __DSB();
        after = timed_read_u32(0x000000UL, &cyc_post_wr);
        record_check_u32("TC-08", 0x000000UL, after, before, 1, cyc_post_wr);
#if (QSPI_ENABLE_TIMING_CHECK == 1)
        record_flag("TC-08", "Uncached write did not evict line 0", (cyc_post_wr < cyc_ev));
#endif
    }
#endif

    /* ------------------------------------------------------------------------
     * TC-09 (Optional): True Execute-in-Place (XIP) Thumb-2 Function Call
     *   Requires CODE_EXP mapping (NOT 0x51000000 XN!), Secure Executable
     *   permission in SAU/IDAU/MPU, and Thumb bytes at QSPI_XIP_EXEC_OFFSET:
     *     2A 20 70 47   (movs r0, #42; bx lr)
     * ------------------------------------------------------------------------ */
#if (QSPI_TEST_XIP_EXEC == 1)
    {
        typedef uint32_t (*xip_thumb_fn_t)(void);
        /* Bit[0] = 1 selects Thumb state on Cortex-M33 */
        xip_thumb_fn_t fn = (xip_thumb_fn_t)((QSPI_XIP_BASE_ADDR + QSPI_XIP_EXEC_OFFSET) | 1UL);
        uint32_t ret;
        __DSB();
        __ISB();
        ret = fn();
        record_check_u32("TC-09", QSPI_XIP_EXEC_OFFSET, ret, 42UL, 1, 0U);
    }
#endif

    /* ------------------------------------------------------------------------
     * Summary Report (matches PWM / RTC / SPI end banners)
     * ------------------------------------------------------------------------ */
    printf("--------------------------------------------------\r\n");
    printf("SUMMARY: PASS=%lu / %lu | FAIL=%lu\r\n",
           (unsigned long)g_pass_cnt,
           (unsigned long)(g_pass_cnt + g_fail_cnt),
           (unsigned long)g_fail_cnt);
    if (g_fail_cnt == 0U) {
        printf("** TEST PASSED **\r\n");
    } else {
        printf("** TEST FAILED **\r\n");
    }
    printf("QSPI XIP Test Done\r\n");
    printf("--------------------------------------------------\r\n\r\n");
}

/* ============================================================================
 * Main Entry Point (matches SSE-200 KV260 Secure test_s.c pattern)
 * ============================================================================ */
int main(void) {
    CommonInit(); /* Mandatory SSE-200 Secure platform/UART init */
    systick_poll_init();

#if (QSPI_HW_DEMO == 1)
    {
        uint32_t iter = 0U;
        while (1) {
            run_qspi_xip_tests(iter++);
            demo_delay_ms(2000U);
        }
    }
#else
    run_qspi_xip_tests(0U);
    UartEndSimulation(); /* Stop simulation in SSE200_sim (cmsdk_uart_capture) */
    return (g_fail_cnt == 0U) ? 0 : 1;
#endif
}
