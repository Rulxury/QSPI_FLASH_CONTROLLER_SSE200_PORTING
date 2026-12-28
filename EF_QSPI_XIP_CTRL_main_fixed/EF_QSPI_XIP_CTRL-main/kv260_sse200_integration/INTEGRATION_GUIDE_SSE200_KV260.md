# Panduan Integrasi `EF_QSPI_XIP_CTRL` ke Arm Corstone SSE-200 (Kria KV260, Vivado 2025.2)

> **Status Mode:** **Paket Drop-In** — Repositori RTL Arm Corstone SSE-200 (Cortex-M33) **tidak ditemukan secara lokal** di workspace maupun `C:\VIVADO`. Seluruh penamaan sinyal, baris referensi, dan slot AHB disesuaikan dengan tangkapan layar proyek porting RTC Anda (`sse200_kv260_top.v new (potongan bagian rtc saja).pdf` dan `tb_sse200_system.v new (full).pdf`), **bukan** klaim bahwa integrasi Cortex-M33 sudah disimulasikan atau disintesis penuh.

---

## 1. Perbandingan Arsitektur: Integrasi RTC vs Integrasi `EF_QSPI_XIP_CTRL_AHBL`

| Aspek | Porting RTC Sebelumnya | Integrasi `EF_QSPI_XIP_CTRL_AHBL` (QSPI XIP) |
|---|---|---|
| **Antarmuka Bus Asli** | Wishbone (`rtc_top u_wb_rtc`) | **Native AMBA AHB-Lite Slave** (read-only XIP) |
| **Bridge yang Digunakan** | Lewat `u_ahb_to_apb1` (AHB → APB → Wishbone) | **Tanpa bridge** (`ahb_to_apb1` **TIDAK** dipakai) — sambung langsung ke `u_ahb_slave_mux0` (atau `CODE_EXP` AHB5 untuk eksekusi instruksi XIP) |
| **Slot `cmsdk_ahb_slave_mux`** | `PORT2` (`mstexpl_ahb_to_apb_rtc_*`) | **`PORT3`** (`mstexpl_qspi_*`, saat ini `.PORT3_ENABLE(0)` di `sse200_kv260_top.v:1131`) |
| **Peta Alamat** | `0x5020_5xxx` (4 KB register, `20'h50205`) | **8 MB** (`0x0080_0000` byte, 23-bit offset `A[22:0]`) — lihat catatan *Region Code vs Peripheral* di Bagian 3 |
| **Clock (`HCLK`)** | `u_ahb_to_apb1` memakai `sysugclk_out`, RTC memakai `s32kclk` | **`sys_hclk`** (sinkron dengan `u_ahb_slave_mux0` — **wajib** hitung ulang `RESET_CYCLES` terhadap frekuensi aktual `sys_hclk`!) |
| **Koneksi `HREADY`** | Di RTC sempat di-tie lokal `mstexpl_ahb_to_apb_rtc_hreadyout` | **Wajib `mstexpl_hreadymux`** (global muxed `HREADY` dari `u_ahb_slave_mux0`, agar transfer pipelined & *wait-state* antar-slave aman) |
| **Sinyal `HRESP`** | `sys_pslverr_rtc` (1-bit, di-tie `1'b0`) | Tidak ada di `EF_QSPI_XIP_CTRL_AHBL.v` → disediakan oleh `qspi_xip_kv260_wrapper.v` (`1'b0` default, atau 2-cycle `ERROR` jika `ERROR_ON_WRITE = 1'b1`) |
| **Akses Tulis (`HWRITE=1`)** | Read/Write register | **Read-only** — `qspi_xip_kv260_wrapper.v` memasker `HSEL & ~HWRITE` agar tulis tidak memicu pembacaan Flash palsu |
| **Latensi Transaksi** | AHB→APB multi-cycle | Cache hit: **1 cycle `HCLK`**; Warm miss (LINE_SIZE=32): **157 cycles `HCLK`**; Cold miss pertama (+`FLASH_RESET`): **2173 cycles `HCLK`** (@ `RESET_CYCLES=999`) |
| **Pin Eksternal Kria KV260** | `RTCCLK`, `rtc1_RTCINT` | 6 pin `LVCMOS33` (3.3V): `qspi_sck`, `qspi_ce_n`, `qspi_sio[3:0]` (4× primitif Xilinx `IOBUF` dengan `.T(~qspi_douten[i])`) |
| **VIP Simulasi** | Clock generator `rtc_clk_gen` | `w25q64jv.v` (8 MB / 64 Mbit, 3.3V, behavioral model dari datasheet W25Q64JV Rev C) + `$readmemh` ke `u_flash_vip.memory` |

