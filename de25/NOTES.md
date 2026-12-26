# The Menu core on the DE25-Nano: notes

The framework is Template_MiSTer `de25-framework-next` 206dc07, unchanged. The core's own files are
`menu_DE25.qpf/.qsf`, `de25/files_de25.qip`, `de25/rtl/pll.sv`, `de25/rtl/sdram_clear.sv`, `de25/core_mhz`,
`de25/sdc_disposition`, `de25/sdram_io.allow`, `de25/de10_revision`, `de25/tools/fwdref16788.allow`,
`tb/de25/menu_clear.sh`, `tb/de25/menu_clear_tb.sv` and this file.

Under `MENU_CORE` the framework drives HDMI from reset, so the 1080p60 defaults show U-Boot's picture before any host
command; and `ascal` fetches 2 KiB bursts.

## The SDRAM (simulated, not run on a board)

The SDRAM keeps its contents over a core load, so a core that started after another one found that one's memory. Here
`de25/rtl/sdram_clear.sv` writes zeros to all 128 MB once after the PLL locks: chip 0 is done after 346 ms, its start-up
included, and chip 1 after 692 ms.

- **On the DE10** (read in `menu.sv` and `rtl/sdram.sv`): one byte address every 32 clocks of 100 MHz, each word twice, so
  3.125 MB/s over addresses 0 to 32 MB: 9 % after 1 s, 47 % after 5 s, all after 10.7 s, then again without end. On a
  64 MB chip that is columns 0 to 511 only; chip 1 is never cleared. The console (F9) stops it. In the DDR the same
  counter clears 0x2400_0000 to 0x3FFF_FFFF, starting 21 s after the start: one pass is 172 s.
- **The DDR part is unchanged here**: the same text, addresses and rate, all inside the framework's DDR window.
- **Clock:** 100 MHz with `SDRAM_CLK` half a period later, the 3DO port's setting and close to the PSX's and MemTest's
  101.6 MHz at 180 degrees, which is clean on the board. Nothing is read, so only the write side counts.
- **Single writes, one a clock,** in rows of 1024, as the DE10's mode register has it: no burst is ever under way when a
  core load stops the clock, and a core's own PRECHARGE ALL closes the row that was open.
- **Once, then refresh only** (every 7.68 us, both chips). Nobody else writes, so a second pass would change nothing and
  keep the pins busy; without refresh the zeros would be gone after a few seconds in the menu.
- **While a core is loaded** nothing refreshes the chip, about 2 s. That was so before; it can cost single bits.
- **Chip 0 first, whole, then chip 1.** Both are refreshed from the start on, so a core loaded after 0.35 s finds chip 0
  clean. The DE10 never clears chip 1; here Saturn has its sound RAM there, which the DE10 has in chip 0.
- **`DDRAM2`** is not cleared: nothing refreshes it during a core load and it calibrates again after it. A core that
  needs zeros there has to write them itself.

`tb/de25/menu_clear.sh`: `run`, `cut`, `old` (the text before must fail) and `F` (planted faults). All
passed: every other output of `emu` is as before over 78 million clocks, the console among them.

## Upstream Release 20261203 (merged 2026-12-24, not built, not run on a board)

- **sys/.** The framework already holds upstream's sys update (force feedback, analogue triggers, the triple buffer, the
  MCP23009 filter, registered audio pins), so no `sys/` file changes. The Menu uses none of it on this board.
- **`CLK_VIDEO` = `clk_sys`: taken, and right here.** Evidence, from the fit of 27209f3 (rbf sha256 `6604d456...`):
  - The two clocks were outclk0 and outclk1 of one IOPLL, both 100 MHz with no phase between them. That PLL runs from
    BF23, never from V16, so the video mode and the `vsync_adjust` trim do not move it (route A).
  - They were already timed as one group: 360 paths one way (worst slack 5.641 ns) and 81 the other (7.497 ns). The same
    paths are now inside one 100 MHz clock, whose worst slack was 3.600 ns.
  - One clock network and one PLL output fewer. HDMI's pixel clock is `pll_pix`, a separate PLL, and does not change.
- **U-Boot's picture.** It comes from the shell's scan-out block and the scaler's framebuffer input, on `clk_ddr` and
  `clk_hdmi`. Neither uses `CLK_VIDEO`.
- **The console** (`rtl/console_out.sv`) keeps its toggle handshake between `clk_vid` and `clk_sys`; it works the same on
  one clock. Simulated with random DDR waits: 921,600 pixel samples of a 640x240 framebuffer over one frame, none wrong.
- **DE10 text.** `menu.sv`'s registers that moved out of their blocks for Agilex 5 are now under `MISTER_DE25`. Without
  macros, `menu.sv` and the 13 other files that differ give upstream's token stream (168 checks, 12 macro sets).

Checks passed on this tree: `port-check --pre`, `lint-a5 --strict`, the DE10 text, a Verilator elaboration of `de25_top`
with this qsf's macros (no error, no implicit net; `ascal`, the PLLs, `cos` and `audio_out` as bench models).

## Open

- **The build with chip 0 alone:** 11,896 ALMs, setup slack 0.230 ns, all 16 `SDRAM_DQ` data and enable registers in the I/O cells. Constant data
  has no register there, and the Fitter refused the enable without one (Error 24873).
- **Framework request:** docs/DE25.md is corrected here for the running SDRAM and `core_mhz`; the framework needs the same.
- **Board test:** U-Boot's picture, then Main's menu; F1's backgrounds; F9's Linux console and F12 back, with text free
  of torn or shifted lines; a 720p and a 1080p mode; PAL and NTSC menu output; a core load and the way back; CoCo3
  twice in a row through the menu, which must cold-start both times.
