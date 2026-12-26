// SPDX-License-Identifier: GPL-3.0-or-later
//============================================================================
//  sdram_clear.sv -- the Menu clears the DE25-Nano's SDRAM (de25/NOTES.md, "The SDRAM")
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 3 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program.  If not, see <https://www.gnu.org/licenses/>.
//============================================================================

`default_nettype none

// Once after the PLL locks: start-up, then zeros in every word of the first CHIPS chips (IS42VM16320G: 4 banks, 8192
// rows, 1024 columns), 0.35 s a chip. Then refresh only, so the zeros stay until a core is loaded. It never reads.
module sdram_clear #(parameter integer CHIPS = 1) (
	inout  wire [15:0] SDRAM_DQ,
	output reg  [12:0] SDRAM_A,
	output wire        SDRAM_DQML,
	output wire        SDRAM_DQMH,
	output reg   [1:0] SDRAM_BA,
	output reg         SDRAM_nCS,      // 0 chip 0, 1 chip 1: one of them is always selected
	output reg         SDRAM_nWE,
	output reg         SDRAM_nRAS,
	output reg         SDRAM_nCAS,
	output wire        SDRAM_CLK,
	output wire        SDRAM_CKE,

	input  wire        clk,            // 100 MHz
	input  wire        clk_sdr,        // clk at the SDRAM's phase (de25/core_mhz)
	input  wire        locked          // the PLL's, any domain
);

localparam [2:0] NOP = 3'b111, ACT = 3'b011, WR = 3'b100, PRE = 3'b010, REF = 3'b001, LMR = 3'b000;
// the DE10 controller's mode: single writes, CAS latency 2, bursts of one. No burst can be cut by a core load
localparam [12:0] MODE = 13'b000_1_00_010_0_000;
// a row's clocks: two refreshes of each chip, ACTIVE, 1024 WRITEs, PRECHARGE (tRFC 80, tRCD 18, tWR 15, tRP 18 ns)
localparam [10:0] T_REF2 = 11'd10, T_ACT = 11'd21, T_WR = 11'd24, T_PRE = T_WR + 11'd1027, T_ROW = T_PRE + 11'd3;
localparam [10:0] T_IDLE = 11'd767;    // a refresh each 7.68 us: 8192 in 62.9 ms
localparam [15:0] ROWS = 16'(CHIPS * 32768 - 1);

reg  [1:0] lk = 2'b00;
reg [15:0] ini = 16'd0;                // [15] 328 us are over, [8:5] the step, [4] the chip, [3:0] 16 clocks each
reg        ready = 1'b0, done = 1'b0;
reg [10:0] t = 11'd0;
reg [15:0] row = 16'd0;                // {chip, row, bank}
wire [10:0] col = t - T_WR;

reg  [2:0] c_cmd = NOP;
reg        c_chip = 1'b0;
reg  [1:0] c_ba = 2'd0;
reg [12:0] c_a = 13'd0;
always @(posedge clk) begin
	lk     <= {lk[0], locked};
	c_cmd  <= NOP;
	c_chip <= 1'b0;
	if (!lk[1]) {ready, done, ini, t, row} <= '0;
	else if (!ready) begin
		ini  <= ini + 16'd1;
		c_ba <= 2'd0;
		if (ini[15] && ini[3:0] == 4'd8) begin
			c_chip <= ini[4];
			if (ini[8:5] == 4'd0)      begin c_cmd <= PRE; c_a <= 13'h0400; end   // A10: all banks
			else if (ini[8:5] <= 4'd8) c_cmd <= REF;
			else if (ini[8:5] == 4'd9) begin c_cmd <= LMR; c_a <= MODE; end
		end
		if (ini[15] && ini[8:0] == {4'd10, 5'd0}) ready <= 1'b1;
	end
	else begin
		t <= t + 11'd1;
		if (t == 11'd0 || t == 11'd1) begin c_cmd <= REF; c_chip <= t[0]; end
		if (done) begin
			if (t == T_IDLE) t <= 11'd0;
		end
		else begin
			if (t == T_REF2 || t == T_REF2 + 11'd1) begin c_cmd <= REF; c_chip <= t[0]; end
			if (t >= T_ACT) begin c_chip <= row[15]; c_ba <= row[1:0]; end
			if (t == T_ACT) begin c_cmd <= ACT; c_a <= row[14:2]; end
			if (t >= T_WR && t < T_WR + 11'd1024) begin c_cmd <= WR; c_a <= {3'b000, col[9:0]}; end
			if (t == T_PRE) begin c_cmd <= PRE; c_a <= 13'h0400; end
			if (t == T_ROW) begin
				t    <= 11'd0;
				row  <= row + 16'd1;
				done <= row == ROWS;
			end
		end
	end
end

// ---- the pins: every output from its own register ----
reg dq_oe = 1'b0;
// 0 with every WRITE, 1 after an ACTIVE while DQ is released: a constant would have no register, and the Fitter takes
// no enable register in the I/O cell without one (Error 24873)
(* preserve *) reg [15:0] dq_o = 16'd0;
initial {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE, SDRAM_nCS, SDRAM_BA, SDRAM_A} = {NOP, 1'b0, 2'd0, 13'd0};
always @(posedge clk) begin
	{SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= c_cmd;
	SDRAM_nCS <= c_chip;
	SDRAM_BA  <= c_ba;
	SDRAM_A   <= c_a;
	dq_oe     <= c_cmd == WR;
	dq_o      <= {16{c_cmd == ACT}};
end
assign SDRAM_DQ  = dq_oe ? dq_o : 16'hZZZZ;
assign {SDRAM_DQMH, SDRAM_DQML} = SDRAM_A[12:11];
assign SDRAM_CKE = 1'b1;
de25_sdram_clk sdram_clk(.clk(clk_sdr), .SDRAM_CLK(SDRAM_CLK));

endmodule

`default_nettype wire