---

## 2. Diagram Alur Koneksi Sinyal (ASCII)

```text
+-----------------------------------------------------------------------------+
|                         Arm Corstone SSE-200 (Kria KV260)                   |
|                                                                             |
|  +-----------------------+                                                  |
|  |   Cortex-M33 (CPU0)   |  (ARMv8-M)                                       |
|  +-----------+-----------+                                                  |
|              | AHB5 Bus Matrix                                              |
|              +---> CODE_EXP AHB5 (0x0080_0000..0x00FF_FFFF)  <-- Opsi C:    |
|              |     (True XIP instruction fetch, executable)      disarankan |
|              |                                                   utk XIP!   |
|              v                                                              |
|        mstexpl_* (AHB Expansion)  <-- Opsi A/B: data-only (region XN)       |
|              |                                                              |
|              |  HADDR[31:0], HTRANS[1:0], HWRITE, HSEL, HREADYMUX           |
|              v                                                              |
|  +------------------------------------------------------------+             |
|  | Decoder Alamat (mstexpl_haddr[31:12]) + u_ahb_slave_mux0   |             |
|  |   PORT0: u_ahb_to_apb (0x40200..40204, 0x50200..50204)     |             |
|  |   PORT1: gpio0        (0x40100, 0x50100)                   |             |
|  |   PORT2: u_ahb_to_apb1 -> u_wb_rtc (0x50205)               |             |
|  |   PORT3: QSPI XIP     (mstexpl_qspi_*)  <-- SLOT BARU      |             |
|  +-----------------------------+------------------------------+             |
|                                |                                            |
|   HCLK(sys_hclk), HRESETn(nreset), HSEL(mstexpl_qspi_hsel),                 |
|   HADDR(mstexpl_haddr), HTRANS(mstexpl_htrans), HWRITE(mstexpl_hwrite),     |
|   HREADY(mstexpl_hreadymux) [GLOBAL!],                                      |
|   HREADYOUT/HRDATA/HRESP -> PORT3 u_ahb_slave_mux0                          |
|                                v                                            |
|  +------------------------------------------------------------+             |
|  | qspi_xip_kv260_wrapper  (kv260_sse200_integration/rtl/)    |             |
|  |  - Write-protect: HSEL & ~HWRITE (opsional 2-cycle ERROR)  |             |
|  |  - Zero-extend addr: {8'h00, HADDR[23:0]}                  |             |
|  |  +------------------------------------------------------+  |             |
|  |  | EF_QSPI_XIP_CTRL_AHBL                                |  |             |
|  |  |   NUM_LINES=16, LINE_SIZE=32, RESET_CYCLES=999*      |  |             |
|  |  |  +-------------------+   +------------------------+  |  |             |
|  |  |  | DMC (512B, 16x32B)|   | EF_QSPI_XIP_CTRL       |  |  |             |
|  |  |  | Direct-Mapped RO  |<->|  - FLASH_READER_QSPI   |  |  |             |
|  |  |  | LUTRAM (RAMS32)   |   |  - FLASH_RESET (66/99) |  |  |             |
|  |  |  +-------------------+   +-----------+------------+  |  |             |
|  |  +--------------------------------------+---------------+  |             |
|  |                                         |                  |             |
|  |     sck (LUT4)   ce_n (active-L)   dout[3:0]  din[3:0]     |             |
|  |         |            |             douten[3:0] (active-H!) |             |
|  |         |            |                  v                  |             |
|  |         |            |         +------------------+        |             |
|  |         |            |         | 4x Xilinx IOBUF  |        |             |
|  |         |            |         | .T(~douten[i])   |        |             |
|  |         |            |         +--------+---------+        |             |
|  +---------+------------+------------------+------------------+             |
+------------|------------|------------------|--------------------------------+
             |            |                  | qspi_sio[3:0] (inout, LVCMOS33)
             v            v                  v
      [ PMOD J2 Kria KV260 (3.3V) — PERINGATAN: Sisa 5 pin jika PWM aktif! ]
             |            |                  |
             v            v                  v
      +---------------------------------------------+
      | Winbond W25Q64JV (3.3V, 8 MB / 64 Mbit SQI) |
      |   CLK   /CS   IO[0..3]  (Pastikan QE = 1!)  |
      +---------------------------------------------+
```

