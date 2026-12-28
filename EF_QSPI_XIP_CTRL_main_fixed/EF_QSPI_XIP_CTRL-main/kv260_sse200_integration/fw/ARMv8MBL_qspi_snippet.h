/*
 * ============================================================================
 * Snippet siap tempel untuk ARMv8MBL.h (Arm Corstone SSE-200 Secure World)
 * Peripheral : EF_QSPI_XIP_CTRL_AHBL + Winbond W25Q64JV (8 MB, 3.3V)
 *
 * CATATAN TRUSTZONE-M & ADDRESS DECODE:
 *   1. Alamat di bawah adalah PLACEHOLDER. Pastikan cocok dengan decoder
 *      AHB Slave di sse200_kv260_top.v (atau AHB5 CODE_EXP).
 *   2. Pada ARMv8-M SSE-200:
 *      - Non-Secure alias biasanya bit[28] = 0 (mis. 0x4100_0000 / 0x0080_0000)
 *      - Secure alias biasanya bit[28]     = 1 (mis. 0x5100_0000 / 0x1080_0000)
 *   3. Region 0x4000_0000..0x5FFF_FFFF adalah Peripheral (XN / non-executable).
 *      Untuk eksekusi kode XIP (TC-09), gunakan region Code (CODE_EXP):
 *      0x0080_0000 (NS) / 0x1080_0000 (S) dan atur SAU/IDAU/MPU.
 *   4. IP ini murni read-only memory-mapped XIP (tidak ada register CSR).
 * ============================================================================
 */

/* --- Base Address Definitions (SESUAIKAN DENGAN RTL SSE-200!) --- */
#ifndef QSPI_XIP_NS_BASE
#define QSPI_XIP_NS_BASE            (0x41000000UL)  /* TODO: verifikasi decode mstexpl / CODE_EXP */
#endif

#ifndef QSPI_XIP_S_BASE
#define QSPI_XIP_S_BASE             (0x51000000UL)  /* TODO: verifikasi decode mstexpl / CODE_EXP */
#endif

/* Alias default untuk firmware Secure (test_s.c) */
#ifndef QSPI_XIP_BASE_ADDR
#define QSPI_XIP_BASE_ADDR          QSPI_XIP_S_BASE
#endif

/* --- Flash & Direct-Mapped Cache Geometry (sesuai EF_QSPI_XIP_CTRL_AHBL.v) --- */
#define QSPI_FLASH_SIZE_BYTES       (0x00800000UL)  /* Winbond W25Q64JV: 8 MB (64 Mbit) */
#define QSPI_DMC_NUM_LINES          (16U)           /* parameter NUM_LINES = 16 */
#define QSPI_DMC_LINE_SIZE_BYTES    (32U)           /* parameter LINE_SIZE = 32 */
#define QSPI_DMC_SIZE_BYTES         (QSPI_DMC_NUM_LINES * QSPI_DMC_LINE_SIZE_BYTES) /* 512 B (0x200) */

/* --- Typed Read-Only Memory-Mapped Access Macros (Secure) --- */
#define QSPI_XIP_S_MEM32            ((volatile const uint32_t *)QSPI_XIP_S_BASE)
#define QSPI_XIP_S_MEM16            ((volatile const uint16_t *)QSPI_XIP_S_BASE)
#define QSPI_XIP_S_MEM8             ((volatile const uint8_t  *)QSPI_XIP_S_BASE)

#define QSPI_XIP_NS_MEM32           ((volatile const uint32_t *)QSPI_XIP_NS_BASE)
