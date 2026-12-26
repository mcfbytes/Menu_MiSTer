#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# The Menu's clearing of the board's SDRAM (menu_clear_tb.sv): menu.sv whole, two strict chip models full of old words.
#   run        430 ms: chip 0 all zero, no limit of the chip broken, every other output as BASE's menu.sv drives it
#   cut MS...  a core load at MS milliseconds: zeros up to one border, and the next core's start-up works
#   old        BASE's text in place of the present one must fail
#   both       CHIPS = 2, not what is built: both chips all zero
#   F          each planted fault must fail
# usage: tb/de25/menu_clear.sh run | cut MS... | old | both | F    needs verilator 5 and git; env: BASE (faf694f), TMPDIR
set -eu
cd "$(dirname "$0")/../.."
BASE=${BASE:-faf694f}
O=$(mktemp -d "${TMPDIR:-/tmp}/menu_clear.XXXXXX"); trap 'rm -rf "$O"' EXIT
git show "$BASE:menu.sv" > "$O/base.sv"
sed 's/^module emu\b/module emu_ref/' "$O/base.sv" > "$O/ref.sv"
printf '`define BUILD_DATE "000000"\n' > "$O/build_id.v"
# the DE10's controller for a simulator: its registered tri-state as a register and an enable
python3 -I - "$O/core.sv" <<'PYEOF'
import sys
s = open('rtl/sdram.sv').read()
for a, b in (('inout  reg [15:0] SDRAM_DQ,', 'inout wire [15:0] SDRAM_DQ,'), ("SDRAM_DQ <= 16'bZ;", 'dq_oe <= 0;'),
             ('SDRAM_DQ    <= new_wtbt', 'dq_oe <= 1; dq_r <= new_wtbt'),
             ('assign SDRAM_nCS  = chip;', "reg [15:0] dq_r; reg dq_oe = 0; assign SDRAM_DQ = dq_oe ? dq_r : 16'hzzzz;\nassign SDRAM_nCS  = chip;")):
    if s.count(a) != 1: sys.exit('menu_clear: rtl/sdram.sv has %d of %r' % (s.count(a), a))
    s = s.replace(a, b)
open(sys.argv[1], 'w').write(s)
PYEOF
D=$(sed -n 's/^set_global_assignment -name VERILOG_MACRO "\(.*\)"/-D\1/p' menu_DE25.qsf)
build() {   # NAME MENU CLEAR
	# shellcheck disable=SC2086
	verilator --binary --timing -O3 --x-initial 0 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN $D -I"$O" -I. -Isys --top-module menu_clear_tb \
		--Mdir "$O/$1" -o sim tb/de25/menu_clear_tb.sv "$2" "$O/ref.sv" "$3" "$O/core.sv" de25/rtl/pll.sv sys/de25/de25_sdram_clk.sv \
		rtl/ddram.sv rtl/console_out.sv rtl/cos.sv > "$O/$1.log" 2>&1 || { tail -30 "$O/$1.log"; echo "FAIL menu_clear: $1 does not compile"; exit 1; }
}
sim() { n=$1; shift; "$O/$n/sim" "$@" | grep -v '^- '; }
fail=0
[ $# -gt 0 ] || set -- run
case $1 in
run) build new menu.sv de25/rtl/sdram_clear.sv; sim new | tee "$O/out"; grep -q '^PASS' "$O/out" || fail=1;;
cut) shift; build new menu.sv de25/rtl/sdram_clear.sv
	for m in "$@"; do echo "-- cut at $m ms"; sim new +cut="$m" "+verilator+seed+$(echo "$m" | tr -d . | sed 's/^0*//')" | tee "$O/out"; grep -q '^PASS' "$O/out" || fail=1; done;;
old) build old "$O/base.sv" de25/rtl/sdram_clear.sv; sim old +t=360 | tee "$O/out"
	if grep -q '^FAIL' "$O/out"; then echo "ok   $BASE's text fails"; else fail=1; fi;;
both) sed 's/sdram_clear sdr(/sdram_clear #(.CHIPS(2)) sdr(/' menu.sv > "$O/both.sv"; build both "$O/both.sv" de25/rtl/sdram_clear.sv
	sim both +both +t=780 | tee "$O/out"; grep -q '^PASS' "$O/out" || fail=1;;
F)	fault() {   # NAME WHAT MS SED
		sed "$4" de25/rtl/sdram_clear.sv > "$O/$1.sv"
		cmp -s "$O/$1.sv" de25/rtl/sdram_clear.sv && { echo "FAIL fault $1: changes nothing"; fail=1; return; }
		build "$1" menu.sv "$O/$1.sv"; sim "$1" "$3" > "$O/$1.out"
		if grep -q '^FAIL menu_clear' "$O/$1.out"; then echo "ok   fault $1 ($2): $(grep -m1 '^CHIP\|^menu' "$O/$1.out" | cut -c1-110)"; else echo "FAIL fault $1 ($2) was not seen"; fail=1; fi
	}
	fault rcd  "the first WRITE a clock after ACTIVE"  +cut=1   "s/T_WR = 11'd24/T_WR = 11'd22/"
	fault wr   "PRECHARGE a clock after the last WRITE" +cut=1  "s/T_WR + 11'd1027/T_WR + 11'd1024/"
	fault rfc  "the second refresh after 70 ns"         +cut=1  "s/T_REF2 = 11'd10/T_REF2 = 11'd7/"
	fault ini  "seven refreshes before the mode"        +cut=1  "s/ini\[8:5\] <= 4'd8/ini[8:5] <= 4'd7/"
	fault pwr  "the start-up 164 us after the lock"     +cut=1  "s/{ready, done, ini, t, row} <= '0;/begin {ready, done, t, row} <= '0; ini <= 16'd16384; end/"
	fault edge "the SDRAM's clock without its phase"    +cut=1  "s/\.clk(clk_sdr)/.clk(clk)/"
	fault col  "the last column left out"               +cut=1  "s/T_WR + 11'd1024)/T_WR + 11'd1023)/"
	fault dqm  "the high byte masked"                   +cut=1  "s/c_a <= {3'b000, col/c_a <= {3'b100, col/"
	fault oe   "DQ not driven"                          +cut=1  "s/dq_oe     <= c_cmd == WR/dq_oe     <= 1'b0/"
	fault data "ones on DQ with a WRITE"                +cut=1  "s/{16{c_cmd == ACT}}/{16{c_cmd == WR}}/"
	fault last "the last row left out"                  +t=360  "s/32768 - 1/32768 - 2/"
	fault slow "a refresh each 10 us once it is done"   +t=430  "s/T_IDLE = 11'd767/T_IDLE = 11'd999/";;
*) echo "usage: tb/de25/menu_clear.sh run | cut MS... | old | both | F" >&2; exit 2;;
esac
[ $fail = 0 ] && echo "menu_clear $1: PASS" || { echo "menu_clear $1: FAIL"; exit 1; }