---

## 3. Urutan Kerja Praktis di Vivado Server (Langkah demi Langkah)

### Langkah 1 — Jalankan Skrip Otomatisasi File Proyek
1. Buka proyek Vivado SSE-200 Anda (`.xpr`) di Vivado 2025.2 server.
2. Buat backup atau git branch sebelum mengubah file asli.
3. Jalankan di Tcl Console Vivado:
   ```tcl
   source <PATH_TO_REPO>/kv260_sse200_integration/scripts/integrate_qspi_xip.tcl
   ```
   Skrip ini akan:
   - Menambahkan `DMC.v`, `EF_QSPI_XIP_CTRL.v`, `EF_QSPI_XIP_CTRL_AHBL.v`, dan `qspi_xip_kv260_wrapper.v` ke `sources_1`.
   - Menghapus `sst26wf080b.v` / `sst26vf064b.v` lama (jika ada) dari `sim_1`.
   - Menambahkan `w25q64jv.v` dan `init.hex` ke `sim_1`.
   - Menambahkan `qspi_xip_kv260_pins_template.xdc` ke `constrs_1` dalam keadaan **disabled** sampai konflik pin ke-6 PMOD J2 diselesaikan.

### Langkah 2 — Hitung `RESET_CYCLES` Berdasarkan `sys_hclk` Aktual
**Jangan berasumsi 50 MHz!** Cek frekuensi aktual `sys_hclk` di proyek SSE-200 server (dari Clocking Wizard / PLL / report clocks). Di `FLASH_RESET`, `counter` hanya **12-bit** (`0..4095`) dan durasi reset perangkat lunak adalah:

$$\text{t}_{\text{reset}} = \frac{2 \times (\text{RESET\_CYCLES} + 1)}{f_{\text{HCLK}}}$$

Rentang valid `RESET_CYCLES`: **`21` sampai `4095`** (`>= 4096` akan menyebabkan *hang* permanen!).

| `f_sys_hclk` | `f_SCK` (= `HCLK/2`) | `RESET_CYCLES` untuk ~40 µs | Status 12-bit |
|---:|---:|---:|---|
| 25 MHz | 12,5 MHz | `499` | Aman |
| 50 MHz | 25,0 MHz | `999` (default IP) | Aman |
| 100 MHz | 50,0 MHz | `1999` | Aman |
| 150 MHz | 75,0 MHz | `2999` | Aman |
| 200 MHz | 100,0 MHz | `3999` | Aman (batas atas SST26VF064B 104 MHz) |
| > 204,8 MHz | > 102,4 MHz | > `4095` | **Di luar batas** 12-bit & spesifikasi SCK Flash |

### Langkah 3 — Pilih Peta Alamat 8 MB (`HADDR`) Tanpa Bentrok
**Peringatan arsitektur ARMv8-M / SSE-200 sangat penting:**
- `u_ahb_slave_mux0` berada di bus `mstexpl` (yang pada desain RTC Anda hanya mendekode `0x400xx..0x40204`, `0x40100`, `0x500xx..0x50205`).
- Region `0x4000_0000..0x5FFF_FFFF` pada ARMv8-M bersifat **Device / Execute-Never (`XN`)** secara default.
- **`0x0080_0000`** pada Cortex-M33 adalah **region Code** (8 MB: `0x0080_0000..0x00FF_FFFF`), **bukan** dikirim ke `mstexpl`!

Pilih salah satu opsi sesuai kebutuhan Anda:
1. **Opsi A (Data-Only lewat `mstexpl` `PORT3`, jika matrix SSE-200 meneruskan `0x41xx`/`0x51xx`):**
   `0x4100_0000–0x417F_FFFF` (NS) / `0x5100_0000–0x517F_FFFF` (S) — 8 MB penuh, tanpa bentrok dengan RTC (`0x5020_5xxx`), GPIO (`0x4010_0xxx`), maupun APB (`0x4020_0xxx..4xxx`).
