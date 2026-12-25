# The Menu core on the DE25-Nano: notes

The framework is Template_MiSTer `de25-framework-next` 84242af, unchanged. The core's own files are
`menu_DE25.qpf/.qsf`, `de25/files_de25.qip`, `de25/rtl/pll.sv`, `de25/core_mhz`, `de25/sdc_disposition`,
`de25/de10_revision`, `de25/tools/fwdref16788.allow` and this file.

**Missing here, needed before a release:** the released Menu had `scaler_out` in `sys/de25/sys_top_de25.sv` on from
reset, so the 1080p60 defaults showed U-Boot's picture before any host command. The framework starts it off. The
request is open: a form of it that this core can turn on.

## Upstream Release 20261203 (merged 2026-12-24, not built, not run on a board)

- **sys/.** The framework already holds upstream's sys update (force feedback, analogue triggers, the triple buffer, the
  MCP23009 filter, registered audio pins), so no `sys/` file changes. The Menu uses none of it on this board.
- **`CLK_VIDEO` = `clk_sys`: taken, and right here.** Evidence, from the fit of 27209f3 (rbf sha256 `6604d456...`):
  - The two clocks were outclk0 and outclk1 of one IOPLL, both 100 MHz with no phase between them. That PLL runs from
    BF23, never from V16, so the video mode and the `vsync_adjust` trim do not move it (route A).
  - They were already timed as one group: 360 paths one way (worst slack 5.641 ns) and 81 the other (7.497 ns). The same
    paths are now inside one 100 MHz clock, whose worst slack was 3.600 ns.
  - One clock network and one PLL output fewer. HDMI's pixel clock is `pll_pix`, a separate PLL, and does not change.
- **U-Boot's picture** (once the framework has the line above). It comes from the shell's scan-out block and the scaler's framebuffer input, on `clk_ddr` and
  `clk_hdmi`. Neither uses `CLK_VIDEO`.
- **The console** (`rtl/console_out.sv`) keeps its toggle handshake between `clk_vid` and `clk_sys`; it works the same on
  one clock. Simulated with random DDR waits: 921,600 pixel samples of a 640x240 framebuffer over one frame, none wrong.
- **DE10 text.** `menu.sv`'s registers that moved out of their blocks for Agilex 5 are now under `MISTER_DE25`. Without
  macros, `menu.sv` and the 13 other files that differ give upstream's token stream (168 checks, 12 macro sets).

Checks passed on this tree: `port-check --pre`, `lint-a5 --strict`, the DE10 text, a Verilator elaboration of `de25_top`
with this qsf's macros (no error, no implicit net; `ascal`, the PLLs, `cos` and `audio_out` as bench models).

## Open

- **Framework request:** docs/DE25.md quotes this core's `core_mhz` as `100 100`; it is now `100`.
- **Board test:** U-Boot's picture, then Main's menu; F1's backgrounds; F9's Linux console and F12 back, with text free
  of torn or shifted lines; a 720p and a 1080p mode; PAL and NTSC menu output; a core load and the way back.