2. **Opsi B (Data-Only lewat `mstexpl` `PORT3`, jika `mstexpl` hanya menerima 16 MB `0x4000_0000–0x40FF_FFFF`):**
   `0x4080_0000–0x40FF_FFFF` (NS) / `0x5080_0000–0x50FF_FFFF` (S).
3. **Opsi C (True XIP — eksekusi kode langsung dari Flash):**
   Sambungkan `qspi_xip_kv260_wrapper` ke antarmuka **AHB5 Code Expansion (`CODE_EXP`)** SSE-200 pada `0x0080_0000–0x00FF_FFFF` (NS, 8 MB) / `0x1080_0000–0x10FF_FFFF` (S, 8 MB).

### Langkah 4 — Sunting `sse200_kv260_top.v` & `sse200_top_wrapper.v`
Tempel potongan siap pakai dari [sse200_qspi_integration_snippet.vh](file:///C:/Users/rulxu/Downloads/EF_QSPI_XIP_CTRL_main_fixed/EF_QSPI_XIP_CTRL-main/kv260_sse200_integration/rtl/sse200_qspi_integration_snippet.vh):
1. Tambah port `qspi_sck`, `qspi_ce_n`, `inout [3:0] qspi_sio` di `sse200_kv260_top.v` (~baris 37).
2. Deklarasi sinyal `mstexpl_qspi_hsel`, `mstexpl_qspi_hreadyout`, `mstexpl_qspi_hresp`, `mstexpl_qspi_hrdata` (~baris 401).
3. Tambah case `mstexpl_qspi_hsel` di decoder alamat `casez (mstexpl_haddr[31:12])` (~baris 1078–1110).
4. Ubah `.PORT3_ENABLE(0)` → `.PORT3_ENABLE(1)` pada `u_ahb_slave_mux0` (~baris 1131) dan sambungkan `.HSEL3`, `.HREADYOUT3`, `.HRESP3`, `.HRDATA3`.
5. Instansiasi `qspi_xip_kv260_wrapper` dengan `.HREADY(mstexpl_hreadymux)` (**jangan** `mstexpl_qspi_hreadyout`!).
6. Teruskan port `qspi_sck`, `qspi_ce_n`, `qspi_sio[3:0]` melalui `sse200_top_wrapper.v` tanpa menambahkan `IOBUF` kedua.

### Langkah 5 — Pemetaan Pin PMOD J2 Kria KV260 (`top_pins.xdc`)
**PERINGATAN KEKURANGAN PIN PADA PMOD J2:**
Carrier card Kria KV260 hanya memiliki **1 konektor PMOD (J2)** dengan **8 pin sinyal 3.3V**:

| Pin PMOD J2 | Net Carrier | Pin FPGA | Status saat ini |
|---|---|---|---|
| Pin 1 | `HDA11` | `H12` | Bebas → rekomendasi `qspi_ce_n` |
| Pin 2 | `HDA15` | `B10` | Bebas → rekomendasi `qspi_sio[2]` (`WP#`) |
| Pin 3 | `HDA12` | `E10` | Bebas → rekomendasi `qspi_sio[0]` (`SI`) |
| Pin 4 | `HDA16_CC` | `E12` | Bebas → rekomendasi `qspi_sck` |
| Pin 5 | `HDA13` | `D10` | Bebas → rekomendasi `qspi_sio[1]` (`SO`) |
| Pin 6 | `HDA17` | **`D11`** | **DIPAKAI PWM buzzer** (JANGAN bentrok!) |
| Pin 7 | `HDA14` | **`C11`** | **DIPAKAI PWM servo** (JANGAN bentrok!) |
| Pin 8 | `HDA18` | **`B11`** | **DIPAKAI PWM LED** (JANGAN bentrok!) |

Tersisa **5 pin bebas** (`H12`, `B10`, `E10`, `E12`, `D10`), sedangkan QSPI membutuhkan **6 pin**. Anda **harus** melepas minimal 1 pin PWM (mis. `C11` saat profil uji QSPI) atau memindahkan salah satu sinyal PWM ke konektor PL 3.3V lain sebelum mengaktifkan constraint di [qspi_xip_kv260_pins_template.xdc](file:///C:/Users/rulxu/Downloads/EF_QSPI_XIP_CTRL_main_fixed/EF_QSPI_XIP_CTRL-main/kv260_sse200_integration/constraints/qspi_xip_kv260_pins_template.xdc). Pastikan pula `top_pins.xdc` server tidak memakai salah satu dari `H12/B10/E10/E12/D10` untuk `RTCCLK` atau periferal lain!

### Langkah 6 — Setup `tb_sse200_system.v` & Hindari Error Umum Vivado
Gunakan potongan di [tb_sse200_qspi_snippet.v](file:///C:/Users/rulxu/Downloads/EF_QSPI_XIP_CTRL_main_fixed/EF_QSPI_XIP_CTRL-main/kv260_sse200_integration/sim/tb_sse200_qspi_snippet.v). Checklist error umum:
- **`duplicate module` / VIP lama bentrok**: pastikan **hanya** `w25q64jv.v` yang ada di `sim_1` (hapus `sst26wf080b.v` maupun `sst26vf064b.v`).
- **Path relatif `$readmemh` gagal**: Vivado `xsim` menjalankan simulasi dari `.sim/sim_1/behav/xsim/`, sehingga path relatif `init.hex` sering gagal diam-diam (memori jadi `FF`). Selalu pakai **path absolut** dengan forward slash (`/`), dan load ke `u_flash_vip.memory` setelah delay `#5`.
- **`restart` vs `Relaunch Simulation`**: setelah mengubah RTL, VIP, `init.hex`, atau file `.mem` firmware, gunakan **Relaunch Simulation** (bukan sekadar `restart`) agar `xvlog`/`xelab` & blok `initial #5 $readmemh` memuat data terbaru.
- **Warning `QE=0`**: model `w25q64jv.v` default menggunakan `DEFAULT_QE = 1'b1` (sesuai varian `"IQ"`, `SR2 = 0x02`). Jika Anda menguji varian `"IM"` (`DEFAULT_QE = 1'b0`), perintah `0xEB`/`0x6B`/`0x77` akan diabaikan dengan warning `QE=0`.
- **`TIMING ERROR` saat awal simulasi**: di `tb_sse200_system.v` lama, reset dilepas di `#300` (< `MASK_ERRORS = 500 ns` milik VIP). Perpanjang menjadi `#600;` (atau `defparam u_flash_vip.MASK_ERRORS = 1000.0;`).
- **Bus contention (`X`) pada `SIO[3:0]`**: pastikan 4× `IOBUF` memakai `.T(~qspi_douten[i])` (**bukan** `qspi_douten[i]` tanpa inversi!). Ingat: `douten` pada RTL adalah **aktif-tinggi**, walau README/YAML upstream salah menulis *Active Low*.

### Langkah 7 — Build Firmware Uji Cortex-M33 (`.c` → `.elf` → `.mem`) & Printout UART
Gunakan [qspi_xip_test.c](file:///C:/Users/rulxu/Downloads/EF_QSPI_XIP_CTRL_main_fixed/EF_QSPI_XIP_CTRL-main/kv260_sse200_integration/fw/qspi_xip_test.c). Alur build menyesuaikan toolchain ARM GCC yang dipakai saat porting RTC:
```bash
# Contoh kompilasi (sesuaikan flags -mcpu, linker script .ld, startup & driver UART SSE-200 Anda)
arm-none-eabi-gcc -mcpu=cortex-m33 -mthumb -O2 -Wall \
    -DQSPI_XIP_BASE=0x41000000UL \
    -T <sse200_linker.ld> \
    <startup_sse200.s> <uart_driver.c> qspi_xip_test.c \
    -o qspi_xip_test.elf

# Konversi .elf -> .bin -> .mem (word 32-bit hex atau format yang dipakai RAM/ROM SSE-200 Anda)
arm-none-eabi-objcopy -O binary qspi_xip_test.elf qspi_xip_test.bin
# Atau verilog hex (sesuaikan byte/word order & lebar alamat dengan $readmemh di tb_sse200_system):
arm-none-eabi-objcopy -O verilog --verilog-data-width=4 qspi_xip_test.elf qspi_xip_test.mem
```
Pastikan:
- `systick_config()` tetap **dimatikan** saat simulasi RTL agar `xsim` tidak melambat.
- Output `printf()` diarahkan ke UART0 sehingga `cmsdk_uart_capture u_uart_capture0` menampilkannya langsung di **Tcl Console** Vivado (`QSPI_XIP_TEST: ALL PASSED`).
- Untuk test XIP eksekusi instruksi (`TEST_XIP_EXEC=1`), hanya aktifkan jika QSPI dipetakan di **Code region** (`0x0080_0000`) dan byte instruksi Thumb `2a 20 70 47` (`movs r0, #42; bx lr`) sudah ditanam di offset `0x000300` pada image Flash.

### Langkah 8 — Build Hardware & Debug XSDB (Di Server SSE-200)
Setelah `tb_sse200_system` lulus dan pin ke-6 PMOD J2 sudah teralokasi:
```tcl
# Di Vivado server
reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
# Hasil: sse200_top_wrapper.bit dan sse200_top_wrapper.ltx
```
Program & debug lewat XSDB (TCF server `tcp:127.0.0.1:3121`):
```tcl
xsdb
connect -url tcp:127.0.0.1:3121
targets
# Pilih target FPGA PL untuk load bitstream:
fpga -file sse200_top_wrapper.bit
# atau gunakan Vivado Hardware Manager untuk memuat .bit + .ltx (ILA probes)
# Untuk debug CPU/memori bila DAP/JTAG sudah terhubung:
# targets -set -filter {name =~ "*Cortex*"}
# mrd 0x41000000 8
```

---

## 4. Checklist Validasi Hardware Sebelum Menghubungkan `W25Q64JV` Fisik ke PMOD J2

- [ ] **Tegangan I/O & Supply 3.3V**: pastikan modul Flash **`W25Q64JV`** (2.7–3.6V, bukan varian 1.8V!) terhubung ke **PMOD J2 Pin 11/12 (`3.3V`)** dan **Pin 9/10 (`GND`)**, dan `top_pins.xdc` menetapkan `IOSTANDARD LVCMOS33` untuk ke-6 pin.
- [ ] **Status Bit `QE` (`SR2[1]`) pada Chip Fisik**:
  - Varian standar **`W25Q64JVxxIQ`** (datasheet Rev C hal. 16 & 74–75) keluar pabrik dengan **`QE = 1`** (`SR2 = 0x02`) dan bersifat *sticky* (tidak bisa direset ke `0`).
  - Varian **`IM`** (bila Anda kebetulan memakai W25Q64JV-DTR) keluar pabrik dengan **`QE = 0`**, sehingga `IO2`/`IO3` masih berfungsi sebagai `/WP`/`/HOLD`. Verifikasi dengan opcode **`0x35` (Read Status Register-2)**; jika bit 1 masih `0`, kirim **`0x06` (WREN)** diikuti **`0x31, 0x02` (Write SR2)** untuk mengeset `QE = 1` sebelum dipakai di Quad mode.
- [ ] **Resistor Pull-Up Eksternal**: pasang pull-up `10 kΩ` ke `3.3V` pada `/CS` (dan opsional `IO2`/`IO3`), selain `PULLUP true` internal di XDC.
- [ ] **Pinout & Konflik PMOD J2**: verifikasi tidak ada bentrok antara `qspi_sck`, `qspi_ce_n`, `qspi_sio[3:0]` dengan `D11` (buzzer), `B11` (LED), `C11` (servo), atau pin RTC di `top_pins.xdc`.
- [ ] **Frekuensi `SCK` & Integritas Sinyal PMOD**: walaupun `W25Q64JV` mendukung hingga `133 MHz` pada `3.0–3.6V`, karena `qspi_sck` keluar dari `LUT4` melewati kabel jumper PMOD, mulai pengujian fisik pada `f_HCLK <= 50 MHz` (`f_SCK <= 25 MHz`) dengan kabel sependek mungkin.
- [ ] **Isi Awal Flash**: pastikan Flash fisik sudah diprogram dengan `init.hex` / firmware uji di offset `0x000000`, `0x000200`, `0x100000`, `0x7FFFF0`.
- [ ] **Risiko *Non-PoR* pada `FLASH_RESET`**: `FLASH_RESET` mengirim `0x66`/`0x99` secara LSB-first di `IO0` (aman untuk `0x66`/`0x99` karena keduanya bit-palindrome). Datasheet W25Q64JV mencatat `tRST = 30 µs` (max) setelah `0x99`; pada `f_HCLK = 50 MHz`, `RESET_CYCLES = 999` memberikan waktu ~40 µs sehingga aman (> 30 µs).
